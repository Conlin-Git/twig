import AppKit
import Combine
import TwigCore

/// 单个仓库标签的全部状态与 git 操作。
@MainActor
final class RepositoryModel: ObservableObject, Identifiable {
    enum Section { case changes, commits }

    enum Sheet: Identifiable {
        case push, pull
        case checkoutRemote(BranchRef)

        var id: String {
            switch self {
            case .push: "push"
            case .pull: "pull"
            case .checkoutRemote(let ref): "checkout:" + ref.fullName
            }
        }
    }

    struct Failure: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    struct CommitDetail {
        let commit: Commit
        let message: String
        let committer: String
        let files: [FileChange]
    }

    let id = UUID()
    let info: RepositoryInfo

    @Published var section: Section = .changes
    @Published private(set) var status = WorkingStatus()
    @Published private(set) var branches: [BranchRef] = []
    @Published private(set) var remotes: [String] = []
    @Published private(set) var headBranch: String?
    @Published private(set) var headSHA: String?
    @Published private(set) var loaded = false

    @Published var selectedChangeIDs: Set<String> = [] { didSet { if oldValue != selectedChangeIDs { reloadChangeDiff() } } }
    @Published private(set) var changeDiff: [DiffLine] = []
    @Published var collapsedFolders: Set<String> = []

    /// 当前可见的提交（已去掉折叠合并隐藏的提交）。
    @Published private(set) var commits: [Commit] = []
    /// 已折叠的合并提交。
    @Published private(set) var collapsedMerges: Set<String> = []
    private var loadedCommits: [Commit] = []
    /// 当前分支（HEAD）可到达的提交；HEAD 不在已加载提交中时为 nil，此时全部按本分支显示。
    @Published private(set) var currentBranchCommits: Set<String>?
    @Published private(set) var graph: [GraphRow] = []
    @Published private(set) var graphWidth = 1
    @Published var selectedCommitSHA: String? { didSet { if oldValue != selectedCommitSHA { reloadCommitDetail() } } }
    @Published private(set) var commitDetail: CommitDetail?
    @Published var selectedCommitFileID: String? { didSet { if oldValue != selectedCommitFileID { reloadCommitFileDiff() } } }
    @Published private(set) var commitFileDiff: [DiffLine] = []
    @Published var scrollTarget: String?

    @Published var commitSubject = ""
    @Published var commitDescription = ""
    @Published var amend = false { didSet { if amend && !oldValue { prefillAmendMessage() } } }

    @Published private(set) var activity: String?
    @Published var failure: Failure?
    @Published var sheet: Sheet?
    @Published var branchFilter = ""
    /// 提交列表的分支过滤（完整引用名，按加入顺序）；为空时显示全部提交。
    @Published private(set) var filteredRefs: [String] = []
    @Published var expandedNodes: Set<String> = []
    @Published var sidebarSelection: String?

    var isActive = false { didSet { if isActive && needsRefresh { Task { await refresh() } } } }
    private var needsRefresh = false
    private var refreshing = false
    private var refreshPending = false
    private var refsSignature = ""
    private var watcher: DirectoryWatcher?
    private var diffTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var fileDiffTask: Task<Void, Never>?

    init(info: RepositoryInfo) {
        self.info = info
        var paths = [info.root.path]
        if !info.gitDirectory.path.hasPrefix(info.root.path + "/") { paths.append(info.gitDirectory.path) }
        watcher = DirectoryWatcher(paths: paths, ignoring: ["/.git/objects", "/.git/logs", "/objects/", "/logs/"]) { [weak self] in
            self?.fileSystemChanged()
        }
    }

    var directory: URL { info.root }
    var currentBranch: BranchRef? { branches.first { $0.isHead } }
    var localBranches: [BranchRef] { branches.filter { !$0.isRemote } }
    var isBusy: Bool { activity != nil }
    var hasHEAD: Bool { headSHA != nil }

    // MARK: - 刷新

    private func fileSystemChanged() {
        guard activity == nil else { return }
        if isActive { Task { await refresh() } } else { needsRefresh = true }
    }

    func refresh() async {
        needsRefresh = false
        if refreshing { refreshPending = true; return }
        refreshing = true
        repeat {
            refreshPending = false
            await loadState()
        } while refreshPending
        refreshing = false
    }

