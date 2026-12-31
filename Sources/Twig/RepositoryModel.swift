import AppKit
import Combine
import TwigCore

/// 只用来通知界面刷新的信号。点选提交、文件这类高频状态不经过仓库模型的 objectWillChange，
/// 侧栏（上千个分支、标签）、标签栏和工具栏就不会随每次点选整体重算。
final class ChangeSignal: ObservableObject {}

/// 单个仓库标签的全部状态与 git 操作。
@MainActor
final class RepositoryModel: ObservableObject, Identifiable {
    enum Section: Equatable { case changes, commits, stash(String) }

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
        case editCommit(Target, String, RebaseAction)
        case reset(Commit)
        case cherryPick(Commit)
        case revert(Commit)
        case compare(Commit)
        case compareRevisions(Target?)
        case reflog
        case repositoryTool(RepositoryTool)
        case tagDetails(TagRef)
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
            case .editCommit(_, let sha, let action): "editCommit:" + sha + action.rawValue
            case .interactiveRebase(let target): "irebase:" + target.revision
            case .reset(let commit): "reset:" + commit.sha
            case .cherryPick(let commit): "cherrypick:" + commit.sha
            case .revert(let commit): "revert:" + commit.sha
            case .compare(let commit): "compare:" + commit.sha
            case .compareRevisions(let target): "revisions:" + (target?.revision ?? "")
            case .reflog: "reflog"
            case .repositoryTool(let tool): "repositoryTool:" + tool.rawValue
            case .tagDetails(let tag): "tagdetails:" + tag.id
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
        let mode: DetailMode
        let message: String
        let committer: String
        let committerEmail: String
        let committedAt: Date?
        let files: [FileChange]
        let expandedRows: [FileTreeRow]
        var rows: [FileTreeRow]
    }

    let id = UUID()
    let info: RepositoryInfo
    /// 历史列表选中行与滚动目标（selectedCommitSHA、scrollRequest）。
    let historySelectionSignal = ChangeSignal()
    /// 提交详情（commitDetail、selectedCommitFileID）。
    let commitDetailSignal = ChangeSignal()
    /// Local Changes 选中文件与其 diff（selectedChangeIDs、changeDiff）。
    let changeSelectionSignal = ChangeSignal()
    /// 侧栏自己的过滤词、展开的文件夹和选中行（branchFilter、expandedNodes、sidebarSelection）。
    let sidebarSignal = ChangeSignal()

    @Published var section: Section = .changes {
        didSet {
            if case .stash(let sha) = oldValue, oldValue != section, sidebarSelection == "stash:" + sha {
                sidebarSelection = nil
            }
            if oldValue != section {
                reloadCommitDetail()
            }
        }
    }
    @Published private(set) var status = WorkingStatus()
    @Published private(set) var branches: [BranchRef] = []
    @Published private(set) var submodulePaths: [String] = []
    @Published private(set) var remotes: [String] = []
    @Published private(set) var tags: [TagRef] = []
    @Published private(set) var stashes: [StashEntry] = [] {
        didSet { stashesBySHA = Dictionary(stashes.map { ($0.sha, $0) }, uniquingKeysWith: { first, _ in first }) }
    }
    private(set) var stashesBySHA: [String: StashEntry] = [:]
    @Published private(set) var worktrees: [Worktree] = []
    @Published private(set) var headBranch: String?
    @Published private(set) var headSHA: String?
    @Published private(set) var loaded = false

    var selectedChangeIDs: Set<String> = [] {
        willSet { if newValue != selectedChangeIDs { changeSelectionSignal.objectWillChange.send() } }
        didSet { if oldValue != selectedChangeIDs { reloadChangeDiff() } }
    }
    private(set) var changeDiffError: String?
    private(set) var changeDiffSource: FileDiffSource?
    private(set) var changeDiffVersion = 0
    private(set) var changeDiff: [DiffLine] = [] { willSet { changeSelectionSignal.objectWillChange.send() } }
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
    @Published var firstParentOnly = false {
        didSet {
            guard firstParentOnly != oldValue else { return }
            historyLimit = Self.historyPageSize
            reloadCommitsForFilter(scrollTo: selectedCommitSHA)
        }
    }
    @Published var includeReflogHistory = false {
        didSet { if oldValue != includeReflogHistory { reloadCommitsForFilter(scrollTo: selectedCommitSHA) } }
    }
    @Published var includeStashHistory = true {
        didSet { if oldValue != includeStashHistory { reloadCommitsForFilter(scrollTo: selectedCommitSHA) } }
    }
    @Published var showTagBadges = true
    @Published private(set) var collapsedMerges: Set<String> = []
    @Published private(set) var hasOlderCommits = false
    @Published private(set) var loadingHistory = false
    private static let historyPageSize = 3000
    private var historyLimit = historyPageSize
    private var loadedCommits: [Commit] = []
    private struct HistoryReferences: Equatable {
        let included: [String]
        let hidden: Set<String>
        let firstParent: Bool
        let includeReflog: Bool
        let stashTips: [String]
    }
    private var historyReferences: HistoryReferences {
        .init(included: filteredRefs, hidden: referencePreferences.hidden, firstParent: firstParentOnly,
              includeReflog: includeReflogHistory && filteredRefs.isEmpty && referencePreferences.hidden.isEmpty,
              stashTips: includeStashHistory && filteredRefs.isEmpty ? stashes.map(\.sha) : [])
    }
    private var loadedHistoryRefs: HistoryReferences?
    private var submoduleStamp: String?
    /// 可搜索的提交范围变化时递增。只通知搜索页，不经过仓库模型的 objectWillChange。
    private(set) var historySearchRevision = 0 { didSet { commitSearch.referencesChanged(to: historySearchRevision) } }
    lazy var historySearch = HistorySearch.Pager(directory: directory)
    private var historyGeneration = 0
    private var filterHistoryTask: Task<Void, Never>?
    private var pendingCommit: String?
    private var collapseTask: Task<Void, Never>?
    /// 折叠把选中的提交藏起来时改选的提交（被点击的合并节点）。
    private var collapseFallback: String?
    enum DetailMode { case commit, changes, tree }
    /// Commit / Changes / File Tree 标签只影响详情区（commitDetailSignal）。
    var detailMode = DetailMode.changes {
        willSet { if newValue != detailMode { commitDetailSignal.objectWillChange.send() } }
        didSet { if oldValue != detailMode { reloadCommitDetail() } }
    }
    @Published var detailsCollapsed = false {
        didSet { if oldValue != detailsCollapsed { reloadCommitDetail() } }
    }
    /// 当前分支（HEAD）可到达的提交；HEAD 不在已加载提交中时为 nil，此时全部按本分支显示。
    @Published private(set) var currentBranchCommits: Set<String>?
    @Published private(set) var graph: [GraphRow] = []
    @Published private(set) var graphWidth = 1
    var selectedCommitSHA: String? {
        willSet { if newValue != selectedCommitSHA { historySelectionSignal.objectWillChange.send() } }
        didSet { if oldValue != selectedCommitSHA, section == .commits { reloadCommitDetail() } }
    }
    private(set) var commitDetail: CommitDetail? { willSet { commitDetailSignal.objectWillChange.send() } }
    /// 新提交的详情超过一小段时间仍未读完；此前详情区继续显示上一个提交，避免每次点选都闪一下加载圈。
    /// 读取失败的提交详情。之前的内容仍保留在 commitDetail 中，界面对失败的提交显示原因和重试。
    struct DetailFailure {
        let sha: String
        let mode: DetailMode
        let message: String
    }
    private(set) var commitDetailFailure: DetailFailure? { willSet { commitDetailSignal.objectWillChange.send() } }

    private(set) var commitDetailSlow = false {
        willSet { if newValue != commitDetailSlow { commitDetailSignal.objectWillChange.send() } }
    }
    /// 提交详情文件树中收起的文件夹；切换到其他提交时重置。
    private(set) var collapsedCommitFolders: Set<String> = []
    var selectedCommitFileID: String? {
        willSet { if newValue != selectedCommitFileID { commitDetailSignal.objectWillChange.send() } }
    }
    /// 要求历史列表滚动到某个提交。每次请求编号递增，列表处理过后记下编号，不需要再清空触发重算。
    struct ScrollRequest: Equatable {
        let sha: String
        let serial: Int
    }
    private(set) var scrollRequest: ScrollRequest? { willSet { historySelectionSignal.objectWillChange.send() } }
    private var scrollSerial = 0
    private var handledScroll = 0

    private func scroll(to sha: String) {
        scrollSerial += 1
        scrollRequest = ScrollRequest(sha: sha, serial: scrollSerial)
    }

    /// 取走尚未处理的滚动请求；离开再回到历史列表时不会重复滚动。
    func takeScrollRequest() -> String? {
        guard let scrollRequest, scrollRequest.serial > handledScroll else { return nil }
        handledScroll = scrollRequest.serial
        return scrollRequest.sha
    }

    @Published var commitSubject = ""
    @Published private(set) var focusCommitSubject = false

    func composeCommit() {
        section = .changes
        focusCommitSubject = true
    }

    func didFocusCommitSubject() { focusCommitSubject = false }
    @Published var commitDescription = ""
    @Published var amend = false {
        didSet {
            guard amend != oldValue else { return }
            if amend { prefillAmendMessage() } else { clearAmendMessage() }
        }
    }
    /// 勾选 Amend 时自动填入的说明；取消勾选且没有改动过时一并清掉。
    private var amendMessage: (subject: String, description: String)?

    @Published private(set) var activity: String?
    /// 正在执行的操作包含网络命令，可以取消。
    @Published private(set) var canCancelActivity = false
    private var activityCancellation: GitCancellation?
    @Published private(set) var activities: [RepositoryActivity] = []

    private func record(_ entry: RepositoryActivity) {
        activities.insert(entry, at: 0)
        if activities.count > 100 { activities.removeLast() }
    }
    @Published var failure: Failure?
    @Published var sheet: Sheet?
    var branchFilter = "" {
        willSet { if newValue != branchFilter { sidebarSignal.objectWillChange.send() } }
    }
    /// 提交列表的分支过滤（完整引用名，按加入顺序）；为空时显示全部提交。
    @Published private(set) var filteredRefs: [String] = []
    @Published private(set) var referencePreferences: ReferencePreferences
    private let referenceDefaults: UserDefaults
    private let referenceKey: String
    private var referenceObserver: AnyCancellable?
    var expandedNodes: Set<String> = [] {
        willSet { if newValue != expandedNodes { sidebarSignal.objectWillChange.send() } }
    }
    var sidebarSelection: String? {
        willSet { if newValue != sidebarSelection { sidebarSignal.objectWillChange.send() } }
    }

    private(set) lazy var commitSearch = HistorySearchModel(pager: historySearch)

    private(set) var hasBeenActive = false
    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            if !isActive {
                detailTask?.cancel()
                return
            }
            if section == .commits { reloadCommitDetail() }
            hasBeenActive = true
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
    /// 每次写操作开始和结束时递增。写操作之前或途中读到的快照作废，由写操作结束后的刷新重新读取。
    private var stateGeneration: UInt64 = 0
    private var writing = false
    private var pendingRefresh: RepositoryRefresh = []
    private var historyDirty = true
    private var lastBranchData: Data?
    private var watcher: DirectoryWatcher?
    private var isShutDown = false
    private var diffTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var lastStatusData: Data?
    private var lastFileSnapshot: StatusParser.FileSnapshot?
    private var fileRowsPrepared = false
    private var expandedUnstaged: [FileTreeRow] = []
    private var expandedStaged: [FileTreeRow] = []
    private var refreshWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var displayedOperation: OperationState?
    private var suggestedMessage: (subject: String, description: String)?
    /// 已经填过的 SQUASH_MSG。用户清空或改写后不再重复填入，直到下一次 squash。
    private var prefilledSquashMessage: String?

    init(info: RepositoryInfo, referenceDefaults: UserDefaults = .standard) {
        self.info = info
        self.referenceDefaults = referenceDefaults
        referenceKey = "Twig.references." + info.commonDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        referencePreferences = .load(referenceKey, defaults: referenceDefaults)
        worktreeKey = info.gitDirectory.resolvingSymlinksInPath().standardizedFileURL
        referenceObserver = NotificationCenter.default.publisher(for: ReferencePreferences.changed)
            .sink { [weak self] note in
                guard let self, note.object as? String == self.referenceKey else { return }
                let state = ReferencePreferences.load(self.referenceKey, defaults: self.referenceDefaults)
                let hiddenChanged = state.hidden != self.referencePreferences.hidden
                self.referencePreferences = state
                if hiddenChanged {
                    self.filteredRefs.removeAll { state.hidden.contains($0) }
                    self.reloadCommitsForFilter(scrollTo: nil)
                }
            }
    }

    /// 标签或窗口关闭时在主线程停止文件监听和只读查询；进行中的 Git 写操作继续完成。
    func shutdown() {
        isShutDown = true
        FileHistoryWindow.closeAll(for: self)
        isActive = false
        watcher?.stop()
        watcher = nil
        commitSearch.cancel()
        for task in [eventTask, diffTask, detailTask, filterHistoryTask, collapseTask] { task?.cancel() }
    }

    private func startWatching() {
        guard !isShutDown else { return }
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
    private(set) var localBranchTree: [BranchNode] = []
    private(set) var remoteBranchTree: [BranchNode] = []

    var currentBranch: BranchRef? { branches.first { $0.isHead } }
    var localBranches: [BranchRef] { branches.filter { !$0.isRemote } }
    var isBusy: Bool { activity != nil }
    var hasHEAD: Bool { headSHA != nil }
    var canQuickStash: Bool {
        hasHEAD && !isBusy && !isMerging && status.all.contains { $0.kind != .untracked }
    }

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
        if watcher == nil, isActive || requested == .all { startWatching() }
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
        // 写操作途中的状态不完整，结束后会完整刷新一次。
        guard !writing else { return }
        let dir = directory
        let generation = stateGeneration
        @Sendable func read(_ group: RepositoryRefresh, _ arguments: [String], allowed: Set<Int32> = [0]) async -> GitOutput? {
            guard batch.contains(group) else { return nil }
            return try? await Git.run(arguments, in: dir, readOnly: true, allowedStatus: allowed)
        }
        let combined = batch.contains([.status, .head])
        let branchOptions = combined ? ["--branch", "--no-ahead-behind"] : ["--no-branch"]
        async let statusOutput = read(.status, ["status", "--porcelain=v2", "-z", "--untracked-files=all"] + branchOptions)
        async let refsOutput = read(.branches, ["for-each-ref", "--format=" + RefParser.format, "refs/heads", "refs/remotes"])
        async let remotesOutput = read(.remotes, ["remote"])
        async let headOutput = combined ? nil : read(.head, ["symbolic-ref", "--short", "-q", "HEAD"], allowed: [0, 1])
        async let shaOutput = combined ? nil : read(.head, ["rev-parse", "--verify", "-q", "HEAD"], allowed: [0, 1])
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
        let snapshot = (await statusOutput).map { StatusParser.Snapshot($0.data) }
        let statusData = snapshot?.records, refsData = (await refsOutput)?.data
        let previousBranchData = lastBranchData
        let previousData = lastStatusData, previousFiles = lastFileSnapshot, previousStatus = status
        let prepareRows = loaded || isActive || batch != .tabSummary
        let needsInitialRows = prepareRows && !fileRowsPrepared
        typealias Changes = (files: StatusParser.FileSnapshot?, statusChanged: Bool, unstaged: [FileTreeRow]?, staged: [FileTreeRow]?)
        let (changes, newBranches) = await Task.detached(priority: .userInitiated) { () -> (Changes?, [BranchRef]?) in
            let refs = refsData.flatMap { data in
                data == previousBranchData ? nil : RefParser.parse(String(decoding: data, as: UTF8.self))
            }
            guard let snapshot else { return (nil, refs) }
            let changed = snapshot.records != previousData
            guard changed || needsInitialRows else { return (nil, refs) }
            let files = changed ? snapshot.fileSnapshot(reusing: previousFiles) : nil
            let parsed = files?.status ?? previousStatus
            let unstagedChanged = parsed.unstaged != previousStatus.unstaged
            let stagedChanged = parsed.staged != previousStatus.staged
            let unstaged = prepareRows && (needsInitialRows || unstagedChanged) ? FileTree.rows(for: parsed.unstaged) : nil
            let staged = prepareRows && (needsInitialRows || stagedChanged) ? FileTree.rows(for: parsed.staged) : nil
            return ((files, unstagedChanged || stagedChanged, unstaged, staged), refs)
        }.value
        let newRemotes = (await remotesOutput)?.text.split(separator: "\n").map(String.init)
        var head = (await headOutput)?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var sha = (await shaOutput)?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if combined {
            head = snapshot?.branch
            sha = snapshot?.oid
            if sha == "(initial)" { sha = "" }
            // Git uses the same header for detached HEAD and a branch literally named "(detached)".
            if head == nil || head == "(detached)" {
                head = await read(.head, ["symbolic-ref", "--short", "-q", "HEAD"], allowed: [0, 1])?.text.trimmingCharacters(in: .newlines)
            }
            if sha == nil {
                sha = await read(.head, ["rev-parse", "--verify", "-q", "HEAD"], allowed: [0, 1])?.text.trimmingCharacters(in: .newlines)
            }
        }

        guard generation == stateGeneration else { return }
        let previousSelection = selectedChange
        if let statusData { lastStatusData = statusData }
        if let (files, statusChanged, unstaged, staged) = changes {
            if let files {
                lastFileSnapshot = files
                if statusChanged { status = files.status }
            }
            fileRowsPrepared = prepareRows
            if let unstaged { expandedUnstaged = unstaged; updateRows(staged: false) }
            if let staged { expandedStaged = staged; updateRows(staged: true) }
        }
        if batch.contains(.status) || batch.contains(.selectedDiff) {
            let kept = selectedChangeIDs.filter(status.contains(id:))
            if kept != selectedChangeIDs { selectedChangeIDs = kept }
            else if selectedChange != nil, batch.contains(.selectedDiff) || previousSelection != selectedChange { reloadChangeDiff() }
        }
        // 窗口每次激活都会刷新；几百个标签的解析和比较放到后台，不占用主线程。
        let tagsResult = await tagsOutput, stashResult = await stashOutput, worktreeResult = await worktreeOutput
        let previousTags = tags
        let (newTags, newStashes, trees) = await Task.detached(priority: .userInitiated) {
            (tagsResult.map { TagParser.parse($0.text) }.flatMap { $0 == previousTags ? nil : $0 },
             stashResult.map { StashParser.parse($0.text) },
             worktreeResult.map { WorktreeParser.parse($0.data) })
        }.value
        guard generation == stateGeneration else { return }
        // Full rescans also cover refs outside the standard namespaces, which
        // Git includes in a history search with --all.
        let searchReferencesChanged = batch == .all || newBranches != nil || newTags != nil
            || newStashes.map { $0 != stashes } == true || trees.map { $0 != worktrees } == true
            || sha.map { ($0.isEmpty ? nil : $0) != headSHA } == true
        if let newTags, tags != newTags { tags = newTags; historyDirty = true }
        if let newStashes, stashes != newStashes { stashes = newStashes }
        if let trees, worktrees != trees { worktrees = trees }
        if newBranches != nil || (newRemotes != nil && newRemotes != remotes) {
            let updatedBranches = newBranches ?? branches
            let updatedRemotes = newRemotes ?? remotes
            let branchesChanged = newBranches != nil
            let (local, remote) = await Task.detached(priority: .userInitiated) {
                (branchesChanged ? BranchTree.local(updatedBranches) : nil,
                 BranchTree.remotes(updatedBranches, remotes: updatedRemotes))
            }.value
            guard generation == stateGeneration else { return }
            if let local { localBranchTree = local }
            remoteBranchTree = remote
            if let newBranches { branches = newBranches }
            if let newRemotes, remotes != newRemotes { remotes = newRemotes }
            historyDirty = true
        }
        if let refsData { lastBranchData = refsData }
        if let head {
            let branch = head.isEmpty ? nil : head
            if headBranch != branch { headBranch = branch; historyDirty = true }
        }
        if let sha {
            let revision = sha.isEmpty ? nil : sha
            if headSHA != revision { headSHA = revision; historyDirty = true }
        }
        if searchReferencesChanged { historySearchRevision += 1 }
        if batch.contains(.operation) {
            await updateMergeState(OperationState.detect(gitDirectory: info.gitDirectory))
            guard generation == stateGeneration else { return }
        }
        if let newBranches, !filteredRefs.isEmpty {
            let existing = Set(newBranches.map(\.fullName))
            filteredRefs.removeAll {
                ($0.hasPrefix("refs/heads/") || $0.hasPrefix("refs/remotes/")) && !existing.contains($0)
            }
        }
        if batch.contains(.tags), !filteredRefs.isEmpty {
            let existing = Set(tags.map(\.id))
            filteredRefs.removeAll { $0.hasPrefix("refs/tags/") && !existing.contains($0) }
        }
        if !loaded, batch == .all {
            loaded = true
            if let current = currentBranch { expandedNodes.formUnion(BranchTree.ancestorIDs(of: current)) }
        }

        let stashChanged = includeStashHistory && batch.contains(.stashes) && historyReferences != loadedHistoryRefs
        guard loaded, stashChanged || !batch.intersection([.head, .branches, .tags, .remotes]).isEmpty else { return }
        // A filter query may already have parsed the page while its graph is still being published.
        await filterHistoryTask?.value
        if historyDirty || loadedHistoryRefs != historyReferences || stashChanged || (historyReferences.includeReflog && batch == .all) {
            historyDirty = false
            await loadCommits()
        }
    }

    func loadOlderCommits() async {
        guard hasOlderCommits, !loadingHistory, loadedHistoryRefs == historyReferences else { return }
        await loadCommits(append: true)
    }

    private func loadCommits(append: Bool = false, replacingLimit: Int? = nil) async {
        guard !Task.isCancelled else { return }
        if loadedHistoryRefs != historyReferences { historyLimit = Self.historyPageSize }
        let limit = append ? Self.historyPageSize : replacingLimit ?? historyLimit
        let boundary = append ? loadedCommits.last?.sha : nil
        historyGeneration += 1
        let generation = historyGeneration, refs = historyReferences
        loadingHistory = true
        defer { if generation == historyGeneration { loadingHistory = false } }
        var arguments = ["log", "--topo-order", "-n", String(limit + (boundary == nil ? 1 : 2)), "-z", "--decorate=full", "--format=" + LogParser.format]
        if boundary != nil { arguments.append("--skip=\(loadedCommits.count - 1)") }
        if refs.firstParent { arguments.append("--first-parent") }
        if refs.includeReflog { arguments.append("--reflog") }
        var input: String?
        if !refs.hidden.isEmpty {
            // Start from visible refs. Subtracting the ancestry of a hidden ref would also remove shared commits.
            var candidates = refs.included
            if candidates.isEmpty {
                candidates = branches.map(\.fullName) + tags.map(\.id)
                if headBranch == nil, hasHEAD { candidates.append("HEAD") }
            }
            let visible = candidates.filter { !refs.hidden.contains($0) } + refs.stashTips
            input = visible.isEmpty ? "" : visible.joined(separator: "\n") + "\n"
            arguments.append("--stdin")
        } else if filteredRefs.isEmpty {
            arguments += ["--branches", "--remotes", "--tags"]
            if hasHEAD { arguments.append("HEAD") }
            if !refs.stashTips.isEmpty {
                arguments.append("--stdin")
                input = refs.stashTips.joined(separator: "\n") + "\n"
            }
        } else {
            arguments += filteredRefs
        }
        let remoteRefs = Set(branches.lazy.filter(\.isRemote).map(\.fullName))
        let data: Data
        do {
            if input == "" { data = Data() }
            else { data = try await Git.run(arguments + ["--"], in: directory, input: input, readOnly: true).data }
        } catch {
            guard !Task.isCancelled, generation == historyGeneration, refs == historyReferences else { return }
            if loadedHistoryRefs == refs, !loadedCommits.isEmpty {
                historyDirty = true
                failure = Failure(title: "Could not load history", message: error.localizedDescription)
                return
            }
            hasOlderCommits = false
            loadedHistoryRefs = nil
            loadedCommits = []; commitPositions = [:]; commits = []; graph = []
            selectedCommitSHA = nil
            return
        }
        let parsed = await Task.detached(priority: .userInitiated) { LogParser.parse(data, remoteRefs: remoteRefs, hiding: refs.hidden) }.value
        guard !Task.isCancelled, generation == historyGeneration, refs == historyReferences else { return }
        if let boundary, parsed.first?.sha != boundary {
            // Git refs moved between requests. Reconcile the expanded history from its new tips.
            await loadCommits(replacingLimit: loadedCommits.count + limit)
            return
        }
        let page = parsed.dropFirst(boundary == nil ? 0 : 1)
        let previousCount = loadedCommits.count
        loadedHistoryRefs = refs
        hasOlderCommits = page.count > limit
        if append {
            loadedCommits.append(contentsOf: page.prefix(limit))
            historyLimit = previousCount + limit
        } else {
            loadedCommits = Array(page.prefix(limit))
            historyLimit = limit
        }
        let loaded = Set(loadedCommits.map(\.sha))
        collapsedMerges = collapsedMerges.filter(loaded.contains)
        // 历史已换新，之前排队的折叠计算由这一次代替。
        collapseTask?.cancel()
        // 目标不在新读到的历史里就不再等它，免得以后加载更早的提交时突然跳过去。
        if await applyCollapse(appending: append), !append { pendingCommit = nil }
    }

    private func scheduleCollapse() {
        collapseTask?.cancel()
        collapseTask = Task { await applyCollapse() }
    }

    /// 按折叠状态得到可见提交并重新排布提交图。计算期间状态又变了时放弃结果并返回 false。
    @discardableResult
    private func applyCollapse(appending: Bool = false) async -> Bool {
        let all = loadedCommits, collapsed = collapsedMerges, head: Set<String> = headSHA.map { [$0] } ?? []
        let headSHA = headSHA, firstParent = firstParentOnly
        let stashTips = Set(historyReferences.stashTips)
        let previousGraph = appending ? graph : []
        let previousWidth = graphWidth
        let (visible, positions, layout, onBranch) = await Task.detached(priority: .userInitiated) { () -> ([Commit], [String: Int], (rows: [GraphRow], width: Int), Set<String>?) in
            // stash 的第二、三个父节点是索引和未跟踪文件快照。保留另有引用指向的快照，
            // 仅折叠储藏专有的边，原始提交和分页边界仍与 Git 的输出一致。
            var hidden = Set<String>()
            if !stashTips.isEmpty {
                // 同一秒内保存的两份 stash 可能共用同一份 index 对象。
                for commit in all where stashTips.contains(commit.sha) {
                    hidden.formUnion(commit.parents.dropFirst())
                }
                hidden.subtract(head)
                hidden.subtract(stashTips)
                for commit in all {
                    if !commit.refs.isEmpty { hidden.remove(commit.sha) }
                    if stashTips.contains(commit.sha) {
                        if let base = commit.parents.first { hidden.remove(base) }
                    } else {
                        hidden.subtract(commit.parents)
                    }
                }
            }
            hidden.formUnion(MergeCollapse.hiddenCommits(in: all, collapsed: collapsed, protected: head.union(stashTips)))
            var shown = MergeCollapse.visible(all, hiding: hidden)
            if firstParent || !stashTips.isEmpty {
                shown = shown.map { commit in
                    guard commit.parents.count > 1, firstParent || stashTips.contains(commit.sha) else { return commit }
                    return Commit(sha: commit.sha, parents: Array(commit.parents.prefix(1)), author: commit.author,
                                  email: commit.email, date: commit.date, refs: commit.refs, subject: commit.subject,
                                  hasBody: commit.hasBody)
                }
            }
            let reachable = headSHA.map { MergeCollapse.reachable(from: $0, in: all) } ?? []
            let visible = hidden.isEmpty ? all : all.filter { !hidden.contains($0.sha) }
            var positions: [String: Int] = [:]
            positions.reserveCapacity(visible.count)
            for index in visible.indices { positions[visible[index].sha] = index }
            // Folding can change an edge at the page boundary. Keep only unchanged graph rows.
            let prefixCount = zip(previousGraph, shown).prefix {
                $0.0.sha == $0.1.sha && $0.0.parents == $0.1.parents
            }.count
            let lanes = prefixCount > 0 ? previousGraph[prefixCount - 1].after : []
            let suffix = CommitGraph.layout(Array(shown.dropFirst(prefixCount)), startingLanes: lanes)
            let rows = previousGraph.prefix(prefixCount) + suffix.rows
            let width = prefixCount == previousGraph.count && prefixCount > 0 ? previousWidth :
                (previousGraph.prefix(prefixCount).map(\.usedColumns).max() ?? 1)
            return (visible, positions, (Array(rows), max(width, suffix.width)), reachable.isEmpty ? nil : reachable)
        }.value
        guard !Task.isCancelled, loadedHistoryRefs == historyReferences, all == loadedCommits, collapsed == collapsedMerges,
              firstParent == firstParentOnly, headSHA == self.headSHA else { return false }
        commitPositions = positions
        commits = visible
        currentBranchCommits = onBranch
        graph = layout.rows
        graphWidth = layout.width
        if let target = pendingCommit, positions[target] != nil {
            pendingCommit = nil
            selectedCommitSHA = target
            scroll(to: target)
        } else if selectedCommitSHA.flatMap({ positions[$0] }) == nil {
            selectedCommitSHA = [collapseFallback, headSHA].compactMap { $0 }.first { positions[$0] != nil } ?? visible.first?.sha
        }
        collapseFallback = nil
        return true
    }

    func isCollapsed(_ commit: Commit) -> Bool { collapsedMerges.contains(commit.sha) }

    /// 点击合并节点：折叠或展开该合并带入的分支提交。
    func toggleCollapse(_ commit: Commit) {
        guard commit.parents.count > 1 else { return }
        if collapsedMerges.contains(commit.sha) { collapsedMerges.remove(commit.sha) } else { collapsedMerges.insert(commit.sha) }
        collapseFallback = commit.sha
        scheduleCollapse()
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
        let message = await readMessage("SQUASH_MSG")
        guard !message.isEmpty else { prefilledSquashMessage = nil; return }
        guard message != prefilledSquashMessage, !status.staged.isEmpty,
              commitSubject.isEmpty, commitDescription.isEmpty else { return }
        prefilledSquashMessage = message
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
        let ok = await perform("Merging \(target.label)…", mayConflict: true) {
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
        if ok || enteredConflict, !conflictedFiles.isEmpty { showConflictsIfAny() }
    }

    /// 操作可能已在终端结束或切换，按钮对应的操作必须仍是当前工作树中的那个。
    /// expected 为弹出确认时的操作，默认取当前显示的。
    func verifyDisplayedOperation(_ expected: OperationState? = nil) throws {
        let current = OperationState.detect(gitDirectory: info.gitDirectory)
        guard current == displayedOperation, expected == nil || current == expected else {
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

    func reloadChangeDiff() {
        diffTask?.cancel()
        changeDiffError = nil
        guard let file = selectedChange, file.kind != .conflicted else {
            changeDiffSource = nil
            if !changeDiff.isEmpty { changeDiff = [] }
            return
        }
        let source = FileDiffSource(file, scope: .changes, in: directory)
        if source.prefersImagePreview {
            // 图片直接读两端内容，避免先把二进制文件做文本 diff。SVG 源码按需加载。
            changeDiffSource = source
            changeDiffVersion &+= 1
            changeDiff = []
            return
        }
        if changeDiffSource != source {
            changeDiffSource = nil
            if !changeDiff.isEmpty { changeDiff = [] }
        }
        diffTask = Task {
            do {
                let lines = try await source.preview()
                guard !Task.isCancelled else { return }
                changeDiffSource = source
                changeDiffVersion &+= 1
                changeDiff = lines
            } catch {
                guard !Task.isCancelled else { return }
                changeDiffSource = source
                changeDiffError = error.localizedDescription
                changeDiff = []
            }
        }
    }

    // MARK: - 提交详情

    private(set) var commitPositions: [String: Int] = [:]
    var selectedCommit: Commit? {
        guard let sha = selectedCommitSHA, let index = commitPositions[sha],
              commits.indices.contains(index), commits[index].sha == sha else { return nil }
        return commits[index]
    }

    func reloadCommitDetail() {
        detailTask?.cancel()
        if commitDetailFailure != nil { commitDetailFailure = nil }
        guard section == .commits, !detailsCollapsed else { return }
        guard let commit = selectedCommit else {
            commitDetailSlow = false
            commitDetail = nil
            selectedCommitFileID = nil
            return
        }
        let dir = directory
        let mode = detailMode
        let previousFileID = selectedCommitFileID
        detailTask = Task {
            // 读取一般只要几十毫秒：先保留上一个提交的详情，超过 250ms 才换成加载圈。
            let slow = Task {
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled { self.commitDetailSlow = true }
            }
            defer { slow.cancel() }
            var files: [FileChange] = [], rows: [FileTreeRow] = []
            var message = commit.subject, committer = "", committerEmail = ""
            var committedAt: Date?
            do {
                if mode != .tree {
                    // 摘要和列表共用一次 git show。NUL 分隔的头字段不受说明中的换行和控制字符影响。
                    let format = mode == .commit ? "%cn%x00%ce%x00%ct%x00%B%x00" : ""
                    let result = try await Git.run(["show", "--no-show-signature", "--format=" + format,
                                                    "--name-status", "-z", "-M", "--diff-merges=first-parent",
                                                    commit.sha, "--"], in: dir, readOnly: true)
                    try Task.checkCancellation()
                    var changes = result.data
                    if mode == .commit {
                        let fields = changes.split(separator: 0, maxSplits: 4, omittingEmptySubsequences: false)
                        guard fields.count == 5 else { throw CocoaError(.fileReadCorruptFile) }
                        committer = String(decoding: fields[0], as: UTF8.self)
                        committerEmail = String(decoding: fields[1], as: UTF8.self)
                        committedAt = TimeInterval(String(decoding: fields[2], as: UTF8.self)).map(Date.init(timeIntervalSince1970:))
                        message = String(decoding: fields[3], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        changes = fields[4]
                    }
                    (files, rows) = await Task.detached(priority: .userInitiated) { [changes] in
                        let files = NameStatusParser.parse(changes)
                        return (files, mode == .changes ? FileTree.rows(for: files) : [])
                    }.value
                }
            } catch {
                guard !Task.isCancelled else { return }
                // 不用空白详情替换之前的内容，由详情区说明原因并提供重试。
                commitDetailFailure = DetailFailure(sha: commit.sha, mode: mode, message: error.localizedDescription)
                commitDetailSlow = false
                return
            }
            guard !Task.isCancelled else { return }
            if commit.sha != commitDetail?.commit.sha { collapsedCommitFolders = [] }
            commitDetail = CommitDetail(commit: commit, mode: mode, message: message, committer: committer,
                                        committerEmail: committerEmail, committedAt: committedAt,
                                        files: files, expandedRows: rows, rows: FileTree.visibleRows(rows, collapsed: collapsedCommitFolders))
            if mode == .changes {
                // Git 按路径排序，树形列表会将文件夹排在前面。优先保留上次查看的文件。
                selectedCommitFileID = previousFileID.flatMap { id in files.contains { $0.id == id } ? id : nil }
                    ?? commitDetail?.rows.first(where: \.isFile)?.id ?? files.first?.id
            }
            commitDetailSlow = false
        }
    }

    /// 点击提交详情文件树中的文件夹：展开 / 收起。
    func toggleCommitFolder(_ path: String) {
        if collapsedCommitFolders.contains(path) { collapsedCommitFolders.remove(path) } else { collapsedCommitFolders.insert(path) }
        guard let detail = commitDetail else { return }
        commitDetail?.rows = FileTree.visibleRows(detail.expandedRows, collapsed: collapsedCommitFolders)
    }

    // MARK: - 分支过滤

    private func updateReferences(_ change: (inout ReferencePreferences) -> Void) {
        var state = ReferencePreferences.load(referenceKey, defaults: referenceDefaults)
        change(&state)
        if state != referencePreferences { state.save(referenceKey, defaults: referenceDefaults) }
    }

    func togglePin(_ ref: String) { updateReferences { $0.togglePin(ref) } }

    func toggleHistoryVisibility(_ ref: String) {
        section = .commits
        updateReferences { state in
            if state.hidden.contains(ref) { state.hidden.remove(ref) } else { state.hidden.insert(ref) }
        }
    }

    func isFiltered(_ ref: BranchRef) -> Bool { filteredRefs.contains(ref.fullName) }

    /// 过滤标签，如 'feature/x'、'origin/feature/x'。
    var filterLabels: [String] {
        filteredRefs.map { name in
            branches.first { $0.fullName == name }?.name ?? tags.first { $0.id == name }?.name ?? String(name.prefix(12))
        }
    }

    /// 点击分支的过滤图标：加入或移出过滤；本地分支同时带上它的上游远程分支（与 Fork 一致）。
    func toggleFilter(_ ref: BranchRef) {
        updateReferences { state in
            state.hidden.remove(ref.fullName)
            if let upstream = upstreamRef(of: ref) { state.hidden.remove(upstream.fullName) }
        }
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

    func showHistory(of ref: String, at sha: String) {
        updateReferences { $0.hidden.remove(ref) }
        section = .commits
        filteredRefs = [ref]
        reloadCommitsForFilter(scrollTo: sha)
    }

    func setAllMergesCollapsed(_ collapsed: Bool) {
        collapsedMerges = collapsed ? Set(loadedCommits.filter { $0.parents.count > 1 && stashesBySHA[$0.sha] == nil }.map(\.sha)) : []
        scheduleCollapse()
    }

    func clearFilter() {
        updateReferences { $0.hidden.removeAll() }
        removeInclusionFilter()
    }

    func removeInclusionFilter() {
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
        filterHistoryTask?.cancel()
        filterHistoryTask = Task { await loadCommits() }
    }

    func reveal(_ ref: BranchRef) {
        guard !referencePreferences.hidden.contains(ref.fullName) else { return }
        reveal(sha: ref.sha, refName: ref.fullName)
    }
    func reveal(sha: String) { reveal(sha: sha, refName: sha) }
    func reveal(_ tag: TagRef) {
        guard !referencePreferences.hidden.contains(tag.id) else { return }
        reveal(sha: tag.sha, refName: tag.id)
    }

    /// 搜索、reflog、父提交和 HEAD 都可定位到当前加载范围之外的不可变提交。
    func revealCommit(_ sha: String) {
        guard [40, 64].contains(sha.utf8.count), sha.utf8.allSatisfy({
            (48...57).contains($0) || (97...102).contains($0)
        }) else { return }
        reveal(sha: sha, refName: sha)
    }

    /// 独立详情窗口只读取要看的提交，不刷新引用、远程和历史，也不监听目录。
    private(set) var isStandalone = false
    /// 来源仓库的远程引用，用来识别提交上的远程分支标签。
    private var standaloneRemoteRefs: Set<String> = []

    func showOnly(_ commit: Commit, remoteRefs: Set<String>? = nil) {
        isStandalone = true
        if let remoteRefs { standaloneRemoteRefs = remoteRefs }
        loadedCommits = [commit]
        commits = [commit]
        commitPositions = [commit.sha: 0]
        section = .commits
        selectedCommitSHA = commit.sha
    }

    private func loadStandalone(_ sha: String) {
        filterHistoryTask?.cancel()
        filterHistoryTask = Task {
            do {
                let data = try await Git.run(["log", "-1", "-z", "--decorate=full", "--format=" + LogParser.format, sha, "--"],
                                             in: directory, readOnly: true).data
                if !Task.isCancelled, let commit = LogParser.parse(data, remoteRefs: standaloneRemoteRefs).first { showOnly(commit) }
            } catch {
                if !Task.isCancelled { failure = Failure(title: "Could not read commit", message: error.localizedDescription) }
            }
        }
    }

    private func reveal(sha: String, refName: String) {
        if isStandalone { loadStandalone(sha); return }
        section = .commits
        if loadedHistoryRefs == historyReferences, commitPositions[sha] != nil {
            pendingCommit = nil
            selectedCommitSHA = sha
            scroll(to: sha)
        } else if loadedHistoryRefs == historyReferences, loadedCommits.contains(where: { $0.sha == sha }) {
            pendingCommit = sha
            collapsedMerges.subtract(MergeCollapse.enclosing(sha, in: loadedCommits, collapsed: collapsedMerges))
            scheduleCollapse()
        } else {
            // 目标在当前过滤或已加载范围以外时，从该引用读取一页历史。
            if pendingCommit == sha, filteredRefs == [refName] { return }
            filteredRefs = [refName]
            reloadCommitsForFilter(scrollTo: sha)
        }
    }

    func selectHistoryRow(_ sha: String) {
        pendingCommit = nil
        handledScroll = scrollSerial
        selectedCommitSHA = sha
    }

    // MARK: - 操作

    /// 最近一次 perform 是否因新出现的冲突而停下（由 Resolve 面板处理，不算失败）。
    private(set) var enteredConflict = false

    /// cancellable 标记包含网络命令的操作：执行期间可以用 cancelActivity() 终止。
    @discardableResult
    func perform(_ label: String, mayConflict: Bool = false, cancellable: Bool = false, _ body: () async throws -> Void) async -> Bool {
        enteredConflict = false
        guard activity == nil else { NSSound.beep(); return false }
        guard Self.busyWorktrees.insert(worktreeKey).inserted else {
            failure = Failure(title: "Repository busy", message: "Another Twig window is operating on this working tree.")
            return false
        }
        defer { Self.busyWorktrees.remove(worktreeKey) }
        activity = label
        writing = true
        stateGeneration &+= 1
        let cancellation = cancellable ? GitCancellation() : nil
        activityCancellation = cancellation
        canCancelActivity = cancellable
        let entry = RepositoryActivity(name: label)
        record(entry)
        let previousOperation = displayedOperation
        let hadConflicts = !conflictedFiles.isEmpty
        var commandError: Error?
        let log = GitActivityLog()
        do {
            try await GitActivityLog.$current.withValue(log) {
                try await GitCancellation.$current.withValue(cancellation) { try await body() }
            }
        } catch { commandError = error }
        activityCancellation = nil
        if canCancelActivity { canCancelActivity = false }
        writing = false
        stateGeneration &+= 1
        await refresh()
        activity = nil
        let cancelled = commandError is CancellationError
        if let i = activities.firstIndex(where: { $0.id == entry.id }) {
            var finished = entry
            finished.finished = Date()
            finished.cancelled = cancelled
            finished.failed = commandError != nil && !cancelled
            finished.output = log.transcript(endingWith: cancelled ? nil : commandError)
            if cancelled { finished.output += (finished.output.isEmpty ? "" : "\n\n") + "Cancelled." }
            if finished.output.isEmpty { finished.output = "Completed." }
            activities[i] = finished
        }
        scheduleEventRefresh()
        if let error = commandError {
            // 仅新产生的未合并索引项由 Resolve 面板处理。hook、锁或其他失败保留原始错误。
            enteredConflict = mayConflict && (error as? GitError)?.status == 1 && !conflictedFiles.isEmpty
                && (!hadConflicts || previousOperation != displayedOperation)
            if !enteredConflict, !cancelled {
                failure = Failure(title: label.replacingOccurrences(of: "…", with: "") + " failed", message: error.localizedDescription)
            }
            return false
        }
        return true
    }

    /// 终止正在进行的远程操作，释放工作树占用；在活动记录里标为已取消。
    func cancelActivity() {
        canCancelActivity = false
        activityCancellation?.cancel()
    }

    func stage(_ files: [FileChange], allChanges: Bool = false) async {
        guard !files.isEmpty else { return }
        let previous = selectedChangeIDs
        let ok = await perform("Staging…") {
            if allChanges {
                try await Git.run(["add", "-A"], in: directory)
                return
            }
            // 只选了已跟踪文件时，刷新后同名目录中新出现的文件也不应被加入索引。
            let trackedOnly = files.allSatisfy { $0.kind == .modified || $0.kind == .deleted }
            let input = trackedOnly ? Self.pathspec(files.map(\.path)) : try transferPathspec(files, unstaging: false)
            try await Git.run(["add", trackedOnly ? "-u" : "-A", "--pathspec-from-file=-", "--pathspec-file-nul"],
                              in: directory, input: input)
        }
        if ok { moveSelection(previous, files: files, toStaged: true) }
    }

    func unstage(_ files: [FileChange]) async {
        guard !files.isEmpty else { return }
        let previous = selectedChangeIDs
        let ok = await perform("Unstaging…") {
            let input = try transferPathspec(files, unstaging: true)
            if hasHEAD {
                try await Git.run(["reset", "-q", "HEAD", "--pathspec-from-file=-", "--pathspec-file-nul"], in: directory,
                                  input: input)
            } else {
                try await Git.run(["rm", "--cached", "-r", "-q", "--pathspec-from-file=-", "--pathspec-file-nul"], in: directory,
                                  input: input)
            }
        }
        if ok { moveSelection(previous, files: files, toStaged: false) }
    }

    /// Git 的 literal 路径仍会递归匹配同名目录。删除旧文件时只操作该文件，
    /// 恢复文件会挤掉索引中同名目录的子项，必须先确认这些子项也在选择中。
    private func transferPathspec(_ files: [FileChange], unstaging: Bool) throws -> String {
        var removed = Set<String>(), written = Set<String>()
        for file in files {
            if unstaging ? [.added, .copied, .renamed].contains(file.kind) : file.kind == .deleted {
                removed.insert(file.path)
            } else { written.insert(file.path) }
            if file.kind == .renamed, let old = file.oldPath {
                if unstaging { written.insert(old) } else { removed.insert(old) }
            }
        }
        let selected = written.union(removed)
        guard files.contains(where: { $0.kind != .modified }) else { return Self.pathspec(selected) }
        func parents(_ path: String) -> [String] {
            path.indices.compactMap { path[$0] == "/" ? String(path[..<$0]) : nil }
        }
        let directories = Set(written.flatMap(parents))
        let changes = unstaging ? status.staged : status.unstaged
        func check(_ path: String) throws {
            if directories.contains(path) || parents(path).contains(where: written.contains) {
                throw NSError(domain: "Twig.Transfer", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "This would also change \(path) in the index. Select all affected paths and try again."
                ])
            }
        }
        for file in changes where !selected.contains(file.path) {
            try check(file.path)
            if file.kind == .renamed, let old = file.oldPath { try check(old) }
        }
        // 已选中子文件时 Git 会自动移除挡路的旧文件，传入父路径反而会连带其他子文件。
        var input = Self.pathspec(selected.subtracting(removed.intersection(directories)))
        for path in removed.subtracting(directories) { input += "\0:(exclude,literal)" + path + "/" }
        return input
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

    func commit(openPush: Bool = false) async {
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
            if openPush { sheet = .push }
        }
    }

    private func clearAmendMessage() {
        if let amendMessage, commitSubject == amendMessage.subject, commitDescription == amendMessage.description {
            commitSubject = ""
            commitDescription = ""
        }
        amendMessage = nil
    }

    private func prefillAmendMessage() {
        guard commitSubject.isEmpty, commitDescription.isEmpty, hasHEAD else { return }
        let dir = directory
        Task {
            guard let message = try? await Git.run(["log", "-1", "--format=%B"], in: dir, readOnly: true).text,
                  amend, commitSubject.isEmpty, commitDescription.isEmpty else { return }
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.components(separatedBy: "\n")
            let prefill = (subject: parts.first ?? "",
                           description: parts.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
            amendMessage = prefill
            commitSubject = prefill.subject
            commitDescription = prefill.description
        }
    }

    func fetch() async {
        await perform("Fetching…", cancellable: true) {
            try await Git.run(["fetch", "--all"], in: directory)
        }
    }

    func pull(remote: String?, branch: String?, rebase: Bool, autostash: Bool = false) async {
        let ok = await perform("Pulling…", mayConflict: true, cancellable: true) {
            try await Git.run(GitCommand.pull(remote: remote, branch: branch, rebase: rebase, autostash: autostash), in: directory)
        }
        if ok || enteredConflict { showConflictsIfAny() }
    }

    func push(local: String, remote: String, remoteBranch: String, setUpstream: Bool, force: Bool = false, tags: Bool = false) async {
        await perform("Pushing to \(remote)…", cancellable: true) {
            try await Git.run(GitCommand.push(local: local, remote: remote, remoteBranch: remoteBranch, setUpstream: setUpstream,
                                              force: force, tags: tags), in: directory)
        }
    }

    func checkout(_ ref: BranchRef, openExistingWorktree: Bool = false) async {
        guard !isBusy else { return }
        if ref.isRemote {
            if let tracking = localBranches.first(where: { $0.upstream == ref.name }) {
                await checkout(tracking, openExistingWorktree: openExistingWorktree)
            } else {
                sheet = .checkoutRemote(ref)
            }
            return
        }
        guard !ref.isHead else { return }
        if openExistingWorktree, let worktree = worktree(checkingOut: ref.name), !worktree.isPrunable {
            openWorktree(worktree)
            return
        }
        await perform("Checking out \(ref.name)…") {
            try await Git.run(["switch", ref.name], in: directory)
        }
    }

    func checkoutRemote(_ ref: BranchRef, as localName: String) async {
        await perform("Checking out \(localName)…") {
            try await Git.run(["switch", "-c", localName, "--track", ref.fullName], in: directory)
        }
    }
}
