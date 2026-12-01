import AppKit
import Combine
import TwigCore

/// 单个仓库标签的全部状态与 git 操作。
@MainActor
final class RepositoryModel: ObservableObject, Identifiable {
    enum Section { case changes, commits }

    /// 被操作的提交（右键菜单的目标）：分支、标签或提交。
    struct Target: Hashable {
        /// 传给 git 的修订名（分支名、标签的完整引用或 SHA）。
        let revision: String
        /// 界面上显示的名字。
        let label: String
        let sha: String
    }

    enum Sheet: Identifiable {
        case push, pull, fetch
        case pushBranch(BranchRef)
        case pullFrom(BranchRef)
        case checkoutRemote(BranchRef)
        case merge(Target)
        case mergeTool(FileChange)
        case newBranch(Target)
        case newTag(Target)
        case rebase(Target)
        case interactiveRebase(Target)
        case reset(Commit)
        case cherryPick(Commit)
        case revert(Commit)
        case compare(Commit)
        case renameBranch(BranchRef)
        case deleteBranch(BranchRef)
        case deleteTag(TagRef)
        case saveStash([FileChange])
        case applyStash(StashEntry)
        case renameStash(StashEntry)
        case remote(String?)
        case ignore(String)
        /// Checkout as Worktree…（指定分支）或 Repository › New Worktree…（nil）。
        case newWorktree(BranchRef?)

        var id: String {
            switch self {
            case .push: "push"
            case .pull: "pull"
            case .fetch: "fetch"
            case .pushBranch(let ref): "push:" + ref.fullName
            case .pullFrom(let ref): "pull:" + ref.fullName
            case .checkoutRemote(let ref): "checkout:" + ref.fullName
            case .merge(let target): "merge:" + target.revision
            case .mergeTool(let file): "mergetool:" + file.path
            case .newBranch(let target): "newbranch:" + target.revision
            case .newTag(let target): "newtag:" + target.revision
            case .rebase(let target): "rebase:" + target.revision
            case .interactiveRebase(let target): "irebase:" + target.revision
            case .reset(let commit): "reset:" + commit.sha
            case .cherryPick(let commit): "cherrypick:" + commit.sha
            case .revert(let commit): "revert:" + commit.sha
            case .compare(let commit): "compare:" + commit.sha
            case .renameBranch(let ref): "rename:" + ref.fullName
            case .deleteBranch(let ref): "delete:" + ref.fullName
            case .deleteTag(let tag): "deletetag:" + tag.name
            case .saveStash(let files): "stash:" + files.map(\.id).joined(separator: ",")
            case .applyStash(let stash): "applystash:" + stash.sha
            case .renameStash(let stash): "renamestash:" + stash.sha
            case .remote(let name): "remote:" + (name ?? "")
            case .ignore(let pattern): "ignore:" + pattern
            case .newWorktree(let ref): "worktree:" + (ref?.fullName ?? "")
            }
        }
    }

    /// 冲突卡片上显示的提交信息。
    struct CommitSummary: Equatable {
        let author: String
        let email: String
        let date: Date
        let subject: String
    }

    /// 正在进行、需要解决冲突或继续的操作：合并、变基、cherry-pick、revert、应用补丁。
    struct MergeState: Equatable {
        let kind: OperationKind
        /// 对方（git 的 theirs）：被合并的分支（取自 MERGE_MSG）、正在重放 / 拣选 / 还原的提交。
        let source: String
        /// 我方（git 的 ours）：当前分支；变基时是目标提交。
        let target: String
        let theirs: CommitSummary?
        let ours: CommitSummary?
        let step: Int?
        let total: Int?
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
        var rows: [FileTreeRow]
    }

    let id = UUID()
    let info: RepositoryInfo

    @Published var section: Section = .changes
    @Published private(set) var status = WorkingStatus()
    @Published private(set) var branches: [BranchRef] = []
    @Published private(set) var remotes: [String] = []
    @Published private(set) var tags: [TagRef] = []
    @Published private(set) var stashes: [StashEntry] = []
    @Published private(set) var worktrees: [Worktree] = []
    @Published private(set) var headBranch: String?
    @Published private(set) var headSHA: String?
    @Published private(set) var loaded = false

    @Published var selectedChangeIDs: Set<String> = [] { didSet { if oldValue != selectedChangeIDs { reloadChangeDiff() } } }
    @Published private(set) var changeDiff: [DiffLine] = []
    @Published var collapsedFolders: Set<String> = [] { didSet { if oldValue != collapsedFolders { rebuildTrees() } } }
    /// Unstaged / Staged 文件树（在后台算好缓存，文件很多时界面不必每次重算）。
    @Published private(set) var unstagedRows: [FileTreeRow] = []
    @Published private(set) var stagedRows: [FileTreeRow] = []
    @Published private(set) var mergeState: MergeState?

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
    /// 提交详情文件树中收起的文件夹；切换到其他提交时重置。
    private(set) var collapsedCommitFolders: Set<String> = []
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
    private var treeTask: Task<Void, Never>?
    private var mergeMessageLoaded = false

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