    private func loadState() async {
        let dir = directory
        async let statusOutput = try? Git.run(["status", "--porcelain=v1", "-z", "--untracked-files=all"], in: dir, readOnly: true)
        async let refsOutput = try? Git.run(["for-each-ref", "--format=" + RefParser.format, "refs/heads", "refs/remotes"], in: dir, readOnly: true)
        async let remotesOutput = try? Git.run(["remote"], in: dir, readOnly: true)
        async let headOutput = try? Git.run(["symbolic-ref", "--short", "-q", "HEAD"], in: dir, readOnly: true, allowedStatus: [0, 1])
        async let shaOutput = try? Git.run(["rev-parse", "--verify", "-q", "HEAD"], in: dir, readOnly: true, allowedStatus: [0, 1])

        let newStatus = (await statusOutput).map { StatusParser.parse($0.data) } ?? WorkingStatus()
        let newBranches = (await refsOutput).map { RefParser.parse($0.text) } ?? []
        let newRemotes = (await remotesOutput)?.text.split(separator: "\n").map(String.init) ?? []
        let head = (await headOutput)?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let sha = (await shaOutput)?.text.trimmingCharacters(in: .whitespacesAndNewlines)

        if status != newStatus {
            status = newStatus
            let ids = Set(newStatus.all.map(\.id))
            let kept = selectedChangeIDs.intersection(ids)
            if kept != selectedChangeIDs { selectedChangeIDs = kept } else { reloadChangeDiff() }
        }
        if branches != newBranches { branches = newBranches }
        let existing = Set(newBranches.map(\.fullName))
        if filteredRefs.contains(where: { !existing.contains($0) }) { filteredRefs.removeAll { !existing.contains($0) } }
        if remotes != newRemotes { remotes = newRemotes }
        headBranch = (head?.isEmpty ?? true) ? nil : head
        headSHA = (sha?.isEmpty ?? true) ? nil : sha
        if !loaded {
            loaded = true
            if let current = currentBranch { expandedNodes.formUnion(BranchTree.ancestorIDs(of: current)) }
            expandedNodes.formUnion(newRemotes.prefix(1).map { "R:" + $0 })
        }

        let signature = ([headSHA ?? "-"] + filteredRefs + newBranches.map { $0.fullName + $0.sha }).joined(separator: ",")
        if signature != refsSignature || commits.isEmpty {
            refsSignature = signature
            await loadCommits()
        }
    }

    private func loadCommits() async {
        var arguments = ["log", "--date-order", "-n", "3000", "-z", "--format=" + LogParser.format]
        if filteredRefs.isEmpty {
            arguments += ["--branches", "--remotes", "--tags"]
            if hasHEAD { arguments.append("HEAD") }
        } else {
            arguments += filteredRefs
        }
        let remoteSet = Set(remotes)
        guard let output = try? await Git.run(arguments + ["--"], in: directory, readOnly: true) else {
            commits = []; graph = []
            return
        }
        loadedCommits = await Task.detached(priority: .userInitiated) { LogParser.parse(output.data, remotes: remoteSet) }.value
        let loaded = Set(loadedCommits.map(\.sha))
        collapsedMerges = collapsedMerges.filter(loaded.contains)
        await applyCollapse()
    }

    /// 按折叠状态得到可见提交并重新排布提交图。
    private func applyCollapse() async {
        let all = loadedCommits, collapsed = collapsedMerges, head: Set<String> = headSHA.map { [$0] } ?? []
        let headSHA = headSHA
        let (visible, layout, onBranch) = await Task.detached(priority: .userInitiated) { () -> ([Commit], (rows: [GraphRow], width: Int), Set<String>?) in
            let hidden = MergeCollapse.hiddenCommits(in: all, collapsed: collapsed, protected: head)
            let shown = MergeCollapse.visible(all, hiding: hidden)
            let reachable = headSHA.map { MergeCollapse.reachable(from: $0, in: all) } ?? []
            return (all.filter { !hidden.contains($0.sha) }, CommitGraph.layout(shown), reachable.isEmpty ? nil : reachable)
        }.value
        guard all == loadedCommits, collapsed == collapsedMerges else { return }
        commits = visible
        currentBranchCommits = onBranch
        graph = layout.rows
        graphWidth = layout.width
        if selectedCommitSHA == nil || !visible.contains(where: { $0.sha == selectedCommitSHA }) {
            selectedCommitSHA = visible.first { $0.sha == headSHA }?.sha ?? visible.first?.sha
        }
    }

    func isCollapsed(_ commit: Commit) -> Bool { collapsedMerges.contains(commit.sha) }

    /// 点击合并节点：折叠或展开该合并带入的分支提交。
    func toggleCollapse(_ commit: Commit) {
        guard commit.parents.count > 1 else { return }
        if collapsedMerges.contains(commit.sha) { collapsedMerges.remove(commit.sha) } else { collapsedMerges.insert(commit.sha) }
        let selected = selectedCommitSHA
        Task {
            await applyCollapse()
            if selected != selectedCommitSHA || !commits.contains(where: { $0.sha == selected }) {
                selectedCommitSHA = commit.sha
            }
        }
    }

    // MARK: - 改动 diff

    var selectedChange: FileChange? {
        let all = status.unstaged + status.staged
        return all.first { selectedChangeIDs.contains($0.id) }
    }

