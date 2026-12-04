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
        case saveSnapshot, leanSettings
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
            case .saveSnapshot: "snapshot"
            case .leanSettings: "leanSettings"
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
        // Revert 的 stage 3 是反向补丁应用后的版本，REVERT_HEAD 是被撤销的提交。
        var theirsLabel: String { kind == .revert ? "Pre-revert version" : source }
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
        let expandedRows: [FileTreeRow]
        var rows: [FileTreeRow]
    }

    let id = UUID()
    let info: RepositoryInfo

    @Published var section: Section = .changes {
        didSet {
            if section == .commits, oldValue != section, selectedCommitSHA != commitDetail?.commit.sha {
                reloadCommitDetail()
            }
        }
    }
    @Published private(set) var status = WorkingStatus()
    @Published private(set) var branches: [BranchRef] = []
    @Published private(set) var submodulePaths: [String] = []
    @Published private(set) var remotes: [String] = []
    @Published private(set) var tags: [TagRef] = []
    @Published private(set) var stashes: [StashEntry] = []
    @Published private(set) var worktrees: [Worktree] = []
    @Published private(set) var headBranch: String?
    @Published private(set) var headSHA: String?
    @Published private(set) var loaded = false

    @Published var selectedChangeIDs: Set<String> = [] { didSet { if oldValue != selectedChangeIDs { reloadChangeDiff() } } }
    private(set) var changeDiffSource: FileDiffSource?
    @Published private(set) var changeDiff: [DiffLine] = []
    @Published var collapsedFolders: Set<String> = [] {
        didSet {
            let changed = oldValue.symmetricDifference(collapsedFolders)
            if changed.contains(where: { $0.hasPrefix("U|") }) { updateRows(staged: false) }
            if changed.contains(where: { $0.hasPrefix("S|") }) { updateRows(staged: true) }
        }
    }
    /// Unstaged / Staged 文件树（在后台算好缓存，文件很多时界面不必每次重算）。
    private(set) var unstagedRowsVersion = 0
    private(set) var stagedRowsVersion = 0
    @Published private(set) var unstagedRows: [FileTreeRow] = []
    @Published private(set) var stagedRows: [FileTreeRow] = []
    @Published private(set) var mergeState: MergeState?

    /// 当前可见的提交（已去掉折叠合并隐藏的提交）。
    @Published private(set) var commits: [Commit] = []
    /// 已折叠的合并提交。
    @Published private(set) var collapsedMerges: Set<String> = []
    private var loadedCommits: [Commit] = []
    private var loadedHistoryRefs: [String]?
    private var submoduleStamp: String?
    private var historyGeneration = 0
    private var pendingCommit: String?
    enum DetailMode { case commit, changes, tree }
    @Published var detailMode = DetailMode.changes
    @Published var detailsCollapsed = false
    /// 当前分支（HEAD）可到达的提交；HEAD 不在已加载提交中时为 nil，此时全部按本分支显示。
    @Published private(set) var currentBranchCommits: Set<String>?
    @Published private(set) var graph: [GraphRow] = []
    @Published private(set) var graphWidth = 1
    @Published var selectedCommitSHA: String? { didSet { if oldValue != selectedCommitSHA, section == .commits { reloadCommitDetail() } } }
    @Published private(set) var commitDetail: CommitDetail?
    /// 提交详情文件树中收起的文件夹；切换到其他提交时重置。
    private(set) var collapsedCommitFolders: Set<String> = []
    @Published var selectedCommitFileID: String? { didSet { if oldValue != selectedCommitFileID { reloadCommitFileDiff() } } }
    private(set) var commitDiffSource: FileDiffSource?
    @Published private(set) var commitFileDiff: [DiffLine] = []
    @Published var scrollTarget: String?

    @Published var commitSubject = ""
    @Published var commitDescription = ""
    @Published var amend = false { didSet { if amend && !oldValue { prefillAmendMessage() } } }

    @Published private(set) var activity: String?
    @Published private(set) var activities: [RepositoryActivity] = []

    private func record(_ entry: RepositoryActivity) {
        activities.insert(entry, at: 0)
        if activities.count > 100 { activities.removeLast() }
    }
    @Published var failure: Failure?
    @Published var sheet: Sheet?
    @Published var branchFilter = ""
    /// 提交列表的分支过滤（完整引用名，按加入顺序）；为空时显示全部提交。
    @Published private(set) var filteredRefs: [String] = []
    @Published var expandedNodes: Set<String> = []
    @Published var sidebarSelection: String?

    var isActive = false {
        didSet {
            guard isActive, !oldValue else { return }
            if !loaded { pendingEvents = .all }
            scheduleEventRefresh()
        }
    }
    private var pendingEvents: RepositoryRefresh = []
    private var eventTask: Task<Void, Never>?
    /// 两个窗口可以各自打开同一工作树；checkout/add 等多步写操作需共用互斥范围。
    private static var busyWorktrees: Set<URL> = []
    private let worktreeKey: URL
    private var refreshing = false
    private var pendingRefresh: RepositoryRefresh = []
    private var refsSignature = ""
    private var watcher: DirectoryWatcher?
    private var diffTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var fileDiffTask: Task<Void, Never>?
    private var lastStatusData: Data?
    private var expandedUnstaged: [FileTreeRow] = []
    private var expandedStaged: [FileTreeRow] = []
    private var refreshWaiters: [CheckedContinuation<Void, Never>] = []
    private var displayedOperation: OperationState?
    private var suggestedMessage: (subject: String, description: String)?

    init(info: RepositoryInfo) {
        self.info = info
        worktreeKey = info.gitDirectory.resolvingSymlinksInPath().standardizedFileURL
        let paths = RepositoryWatchPaths(info)
        watcher = DirectoryWatcher(paths: paths.roots) { [weak self] events, rescan in
            guard let self else { return }
            let file = self.selectedChange
            var changes: RepositoryRefresh = rescan ? .all : []
            for event in events {
                changes.formUnion(paths.refresh(for: event, selected: file))
                if changes == .all { break }
            }
            self.pendingEvents.formUnion(changes)
            self.scheduleEventRefresh()
        }
    }

    var directory: URL { info.root }
    var currentBranch: BranchRef? { branches.first { $0.isHead } }
    var localBranches: [BranchRef] { branches.filter { !$0.isRemote } }
    var isBusy: Bool { activity != nil }
    var hasHEAD: Bool { headSHA != nil }

    // MARK: - 刷新

    private func scheduleEventRefresh() {
        guard isActive, activity == nil, !pendingEvents.isEmpty, eventTask == nil else { return }
        if refreshing {
            // 监听器不需要等待查询结果；长时间连续写入时仅保留下一批标记。
            pendingRefresh.formUnion(pendingEvents)
            pendingEvents = []
            return
        }
        eventTask = Task { [weak self] in
            // FSEvents 已合并突发写入；同一主线程轮次内合并多个回调。
            guard let self else { return }
            self.eventTask = nil
            guard self.isActive, self.activity == nil, !self.pendingEvents.isEmpty else { return }
            var entry = RepositoryActivity(name: "Refresh repository", background: true)
            let log = GitActivityLog()
            await GitActivityLog.$current.withValue(log) { await self.refresh(self.pendingEvents) }
            entry.finished = Date()
            entry.output = log.text.isEmpty ? "Processed local repository changes." : log.text
            self.record(entry)
        }
    }

    func refresh(_ requested: RepositoryRefresh = .all) async {
        pendingRefresh.formUnion(requested)
        if isActive || requested == .all {
            pendingRefresh.formUnion(pendingEvents)
            pendingEvents = []
        }
        if refreshing {
            await withCheckedContinuation { refreshWaiters.append($0) }
            return
        }
        refreshing = true
        while !pendingRefresh.isEmpty {
            let batch = pendingRefresh
            pendingRefresh = []
            await loadState(batch)
        }
        refreshing = false
        let waiters = refreshWaiters
        refreshWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func loadState(_ batch: RepositoryRefresh) async {
        let dir = directory
        @Sendable func read(_ group: RepositoryRefresh, _ arguments: [String], allowed: Set<Int32> = [0]) async -> GitOutput? {
            guard batch.contains(group) else { return nil }
            return try? await Git.run(arguments, in: dir, readOnly: true, allowedStatus: allowed)
        }
        async let statusOutput = read(.status, ["status", "--porcelain=v1", "-z", "--untracked-files=all"])
        async let refsOutput = read(.branches, ["for-each-ref", "--format=" + RefParser.format, "refs/heads", "refs/remotes"])
        async let remotesOutput = read(.remotes, ["remote"])
        async let headOutput = read(.head, ["symbolic-ref", "--short", "-q", "HEAD"], allowed: [0, 1])
        async let shaOutput = read(.head, ["rev-parse", "--verify", "-q", "HEAD"], allowed: [0, 1])
        let modules = dir.appendingPathComponent(".gitmodules")
        let moduleStamp = try? modules.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let stamp = moduleStamp.map { "\($0.contentModificationDate?.timeIntervalSince1970 ?? 0)-\($0.fileSize ?? 0)" }
        if stamp != submoduleStamp {
            submoduleStamp = stamp
            if stamp != nil, let result = try? await Git.run(["config", "--no-includes", "--file", modules.path, "--null", "--get-regexp", "^submodule[.].*[.]path$"], in: dir, readOnly: true, allowedStatus: [0, 1]) {
                submodulePaths = result.text.split(separator: "\0").compactMap { value in
                    guard let marker = value.firstIndex(of: "\n") else { return nil }
                    let path = String(value[value.index(after: marker)...])
                    guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
                    return path
                }.sorted()
            } else { submodulePaths = [] }
        }
        async let tagsOutput = read(.tags, ["for-each-ref", "--sort=-creatordate", "--format=" + TagParser.format, "refs/tags"])
        async let stashOutput = read(.stashes, ["stash", "list", "--format=" + StashParser.format])
        async let worktreeOutput = read(.worktrees, WorktreeParser.arguments)
        let statusData = (await statusOutput)?.data, refsText = (await refsOutput)?.text
        let previousData = lastStatusData, previousStatus = status
        typealias Changes = (status: WorkingStatus, unstaged: [FileTreeRow]?, staged: [FileTreeRow]?)
        let (changes, newBranches) = await Task.detached(priority: .userInitiated) { () -> (Changes?, [BranchRef]?) in
            let refs = refsText.map { RefParser.parse($0) }
            guard let statusData, statusData != previousData else { return (nil, refs) }
            let parsed = StatusParser.parse(statusData)
            let unstaged = parsed.unstaged == previousStatus.unstaged ? nil : FileTree.rows(for: parsed.unstaged)
            let staged = parsed.staged == previousStatus.staged ? nil : FileTree.rows(for: parsed.staged)
            return ((parsed, unstaged, staged), refs)
        }.value
        let newRemotes = (await remotesOutput)?.text.split(separator: "\n").map(String.init)
        let head = (await headOutput)?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let sha = (await shaOutput)?.text.trimmingCharacters(in: .whitespacesAndNewlines)

        let previousSelection = selectedChange
        if let statusData { lastStatusData = statusData }
        if let (newStatus, unstaged, staged) = changes {
            status = newStatus
            if let unstaged { expandedUnstaged = unstaged; updateRows(staged: false) }
            if let staged { expandedStaged = staged; updateRows(staged: true) }
        }
        if batch.contains(.status) || batch.contains(.selectedDiff) {
            let kept = selectedChangeIDs.filter(status.contains(id:))
            if kept != selectedChangeIDs { selectedChangeIDs = kept }
            else if selectedChange != nil, batch.contains(.selectedDiff) || previousSelection != selectedChange { reloadChangeDiff() }
        }
        if let newTags = (await tagsOutput).map({ TagParser.parse($0.text) }), tags != newTags { tags = newTags }
        if let newStashes = (await stashOutput).map({ StashParser.parse($0.text) }), stashes != newStashes { stashes = newStashes }
        if let trees = (await worktreeOutput).map({ WorktreeParser.parse($0.data) }), worktrees != trees { worktrees = trees }
        if let newBranches, branches != newBranches { branches = newBranches }
        if let head {
            let branch = head.isEmpty ? nil : head
            if headBranch != branch { headBranch = branch }
        }
        if let sha {
            let revision = sha.isEmpty ? nil : sha
            if headSHA != revision { headSHA = revision }
        }
        if batch.contains(.operation) { await updateMergeState(OperationState.detect(gitDirectory: info.gitDirectory)) }
        if let newBranches, !filteredRefs.isEmpty {
            let existing = Set(newBranches.map(\.fullName))
            filteredRefs.removeAll { !existing.contains($0) }
        }
        if let newRemotes, remotes != newRemotes { remotes = newRemotes }
        if !loaded, batch == .all {
            loaded = true
            if let current = currentBranch { expandedNodes.formUnion(BranchTree.ancestorIDs(of: current)) }
            expandedNodes.formUnion(remotes.prefix(1).map { "R:" + $0 })
        }

        guard loaded, !batch.intersection([.head, .branches, .tags, .remotes]).isEmpty else { return }
        let signature = ([headSHA ?? "-", headBranch ?? "-"] + remotes + filteredRefs + branches.map { $0.fullName + $0.sha } + tags.map { $0.name + $0.sha })
            .joined(separator: ",")
        if signature != refsSignature || commits.isEmpty {
            refsSignature = signature
            await loadCommits()
        }
    }

    private func loadCommits() async {
        historyGeneration += 1
        let generation = historyGeneration, refs = filteredRefs
        var arguments = ["log", "--date-order", "-n", "3000", "-z", "--format=" + LogParser.format]
        if filteredRefs.isEmpty {
            arguments += ["--branches", "--remotes", "--tags"]
            if hasHEAD { arguments.append("HEAD") }
        } else {
            arguments += filteredRefs
        }
        let remoteSet = Set(remotes)
        guard let output = try? await Git.run(arguments + ["--"], in: directory, readOnly: true) else {
            guard generation == historyGeneration, refs == filteredRefs else { return }
            loadedHistoryRefs = nil
            loadedCommits = []; commits = []; graph = []
            selectedCommitSHA = nil
            return
        }
        let parsed = await Task.detached(priority: .userInitiated) { LogParser.parse(output.data, remotes: remoteSet) }.value
        guard generation == historyGeneration, refs == filteredRefs else { return }
        loadedHistoryRefs = refs
        loadedCommits = parsed
        let loaded = Set(loadedCommits.map(\.sha))
        collapsedMerges = collapsedMerges.filter(loaded.contains)
        await applyCollapse()
    }

    /// 按折叠状态得到可见提交并重新排布提交图。
    private func applyCollapse(fallback: String? = nil) async {
        let all = loadedCommits, collapsed = collapsedMerges, head: Set<String> = headSHA.map { [$0] } ?? []
        let headSHA = headSHA
        let (visible, layout, onBranch) = await Task.detached(priority: .userInitiated) { () -> ([Commit], (rows: [GraphRow], width: Int), Set<String>?) in
            let hidden = MergeCollapse.hiddenCommits(in: all, collapsed: collapsed, protected: head)
            let shown = MergeCollapse.visible(all, hiding: hidden)
            let reachable = headSHA.map { MergeCollapse.reachable(from: $0, in: all) } ?? []
            return (all.filter { !hidden.contains($0.sha) }, CommitGraph.layout(shown), reachable.isEmpty ? nil : reachable)
        }.value
        guard loadedHistoryRefs == filteredRefs, all == loadedCommits, collapsed == collapsedMerges, headSHA == self.headSHA else { return }
        commits = visible
        currentBranchCommits = onBranch
        graph = layout.rows
        graphWidth = layout.width
        let target = pendingCommit
        pendingCommit = nil
        if let target, visible.contains(where: { $0.sha == target }) {
            selectedCommitSHA = target
            scrollTarget = target
        } else if selectedCommitSHA == nil || !visible.contains(where: { $0.sha == selectedCommitSHA }) {
            selectedCommitSHA = visible.first { $0.sha == fallback }?.sha ?? visible.first { $0.sha == headSHA }?.sha ?? visible.first?.sha
        }
    }

    func isCollapsed(_ commit: Commit) -> Bool { collapsedMerges.contains(commit.sha) }

    /// 点击合并节点：折叠或展开该合并带入的分支提交。
    func toggleCollapse(_ commit: Commit) {
        guard commit.parents.count > 1 else { return }
        if collapsedMerges.contains(commit.sha) { collapsedMerges.remove(commit.sha) } else { collapsedMerges.insert(commit.sha) }
        Task { await applyCollapse(fallback: commit.sha) }
    }

    // MARK: - 文件树缓存

    private func updateRows(staged: Bool) {
        let prefix = staged ? "S|" : "U|"
        let folders = Set(collapsedFolders.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(2)) })
        if staged {
            stagedRowsVersion += 1
            stagedRows = FileTree.visibleRows(expandedStaged, collapsed: folders)
        } else {
            unstagedRowsVersion += 1
            unstagedRows = FileTree.visibleRows(expandedUnstaged, collapsed: folders)
        }
    }

    // MARK: - 合并

    var isMerging: Bool { mergeState != nil }
    var conflictedFiles: [FileChange] { status.conflicts }

    private func readMessage(_ name: String) async -> String {
        let url = info.gitDirectory.appendingPathComponent(name)
        return await Task.detached { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }.value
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
        if displayedOperation != operation, let suggestedMessage {
            if commitSubject == suggestedMessage.subject, commitDescription == suggestedMessage.description {
                commitSubject = ""
                commitDescription = ""
            }
            self.suggestedMessage = nil
        }
        guard let operation else {
            if mergeState != nil { mergeState = nil }
            displayedOperation = nil
            await prefillSquashMessage()
            return
        }
        if displayedOperation == operation { return }
        displayedOperation = operation
        let message = operation.kind == .rebase ? "" : await readMessage("MERGE_MSG")
        let theirsRevision = operation.head
        var theirsSummary: CommitSummary?
        if let theirsRevision, operation.kind != .revert { theirsSummary = await summary(theirsRevision) }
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
            // 与 commit --cleanup=strip 一致，避免把成千上万个冲突路径塞进编辑框。
            let cleaned = try? await Git.run(["stripspace", "--strip-comments"], in: directory, input: message, readOnly: true)
            guard commitSubject.isEmpty, commitDescription.isEmpty else { return }
            let parts = MergeMessage.split(cleaned?.text ?? message)
            suggestedMessage = parts
            commitSubject = parts.subject
            commitDescription = parts.description
        }
    }

    /// Squash 合并没有 MERGE_HEAD，只有 SQUASH_MSG：同样预填提交说明。
    private func prefillSquashMessage() async {
        guard commitSubject.isEmpty, commitDescription.isEmpty, !status.staged.isEmpty else { return }
        let message = await readMessage("SQUASH_MSG")
        guard !message.isEmpty, commitSubject.isEmpty, commitDescription.isEmpty else { return }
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
        await perform("Merging \(target.label)…", mayConflict: true) {
            // 普通分支保留 Git 默认的合并说明。同名标签、分支等歧义交给 Git 消解。
            var revision = target.revision
            if revision.hasPrefix("refs/") {
                let short = target.label
                let resolved = try? await Git.run(["-c", "core.warnAmbiguousRefs=true", "rev-parse", "--symbolic-full-name",
                                                  "--verify", "--end-of-options", short], in: directory, readOnly: true)
                if resolved?.text.trimmingCharacters(in: .newlines) == revision { revision = short }
            }
            try await Git.run(type.arguments + ["--", revision], in: directory)
        }
        if !conflictedFiles.isEmpty { showConflictsIfAny() }
    }

    /// 操作可能已在终端结束或切换，按钮对应的操作必须仍是当前工作树中的那个。
    func verifyDisplayedOperation() throws {
        guard OperationState.detect(gitDirectory: info.gitDirectory) == displayedOperation else {
            throw NSError(domain: "Twig.Operation", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The Git operation changed. Review the refreshed status and try again."
            ])
        }
    }

    /// 选用某一方的版本解决冲突；该方删除了文件时按删除处理。
    func resolve(_ file: FileChange, using side: ConflictSide) async {
        await perform("Resolving \(file.fileName)…") {
            try verifyDisplayedOperation()
            try await ConflictDocument.resolve(path: file.path, using: side, in: directory)
        }
    }

    func resolve(_ file: FileChange, document: ConflictDocument, choices: [Int: [ConflictSide]]) async {
        await perform("Resolving \(file.fileName)…") {
            try verifyDisplayedOperation()
            try await document.save(choices: choices, in: directory)
        }
    }

    /// 用 git mergetool 打开外部合并工具（未配置时 git 会自动选用 FileMerge 等可用工具）。
    func openExternalMergeTool(_ file: FileChange) async {
        await perform("Merging \(file.fileName) in external tool…") {
            try verifyDisplayedOperation()
            try await Git.run(["--literal-pathspecs", "mergetool", "--no-prompt", "--", file.path], in: directory)
        }
    }

    // MARK: - 改动 diff

    var selectedChange: FileChange? {
        status.firstSelected(selectedChangeIDs)
    }

    private func reloadChangeDiff() {
        diffTask?.cancel()
        guard let file = selectedChange, file.kind != .conflicted else {
            changeDiffSource = nil
            if !changeDiff.isEmpty { changeDiff = [] }
            return
        }
        let source = FileDiffSource(file, scope: .changes, in: directory)
        if changeDiffSource != source {
            changeDiffSource = nil
            if !changeDiff.isEmpty { changeDiff = [] }
        }
        diffTask = Task {
            let lines = await source.preview()
            guard !Task.isCancelled else { return }
            changeDiffSource = source
            changeDiff = lines
        }
    }

    // MARK: - 提交详情

    var selectedCommit: Commit? { commits.first { $0.sha == selectedCommitSHA } }

    private func reloadCommitDetail() {
        detailTask?.cancel()
        guard let commit = selectedCommit else { commitDetail = nil; selectedCommitFileID = nil; return }
        let dir = directory
        if commit.sha != commitDetail?.commit.sha { collapsedCommitFolders = [] }
        detailTask = Task {
            async let files = try? Git.run(["show", "--format=", "--name-status", "-z", "-M", "--diff-merges=first-parent", commit.sha],
                                           in: dir, readOnly: true)
            async let body = try? Git.run(["show", "-s", "--format=%B%x1f%cn%x1f%ct", commit.sha], in: dir, readOnly: true)
            let filesData = (await files)?.data
            guard !Task.isCancelled else { return }
            let (parsedFiles, rows) = await Task.detached(priority: .userInitiated) { () -> ([FileChange], [FileTreeRow]) in
                let parsed = filesData.map { NameStatusParser.parse($0) } ?? []
                return (parsed, FileTree.rows(for: parsed))
            }.value
            let fields = (await body)?.text.components(separatedBy: "\u{1f}") ?? []
            guard !Task.isCancelled else { return }
            commitDetail = CommitDetail(commit: commit,
                                        message: fields.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? commit.subject,
                                        committer: fields.count > 1 ? fields[1] : "",
                                        files: parsedFiles,
                                        expandedRows: rows, rows: FileTree.visibleRows(rows, collapsed: collapsedCommitFolders))
            let keep = parsedFiles.first { $0.id == selectedCommitFileID }
            selectedCommitFileID = keep?.id ?? parsedFiles.first?.id
            if keep != nil { reloadCommitFileDiff() }
        }
    }

    /// 点击提交详情文件树中的文件夹：展开 / 收起。
    func toggleCommitFolder(_ path: String) {
        if collapsedCommitFolders.contains(path) { collapsedCommitFolders.remove(path) } else { collapsedCommitFolders.insert(path) }
        guard let detail = commitDetail else { return }
        commitDetail?.rows = FileTree.visibleRows(detail.expandedRows, collapsed: collapsedCommitFolders)
    }

    private func reloadCommitFileDiff() {
        fileDiffTask?.cancel()
        guard let detail = commitDetail, let file = detail.files.first(where: { $0.id == selectedCommitFileID }) else {
            commitDiffSource = nil
            commitFileDiff = []
            return
        }
        let source = FileDiffSource(file, scope: .commit(detail.commit.sha), in: directory)
        if commitDiffSource != source {
            commitDiffSource = nil
            if !commitFileDiff.isEmpty { commitFileDiff = [] }
        }
        fileDiffTask = Task {
            let lines = await source.preview()
            guard !Task.isCancelled else { return }
            commitDiffSource = source
            commitFileDiff = lines
        }
    }

    // MARK: - 分支过滤

    func isFiltered(_ ref: BranchRef) -> Bool { filteredRefs.contains(ref.fullName) }

    /// 过滤标签，如 'feature/x'、'origin/feature/x'。
    var filterLabels: [String] {
        filteredRefs.map { name in
            branches.first { $0.fullName == name }?.name ?? tags.first { $0.id == name }?.name ?? String(name.prefix(12))
        }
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
        pendingCommit = sha
        refsSignature = ""
        Task { await loadCommits() }
    }

    func reveal(_ ref: BranchRef) { reveal(sha: ref.sha, refName: ref.fullName) }
    func reveal(sha: String) { reveal(sha: sha, refName: sha) }
    func reveal(_ tag: TagRef) { reveal(sha: tag.sha, refName: tag.id) }

    /// 搜索、reflog、父提交和 HEAD 都可定位到当前加载范围之外的不可变提交。
    func revealCommit(_ sha: String) {
        guard [40, 64].contains(sha.utf8.count), sha.utf8.allSatisfy({
            (48...57).contains($0) || (97...102).contains($0)
        }) else { return }
        reveal(sha: sha, refName: sha)
    }

    private func reveal(sha: String, refName: String) {
        section = .commits
        if loadedHistoryRefs == filteredRefs, commits.contains(where: { $0.sha == sha }) {
            pendingCommit = nil
            selectedCommitSHA = sha
            scrollTarget = sha
        } else if loadedHistoryRefs == filteredRefs, loadedCommits.contains(where: { $0.sha == sha }) {
            pendingCommit = sha
            collapsedMerges.subtract(MergeCollapse.enclosing(sha, in: loadedCommits, collapsed: collapsedMerges))
            Task { await applyCollapse() }
        } else {
            // 目标在过滤范围或最近 3000 条以外时，从该引用读取有限长度的历史。
            if pendingCommit == sha, filteredRefs == [refName] { return }
            filteredRefs = [refName]
            reloadCommitsForFilter(scrollTo: sha)
        }
    }

    func selectHistoryRow(_ sha: String) {
        pendingCommit = nil
        scrollTarget = nil
        selectedCommitSHA = sha
    }

    // MARK: - 操作

    @discardableResult
    func perform(_ label: String, mayConflict: Bool = false, _ body: () async throws -> Void) async -> Bool {
        guard activity == nil else { NSSound.beep(); return false }
        guard Self.busyWorktrees.insert(worktreeKey).inserted else {
            failure = Failure(title: "Repository busy", message: "Another Twig window is operating on this working tree.")
            return false
        }
        defer { Self.busyWorktrees.remove(worktreeKey) }
        activity = label
        let entry = RepositoryActivity(name: label)
        record(entry)
        let previousOperation = displayedOperation
        let hadConflicts = !conflictedFiles.isEmpty
        var commandError: Error?
        let log = GitActivityLog()
        do { try await GitActivityLog.$current.withValue(log) { try await body() } } catch { commandError = error }
        await refresh()
        activity = nil
        if let i = activities.firstIndex(where: { $0.id == entry.id }) {
            var finished = entry
            finished.finished = Date()
            finished.failed = commandError != nil
            finished.output = log.transcript(endingWith: commandError)
            if finished.output.isEmpty { finished.output = "Completed." }
            activities[i] = finished
        }
        scheduleEventRefresh()
        if let error = commandError {
            // 仅新产生的未合并索引项由 Resolve 面板处理。hook、锁或其他失败保留原始错误。
            let enteredConflict = mayConflict && (error as? GitError)?.status == 1 && !conflictedFiles.isEmpty
                && (!hadConflicts || previousOperation != displayedOperation)
            if !enteredConflict {
                failure = Failure(title: label.replacingOccurrences(of: "…", with: "") + " failed", message: error.localizedDescription)
            }
            return false
        }
        return true
    }

    func stage(_ files: [FileChange], allChanges: Bool = false) async {
        guard !files.isEmpty else { return }
        let previous = selectedChangeIDs
        let ok = await perform("Staging…") {
            if allChanges {
                try await Git.run(["add", "-A"], in: directory)
                return
            }
            let paths = Set(files.flatMap { [$0.oldPath, $0.path].compactMap { $0 } })
            try await Git.run(["add", "-A", "--pathspec-from-file=-", "--pathspec-file-nul"], in: directory,
                              input: Self.pathspec(paths))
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
                                  input: Self.pathspec(paths))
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
            try verifyDisplayedOperation()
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
        await perform("Pulling…", mayConflict: true) {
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