        async let tagsOutput = try? Git.run(["for-each-ref", "--sort=-creatordate", "--format=" + TagParser.format, "refs/tags"],
                                            in: dir, readOnly: true)
        async let stashOutput = try? Git.run(["stash", "list", "--format=" + StashParser.format], in: dir, readOnly: true)
        async let worktreeOutput = try? Git.run(WorktreeParser.arguments, in: dir, readOnly: true)
        // 文件很多时解析也要时间，放到后台线程。
        let statusData = (await statusOutput)?.data, refsText = (await refsOutput)?.text
        let (newStatus, newBranches) = await Task.detached(priority: .userInitiated) {
            (statusData.map { StatusParser.parse($0) } ?? WorkingStatus(), refsText.map { RefParser.parse($0) } ?? [])
        }.value
        let newRemotes = (await remotesOutput)?.text.split(separator: "\n").map(String.init) ?? []
        let head = (await headOutput)?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let sha = (await shaOutput)?.text.trimmingCharacters(in: .whitespacesAndNewlines)

        if status != newStatus {
            status = newStatus
            rebuildTrees()
            let ids = Set(newStatus.all.map(\.id))
            let kept = selectedChangeIDs.intersection(ids)
            if kept != selectedChangeIDs { selectedChangeIDs = kept } else { reloadChangeDiff() }
        }
        let newTags = (await tagsOutput).map { TagParser.parse($0.text) } ?? []
        let newStashes = (await stashOutput).map { StashParser.parse($0.text) } ?? []
        if tags != newTags { tags = newTags }
        if stashes != newStashes { stashes = newStashes }
        let newWorktrees = (await worktreeOutput).map { WorktreeParser.parse($0.data) } ?? []
        if worktrees != newWorktrees { worktrees = newWorktrees }
        if branches != newBranches { branches = newBranches }
        await updateMergeState(OperationState.detect(gitDirectory: info.gitDirectory))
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

        let signature = ([headSHA ?? "-"] + filteredRefs + newBranches.map { $0.fullName + $0.sha } + newTags.map { $0.name + $0.sha })
            .joined(separator: ",")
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

    // MARK: - 文件树缓存