    private func reloadChangeDiff() {
        diffTask?.cancel()
        guard let file = selectedChange else { changeDiff = []; return }
        let dir = directory
        diffTask = Task {
            let lines = await Self.diff(for: file, in: dir)
            guard !Task.isCancelled else { return }
            changeDiff = lines
        }
    }

    private static func diff(for file: FileChange, in dir: URL) async -> [DiffLine] {
        let arguments: [String]
        var allowed: Set<Int32> = [0]
        if file.kind == .untracked {
            arguments = ["diff", "--no-ext-diff", "--no-index", "--", "/dev/null", file.path]
            allowed = [0, 1]
        } else if file.staged {
            arguments = ["diff", "--cached", "--no-ext-diff", "-M", "--"] + [file.oldPath, file.path].compactMap { $0 }
        } else {
            arguments = ["diff", "--no-ext-diff", "--", file.path]
        }
        guard let output = try? await Git.run(arguments, in: dir, readOnly: true, allowedStatus: allowed) else { return [] }
        return await Task.detached { DiffParser.parse(output.text) }.value
    }

    // MARK: - 提交详情

    var selectedCommit: Commit? { commits.first { $0.sha == selectedCommitSHA } }

    private func reloadCommitDetail() {
        detailTask?.cancel()
        guard let commit = selectedCommit else { commitDetail = nil; selectedCommitFileID = nil; return }
        let dir = directory
        detailTask = Task {
            async let files = try? Git.run(["show", "--format=", "--name-status", "-z", "-M", "--diff-merges=first-parent", commit.sha],
                                           in: dir, readOnly: true)
            async let body = try? Git.run(["show", "-s", "--format=%B%x1f%cn%x1f%ct", commit.sha], in: dir, readOnly: true)
            let parsedFiles = (await files).map { NameStatusParser.parse($0.data) } ?? []
            let fields = (await body)?.text.components(separatedBy: "\u{1f}") ?? []
            guard !Task.isCancelled else { return }
            commitDetail = CommitDetail(commit: commit,
                                        message: fields.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? commit.subject,
                                        committer: fields.count > 1 ? fields[1] : "",
                                        files: parsedFiles)
            let keep = parsedFiles.first { $0.id == selectedCommitFileID }
            selectedCommitFileID = keep?.id ?? parsedFiles.first?.id
            if keep != nil { reloadCommitFileDiff() }
        }
    }

    private func reloadCommitFileDiff() {
        fileDiffTask?.cancel()
        guard let detail = commitDetail, let file = detail.files.first(where: { $0.id == selectedCommitFileID }) else {
            commitFileDiff = []
            return
        }
        let dir = directory
        fileDiffTask = Task {
            let arguments = ["show", "--format=", "--no-ext-diff", "-M", "--diff-merges=first-parent", detail.commit.sha, "--"]
                + [file.oldPath, file.path].compactMap { $0 }
            let text = (try? await Git.run(arguments, in: dir, readOnly: true))?.text ?? ""
            let lines = await Task.detached { DiffParser.parse(text) }.value
            guard !Task.isCancelled else { return }
            commitFileDiff = lines
        }
    }

    // MARK: - 分支过滤

    func isFiltered(_ ref: BranchRef) -> Bool { filteredRefs.contains(ref.fullName) }

    /// 过滤标签，如 'feature/x'、'origin/feature/x'。
    var filterLabels: [String] {
        filteredRefs.compactMap { name in branches.first { $0.fullName == name }?.name }
    }

    /// 点击分支的过滤图标：加入或移出过滤；本地分支同时带上它的上游远程分支（与 Fork 一致）。
    func toggleFilter(_ ref: BranchRef) {
        if isFiltered(ref) {
            var removed: Set<String> = [ref.fullName]
            if let upstream = upstreamRef(of: ref) { removed.insert(upstream.fullName) }
            filteredRefs.removeAll { removed.contains($0) }
        } else {
            filteredRefs.append(ref.fullName)
            if let upstream = upstreamRef(of: ref), !filteredRefs.contains(upstream.fullName) {
                filteredRefs.append(upstream.fullName)
            }
            section = .commits
            selectedCommitSHA = ref.sha
        }
        reloadCommitsForFilter(scrollTo: isFiltered(ref) ? ref.sha : nil)
    }

    func clearFilter() {
        guard !filteredRefs.isEmpty else { return }
        filteredRefs = []
        reloadCommitsForFilter(scrollTo: selectedCommitSHA)
    }

    private func upstreamRef(of ref: BranchRef) -> BranchRef? {
        guard !ref.isRemote, !ref.upstreamGone, let upstream = ref.upstream else { return nil }
        return branches.first { $0.isRemote && $0.name == upstream }
    }