    private func rebuildTrees() {
        treeTask?.cancel()
        let unstaged = status.unstaged, staged = status.staged, collapsed = collapsedFolders
        treeTask = Task {
            let (u, st) = await Task.detached(priority: .userInitiated) { () -> ([FileTreeRow], [FileTreeRow]) in
                func folders(_ prefix: String) -> Set<String> {
                    Set(collapsed.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(2)) })
                }
                return (FileTree.rows(for: unstaged, collapsed: folders("U|")), FileTree.rows(for: staged, collapsed: folders("S|")))
            }.value
            guard !Task.isCancelled else { return }
            if unstagedRows != u { unstagedRows = u }
            if stagedRows != st { stagedRows = st }
        }
    }

    // MARK: - 合并

    var isMerging: Bool { mergeState != nil }
    var conflictedFiles: [FileChange] { status.unstaged.filter { $0.kind == .conflicted } }

    func gitPath(_ name: String) async -> URL? {
        guard let path = try? await Git.run(["rev-parse", "--git-path", name], in: directory, readOnly: true).text
            .trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { return nil }
        return path.hasPrefix("/") ? URL(fileURLWithPath: path) : directory.appendingPathComponent(path)
    }

    private func summary(_ revision: String) async -> CommitSummary? {
        guard let text = try? await Git.run(["log", "-1", "--format=%an%x1f%ae%x1f%at%x1f%s", revision], in: directory, readOnly: true).text
        else { return nil }
        let fields = text.trimmingCharacters(in: .newlines).components(separatedBy: "\u{1f}")
        guard fields.count >= 4 else { return nil }
        return CommitSummary(author: fields[0], email: fields[1], date: Date(timeIntervalSince1970: TimeInterval(fields[2]) ?? 0),
                             subject: fields[3...].joined(separator: "\u{1f}"))
    }

    /// 进入合并 / 变基 / cherry-pick / revert 状态时读取双方的提交信息；
    /// 合并、cherry-pick、revert 用 MERGE_MSG 预填提交说明（被合并分支名也取自这里）。
    private func updateMergeState(_ operation: OperationState?) async {
        guard let operation else {
            if mergeState != nil { mergeState = nil }
            mergeMessageLoaded = false
            await prefillSquashMessage()
            return
        }
        if mergeMessageLoaded, mergeState?.kind == operation.kind, mergeState?.step == operation.step { return }
        mergeMessageLoaded = true
        let message = operation.kind == .rebase ? ""
            : await gitPath("MERGE_MSG").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let theirsRevision = operation.head
        var theirsSummary: CommitSummary?
        if let theirsRevision { theirsSummary = await summary(theirsRevision) }
        let oursSummary = await summary("HEAD")
        let short = theirsRevision.map { String($0.prefix(7)) } ?? ""
        let source: String, target: String
        switch operation.kind {
        case .merge:
            source = MergeMessage.source(from: message) ?? short
            target = headBranch ?? "HEAD"
        case .rebase:
            source = short.isEmpty ? (operation.branch ?? "HEAD") : short
            target = operation.onto.map { onto in branches.first { $0.sha == onto }?.name ?? String(onto.prefix(7)) } ?? "HEAD"
        case .cherryPick, .revert:
            source = short
            target = headBranch ?? "HEAD"
        case .applyMailbox:
            source = "patch"
            target = headBranch ?? "HEAD"
        }
        mergeState = MergeState(kind: operation.kind, source: source, target: target, theirs: theirsSummary, ours: oursSummary,
                                step: operation.step, total: operation.total)
        if operation.kind != .rebase, commitSubject.isEmpty, commitDescription.isEmpty, !message.isEmpty {
            let parts = MergeMessage.split(message)
            commitSubject = parts.subject
            commitDescription = parts.description
        }
    }

    /// Squash 合并没有 MERGE_HEAD，只有 SQUASH_MSG：同样预填提交说明。
    private func prefillSquashMessage() async {
        guard commitSubject.isEmpty, commitDescription.isEmpty, !status.staged.isEmpty,
              let url = await gitPath("SQUASH_MSG"), let message = try? String(contentsOf: url, encoding: .utf8),
              commitSubject.isEmpty, commitDescription.isEmpty else { return }
        let parts = MergeMessage.split(message)
        commitSubject = parts.subject
        commitDescription = parts.description
    }

    /// 合并前预判是否会冲突（git merge-tree，需要 git 2.38+；不支持时返回 nil）。
    func mergeWillConflict(_ target: Target) async -> Bool? {
        guard let output = try? await Git.run(["merge-tree", "--write-tree", "--quiet", "HEAD", target.revision], in: directory,
                                              readOnly: true, allowedStatus: [0, 1]) else { return nil }
        return output.status == 1
    }

    func merge(_ target: Target, type: MergeType) async {
        mergeMessageLoaded = false
        await perform("Merging \(target.label)…") {
            try await Git.run(type.arguments + [target.revision], in: directory)
        }
        if !conflictedFiles.isEmpty {
            section = .changes
            if let first = conflictedFiles.first { selectedChangeIDs = [first.id] }
        }
    }

    /// 选用某一方的版本解决冲突；该方删除了文件时按删除处理。
    func resolve(_ file: FileChange, using side: ConflictSide) async {
        let deleted = file.conflictChange(ours: side == .ours) == "deleted"
        await perform("Resolving \(file.fileName)…") {
            if deleted {
                try await Git.run(["rm", "-q", "--", file.path], in: directory)
            } else {
                try await Git.run(["checkout", side == .ours ? "--ours" : "--theirs", "--", file.path], in: directory)
                try await Git.run(["add", "--", file.path], in: directory)
            }
        }
    }

    /// 内置合并工具：写入合并结果并标记为已解决。
    func resolve(_ file: FileChange, content: String) async {
        await perform("Resolving \(file.fileName)…") {
            try content.write(to: directory.appendingPathComponent(file.path), atomically: true, encoding: .utf8)
            try await Git.run(["add", "--", file.path], in: directory)
        }
    }

    /// 用 git mergetool 打开外部合并工具（未配置时 git 会自动选用 FileMerge 等可用工具）。
    func openExternalMergeTool(_ file: FileChange) async {
        await perform("Merging \(file.fileName) in external tool…") {
            try await Git.run(["mergetool", "--no-prompt", "--", file.path], in: directory)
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
        if commit.sha != commitDetail?.commit.sha { collapsedCommitFolders = [] }
        let collapsed = collapsedCommitFolders
        detailTask = Task {
            async let files = try? Git.run(["show", "--format=", "--name-status", "-z", "-M", "--diff-merges=first-parent", commit.sha],
                                           in: dir, readOnly: true)
            async let body = try? Git.run(["show", "-s", "--format=%B%x1f%cn%x1f%ct", commit.sha], in: dir, readOnly: true)
            let filesData = (await files)?.data
            let (parsedFiles, rows) = await Task.detached(priority: .userInitiated) { () -> ([FileChange], [FileTreeRow]) in
                let parsed = filesData.map { NameStatusParser.parse($0) } ?? []
                return (parsed, FileTree.rows(for: parsed, collapsed: collapsed))
            }.value
            let fields = (await body)?.text.components(separatedBy: "\u{1f}") ?? []
            guard !Task.isCancelled else { return }
            commitDetail = CommitDetail(commit: commit,
                                        message: fields.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? commit.subject,
                                        committer: fields.count > 1 ? fields[1] : "",
                                        files: parsedFiles,
                                        rows: rows)
            let keep = parsedFiles.first { $0.id == selectedCommitFileID }
            selectedCommitFileID = keep?.id ?? parsedFiles.first?.id
            if keep != nil { reloadCommitFileDiff() }
        }
    }

    /// 点击提交详情文件树中的文件夹：展开 / 收起。
    func toggleCommitFolder(_ path: String) {
        if collapsedCommitFolders.contains(path) { collapsedCommitFolders.remove(path) } else { collapsedCommitFolders.insert(path) }
        guard let detail = commitDetail else { return }
        commitDetail?.rows = FileTree.rows(for: detail.files, collapsed: collapsedCommitFolders)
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

    func reveal(_ ref: BranchRef) { reveal(sha: ref.sha) }

    func reveal(sha: String) {
        section = .commits
        if commits.contains(where: { $0.sha == sha }) {
            selectedCommitSHA = sha
            scrollTarget = sha
        }
    }

    // MARK: - 操作

    @discardableResult
    func perform(_ label: String, _ body: () async throws -> Void) async -> Bool {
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
        let all = Set(status.unstaged.map(\.path))
        let paths = Set(files.map(\.path))
        let ok = await perform("Staging…") {
            if paths == all {
                try await Git.run(["add", "-A"], in: directory)
            } else {
                // 路径通过 stdin 传入，文件很多时不会超出命令行长度限制。
                try await Git.run(["add", "-A", "--pathspec-from-file=-", "--pathspec-file-nul"], in: directory,
                                  input: Self.pathspec(paths))
            }
        }
        if ok { moveSelection(previous, files: files, toStaged: true) }
    }

    func unstage(_ files: [FileChange]) async {
        guard !files.isEmpty else { return }
        let paths = Array(Set(files.flatMap { [$0.oldPath, $0.path].compactMap { $0 } }))
        let previous = selectedChangeIDs
        let ok = await perform("Unstaging…") {
            if hasHEAD {
                try await Git.run(["reset", "-q", "HEAD", "--pathspec-from-file=-", "--pathspec-file-nul"], in: directory,
                                  input: Self.pathspec(paths), allowedStatus: [0, 1])
            } else {
                try await Git.run(["rm", "--cached", "-r", "-q", "--pathspec-from-file=-", "--pathspec-file-nul"], in: directory,
                                  input: Self.pathspec(paths))
            }
        }
        if ok { moveSelection(previous, files: files, toStaged: false) }
    }

    /// 以 NUL 分隔、按字面匹配的路径列表（配合 --pathspec-file-nul）。
    static func pathspec<S: Sequence>(_ paths: S) -> String where S.Element == String {
        paths.map { ":(literal)" + $0 }.joined(separator: "\0")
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
        guard !subject.isEmpty, amend || isMerging || !status.staged.isEmpty else { return }
        let body = commitDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = body.isEmpty ? subject : subject + "\n\n" + body
        let isAmend = amend
        let cleanup = isMerging ? ["--cleanup=strip"] : []
        let ok = await perform(isAmend ? "Amending…" : "Committing…") {
            // 合并提交的说明里带有 git 生成的 “# Conflicts:” 注释，提交时去掉注释行。
            try await Git.run(["commit", "-F", "-"] + cleanup + (isAmend ? ["--amend"] : []), in: directory, input: message)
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

    func pull(remote: String?, branch: String?, rebase: Bool, autostash: Bool = false) async {
        await perform("Pulling…") {
            try await Git.run(GitCommand.pull(remote: remote, branch: branch, rebase: rebase, autostash: autostash), in: directory)
        }
        showConflictsIfAny()
    }

    func push(local: String, remote: String, remoteBranch: String, setUpstream: Bool, force: Bool = false, tags: Bool = false) async {
        await perform("Pushing to \(remote)…") {
            try await Git.run(GitCommand.push(local: local, remote: remote, remoteBranch: remoteBranch, setUpstream: setUpstream,
                                              force: force, tags: tags), in: directory)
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