    private func reloadCommitsForFilter(scrollTo sha: String?) {
        refsSignature = ""
        Task {
            await loadCommits()
            if let sha, commits.contains(where: { $0.sha == sha }) {
                selectedCommitSHA = sha
                scrollTarget = sha
            } else {
                scrollTarget = selectedCommitSHA
            }
        }
    }

    func reveal(_ ref: BranchRef) {
        section = .commits
        if commits.contains(where: { $0.sha == ref.sha }) {
            selectedCommitSHA = ref.sha
            scrollTarget = ref.sha
        }
    }

    // MARK: - 操作

    @discardableResult
    private func perform(_ label: String, _ body: () async throws -> Void) async -> Bool {
        guard activity == nil else { NSSound.beep(); return false }
        activity = label
        var succeeded = true
        do {
            try await body()
        } catch {
            failure = Failure(title: label.replacingOccurrences(of: "…", with: "") + " failed", message: error.localizedDescription)
            succeeded = false
        }
        activity = nil
        await refresh()
        return succeeded
    }

    func stage(_ files: [FileChange]) async {
        guard !files.isEmpty else { return }
        let previous = selectedChangeIDs
        let ok = await perform("Staging…") {
            try await Git.run(["add", "-A", "--"] + files.map(\.path), in: directory)
        }
        if ok { moveSelection(previous, files: files, toStaged: true) }
    }

    func unstage(_ files: [FileChange]) async {
        guard !files.isEmpty else { return }
        let paths = Array(Set(files.flatMap { [$0.oldPath, $0.path].compactMap { $0 } }))
        let previous = selectedChangeIDs
        let ok = await perform("Unstaging…") {
            if hasHEAD {
                try await Git.run(["reset", "-q", "HEAD", "--"] + paths, in: directory, allowedStatus: [0, 1])
            } else {
                try await Git.run(["rm", "--cached", "-r", "-q", "--"] + paths, in: directory)
            }
        }
        if ok { moveSelection(previous, files: files, toStaged: false) }
    }

    /// 暂存/取消暂存后让选中项跟到另一个列表，diff 保持可见。
    private func moveSelection(_ previous: Set<String>, files: [FileChange], toStaged: Bool) {
        let moved = Set(files.map(\.path))
        let target = toStaged ? status.staged : status.unstaged
        let ids = target.filter { moved.contains($0.path) && previous.contains((toStaged ? "U:" : "S:") + $0.path) }.map(\.id)
        if !ids.isEmpty { selectedChangeIDs = Set(ids) }
    }

    func commit() async {
        let subject = commitSubject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !subject.isEmpty, amend || !status.staged.isEmpty else { return }
        let body = commitDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = body.isEmpty ? subject : subject + "\n\n" + body
        let isAmend = amend
        let ok = await perform(isAmend ? "Amending…" : "Committing…") {
            try await Git.run(["commit", "-F", "-"] + (isAmend ? ["--amend"] : []), in: directory, input: message)
        }
        if ok {
            commitSubject = ""
            commitDescription = ""
            amend = false
        }
    }

    private func prefillAmendMessage() {
        guard commitSubject.isEmpty, commitDescription.isEmpty, hasHEAD else { return }
        let dir = directory
        Task {
            guard let message = try? await Git.run(["log", "-1", "--format=%B"], in: dir, readOnly: true).text,
                  amend, commitSubject.isEmpty else { return }
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.components(separatedBy: "\n")
            commitSubject = parts.first ?? ""
            commitDescription = parts.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func fetch() async {
        await perform("Fetching…") {
            try await Git.run(["fetch", "--all"], in: directory)
        }
    }

    func pull(remote: String?, branch: String?, rebase: Bool) async {
        await perform("Pulling…") {
            var arguments = ["pull", "--no-edit", rebase ? "--rebase" : "--no-rebase"]
            if let remote, let branch { arguments += [remote, branch] }
            try await Git.run(arguments, in: directory)
        }
    }

    func push(local: String, remote: String, remoteBranch: String, setUpstream: Bool) async {
        await perform("Pushing to \(remote)…") {
            try await Git.run(["push"] + (setUpstream ? ["--set-upstream"] : []) + [remote, "refs/heads/\(local):refs/heads/\(remoteBranch)"],
                              in: directory)
        }
    }

    func checkout(_ ref: BranchRef) async {
        if ref.isRemote {
            if let tracking = localBranches.first(where: { $0.upstream == ref.name }) {
                await checkout(tracking)
            } else {
                sheet = .checkoutRemote(ref)
            }
            return
        }
        guard !ref.isHead else { return }
        await perform("Checking out \(ref.name)…") {
            try await Git.run(["switch", ref.name], in: directory)
        }
    }

    func checkoutRemote(_ ref: BranchRef, as localName: String) async {
        await perform("Checking out \(localName)…") {
            try await Git.run(["switch", "-c", localName, "--track", ref.name], in: directory)
        }
    }
}
