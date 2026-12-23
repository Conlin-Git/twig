import SwiftUI
import TwigCore

/// All Commits：上方提交图列表，下方提交详情（Commit / Changes）。
struct CommitsView: View {
    @ObservedObject var repo: RepositoryModel

    var body: some View {
        if repo.detailsCollapsed {
            VStack(spacing: 0) {
                history
                Divider()
                CommitDetailView(repo: repo, selection: repo.historySelectionSignal, detail: repo.commitDetailSignal).frame(height: 30)
            }
        } else {
            VSplitView {
                history.frame(minHeight: 140, idealHeight: 330)
                CommitDetailView(repo: repo, selection: repo.historySelectionSignal, detail: repo.commitDetailSignal)
                    .frame(minHeight: 140, idealHeight: 420)
            }
        }
    }

    private var history: some View {
        VStack(spacing: 0) {
            if !repo.filteredRefs.isEmpty || !repo.referencePreferences.hidden.isEmpty {
                FilterBar(repo: repo)
                Divider()
            }
            CommitListView(repo: repo, selection: repo.historySelectionSignal)
        }
    }
}

struct HistoryOptionsMenu: View {
    @ObservedObject var repo: RepositoryModel

    var body: some View {
        Menu {
            Button("Show Current Branch History") {
                if let sha = repo.headSHA { repo.showHistory(of: "HEAD", at: sha) }
            }
            Button("Show All References") { repo.clearFilter() }
                .disabled(repo.filteredRefs.isEmpty && repo.referencePreferences.hidden.isEmpty)
            Divider()
            Toggle("Follow First Parents", isOn: $repo.firstParentOnly)
            Toggle("Include Reflog Commits", isOn: $repo.includeReflogHistory)
                .disabled(!repo.filteredRefs.isEmpty || !repo.referencePreferences.hidden.isEmpty)
            Toggle("Include Stash Commits", isOn: $repo.includeStashHistory)
                .disabled(!repo.filteredRefs.isEmpty)
            Toggle("Show Tag Labels", isOn: $repo.showTagBadges)
            Button("Collapse Loaded Merges") { repo.setAllMergesCollapsed(true) }
            Button("Expand All Merges") { repo.setAllMergesCollapsed(false) }
            Divider()
            Button("Compare Revisions…") { repo.sheet = .compareRevisions(repo.selectedCommit.map { repo.target($0) }) }
            Button("Reflog…") { repo.sheet = .reflog }
        } label: {
            Label("History Options", systemImage: "slider.horizontal.3")
                .labelStyle(.iconOnly)
                .frame(width: 24, height: 24)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!repo.hasHEAD)
        .help("History Options")
    }
}

/// 提交列表上方的过滤说明：Filtered by: 'a', 'b'    Clear filter
private struct FilterBar: View {
    @ObservedObject var repo: RepositoryModel

    var body: some View {
        HStack(spacing: 8) {
            if !repo.filteredRefs.isEmpty {
                (Text("Filtered by: ").foregroundColor(.secondary)
                    + Text(repo.filterLabels.map { "'\($0)'" }.joined(separator: ", ")))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(repo.filterLabels.joined(separator: "\n"))
            }
            if !repo.referencePreferences.hidden.isEmpty {
                Label("\(repo.referencePreferences.hidden.count) hidden", systemImage: "eye.slash")
                    .foregroundStyle(.secondary)
                    .help(repo.referencePreferences.hidden.sorted().joined(separator: "\n"))
            }
            Button("Clear filter") { repo.clearFilter() }
                .buttonStyle(.link)
                .fixedSize()
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(Palette.chrome)
    }
}

// 与 Fork 实测一致：行高 22pt，泳道间距 11pt。
private let rowHeight: CGFloat = 22
private let laneWidth: CGFloat = 11

struct CommitListView: View {
    @ObservedObject var repo: RepositoryModel
    /// 选中行变化只重算这张列表，不经过仓库模型（见 ChangeSignal）。
    @ObservedObject var selection: ChangeSignal
    @FocusState private var focused: Bool

    var body: some View {
        let graphColumns = min(repo.graphWidth, CommitGraph.displayColumns)
        let graphWidth = CGFloat(graphColumns) * laneWidth + 12
        let remotes = Set(repo.remotes)
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                HorizontalOverflowScrollView([.horizontal, .vertical]) {
                    LazyVStack(spacing: 0) {
                        ForEach(repo.commits) { commit in
                            CommitRow(commit: commit,
                                      row: repo.commitPositions[commit.sha].flatMap { repo.graph.indices.contains($0) ? repo.graph[$0] : nil },
                                      graphWidth: graphWidth,
                                      maxColumns: graphColumns,
                                      selected: commit.sha == repo.selectedCommitSHA,
                                      collapsed: repo.isCollapsed(commit),
                                      onCurrentBranch: repo.currentBranchCommits?.contains(commit.sha) ?? true,
                                      isHead: commit.sha == repo.headSHA,
                                      emphasized: focused,
                                      remotes: remotes, showTags: repo.showTagBadges,
                                      onToggleCollapse: { repo.toggleCollapse(commit) })
                                .equatable()
                                .id(commit.sha)
                                // 单击立即选中；双击由同一次手势按系统点击计数识别。
                                // 不再挂单独的双击手势：那样每次单击都要等双击判定超时才响应。
                                .onTapGesture {
                                    repo.selectHistoryRow(commit.sha)
                                    focused = true
                                    if NSApp.currentEvent?.clickCount == 2 {
                                        Task { await repo.checkoutDetached(repo.target(commit)) }
                                    }
                                }
                                .contextMenu { CommitMenu(repo: repo, commit: commit) }
                        }
                        if repo.hasOlderCommits {
                            Button(repo.loadingHistory ? "Loading…" : "Load Older Commits") {
                                Task { await repo.loadOlderCommits() }
                            }
                            .disabled(repo.loadingHistory)
                            .padding(8)
                        }
                    }
                    .frame(width: max(viewport.size.width, 760))
                }
                .background(Palette.history)
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .copyable { repo.selectedCommitSHA }
                .onKeyPress(keys: [.downArrow, .upArrow, .home, .end, .pageUp, .pageDown, .leftArrow, .rightArrow, .return]) { press in
                    guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
                    return handle(press.key, page: max(1, Int(viewport.size.height / rowHeight) - 1), proxy)
                }
                .onChange(of: repo.scrollRequest, initial: true) { _, _ in
                    guard let target = repo.takeScrollRequest() else { return }
                    withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(target, anchor: .center) }
                }
                .overlay {
                    if repo.commits.isEmpty {
                        if !repo.loaded || repo.loadingHistory { Text("Loading…").foregroundStyle(.secondary) }
                        else if !repo.referencePreferences.hidden.isEmpty { Text("No commits from visible references").foregroundStyle(.secondary) }
                        else { Text("No commits yet").foregroundStyle(.secondary) }
                    }
                }
            }
        }
    }

    private func handle(_ key: KeyEquivalent, page: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        switch key {
        case .downArrow: move(1, proxy)
        case .upArrow: move(-1, proxy)
        case .pageDown: move(page, proxy)
        case .pageUp: move(-page, proxy)
        case .home: move(-repo.commits.count, proxy)
        case .end: move(repo.commits.count, proxy)
        case .leftArrow, .rightArrow:
            // 与树形列表一致：左键折叠合并提交带入的分支，右键展开。
            guard let commit = repo.selectedCommit, commit.parents.count > 1,
                  repo.isCollapsed(commit) == (key == .rightArrow) else { return .ignored }
            repo.toggleCollapse(commit)
        case .return:
            guard let commit = repo.selectedCommit else { return .ignored }
            CommitDetailWindow.show(commit, from: repo)
        default: return .ignored
        }
        return .handled
    }

    /// 没有选中的提交时从第一行开始。目标行已可见时 scrollTo 不移动列表。
    private func move(_ offset: Int, _ proxy: ScrollViewProxy) {
        guard !repo.commits.isEmpty else { return }
        let index = repo.selectedCommitSHA.flatMap { repo.commitPositions[$0] }
        let next = index.map { min(max($0 + offset, 0), repo.commits.count - 1) } ?? 0
        repo.selectHistoryRow(repo.commits[next].sha)
        proxy.scrollTo(repo.commits[next].sha)
    }
}

/// Fork 的提交右键菜单。
struct CommitMenu: View {
    @ObservedObject var repo: RepositoryModel
    let commit: Commit

    var body: some View {
        let busy = repo.isBusy
        let branch = repo.headBranch ?? "HEAD"
        let isHead = commit.sha == repo.headSHA
        let blocked = busy || repo.isMerging
        let onBranch = repo.currentBranchCommits?.contains(commit.sha) ?? true
        Button("New Branch…") { repo.sheet = .newBranch(repo.target(commit)) }.disabled(busy)
        Button("New Tag…") { repo.sheet = .newTag(repo.target(commit)) }.disabled(busy)
        Divider()
        Button("Rebase '\(branch)' to Here…") { repo.sheet = .rebase(repo.target(commit)) }
            .disabled(blocked || isHead || repo.headBranch == nil)
        Button("Interactively Rebase '\(branch)' to Here…") { repo.sheet = .interactiveRebase(repo.target(commit)) }
            .disabled(blocked || isHead || !onBranch)
        Divider()
        if let parent = commit.parents.first, commit.parents.count == 1 {
            Menu("Edit This Commit") {
                ForEach(RebaseAction.forkOrder.filter { $0 != .pick }) { action in
                    Button(action.title + "…") {
                        Task { await repo.prepareCommitEdit(commit, parent: parent, action: action) }
                    }
                    .disabled(action.combinesWithPrevious && repo.commits.first(where: { $0.sha == parent })?.parents.isEmpty == true)
                }
            }.disabled(blocked || !onBranch || repo.headBranch == nil)
        }
        Button("Reset '\(branch)' to Here…") { repo.sheet = .reset(commit) }.disabled(blocked)
        Divider()
        Button("Checkout Commit…") { Task { await repo.checkoutDetached(repo.target(commit)) } }.disabled(blocked)
        Button("Cherry-pick Commit…") { repo.sheet = .cherryPick(commit) }.disabled(blocked || isHead || !repo.hasHEAD)
        Button("Revert Commit…") { repo.sheet = .revert(commit) }.disabled(blocked || !repo.hasHEAD)
        Button("Save as Patch…") { repo.savePatch(commit) }.disabled(busy || commit.parents.count > 1)
        Divider()
        Button("Compare Revisions…") { repo.sheet = .compareRevisions(repo.target(commit)) }
        Button("Compare to Local Changes") { repo.sheet = .compare(commit) }
        Divider()
        ForEach(repo.branches.filter { $0.sha == commit.sha }) { ref in
            Menu(ref.name) { BranchMenu(repo: repo, ref: ref) }
        }
        ForEach(repo.tags.filter { $0.sha == commit.sha }) { tag in
            Menu(tag.name) { TagMenu(repo: repo, tag: tag) }
        }
        Button("Copy Commit Info") { Task { await repo.copyCommitInfo(commit) } }
        Button("Copy Commit Message") { Task { await repo.copyCommitMessage(commit) } }
        Button("Copy Subject") { Clipboard.copy(commit.subject) }
        Button("Copy Commit SHA") { repo.copySHA(commit) }.keyboardShortcut("c")
    }
}

private struct CommitRow: View, Equatable {
    let commit: Commit
    let row: GraphRow?
    let graphWidth: CGFloat
    let maxColumns: Int
    let selected: Bool
    let collapsed: Bool
    /// 与 Fork 一致：当前分支的提交标题正常显示，其他分支的提交标题灰显；HEAD 所在行加粗。
    let onCurrentBranch: Bool
    let isHead: Bool
    /// 列表有焦点时选中行用强调色，否则为灰色（与 Fork 一致）。
    let emphasized: Bool
    let remotes: Set<String>
    let showTags: Bool
    let onToggleCollapse: () -> Void

    private var isMerge: Bool { commit.parents.count > 1 }

    /// 选中另一行时只有新旧两行需要重算；比较时忽略回调。
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.selected == rhs.selected && lhs.emphasized == rhs.emphasized && lhs.collapsed == rhs.collapsed
            && lhs.onCurrentBranch == rhs.onCurrentBranch && lhs.isHead == rhs.isHead && lhs.showTags == rhs.showTags
            && lhs.graphWidth == rhs.graphWidth && lhs.maxColumns == rhs.maxColumns
            && lhs.row == rhs.row && lhs.commit == rhs.commit && lhs.remotes == rhs.remotes
    }

    /// 与 Fork 一致：标题紧跟在本行最右侧的泳道之后，而不是统一留出整张图的宽度。
    private var textOffset: CGFloat {
        let used = min(row?.usedColumns ?? 1, maxColumns)
        return GraphCell.x(used - 1, maxColumns) + laneWidth / 2 + 8
    }

    var body: some View {
        let white = selected && emphasized
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(badges, id: \.label) { badge in
                    RefBadge(label: badge.label, color: Palette.lane(row?.column ?? 0), hasRemote: badge.hasRemote)
                }
                subject
                    .lineLimit(1)
                    .foregroundStyle(white ? AnyShapeStyle(Color.white) : onCurrentBranch ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            }
            .padding(.leading, textOffset)
            .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight, alignment: .leading)
            .background(alignment: .leading) {
                GraphCell(row: row, maxColumns: maxColumns, isMerge: isMerge, collapsed: collapsed)
                    .frame(width: graphWidth, height: rowHeight)
                    .overlay(alignment: .topLeading) {
                        // 合并节点可点击：折叠 / 展开该合并带入的分支（与 Fork 一致）。
                        if isMerge, let row {
                            Button(action: onToggleCollapse) { Color.clear.frame(width: 16, height: 16).contentShape(Circle()) }
                                .buttonStyle(.plain)
                                .offset(x: GraphCell.x(row.column, maxColumns) - 8, y: rowHeight / 2 - 8)
                                .help(collapsed ? "Expand merged branch" : "Collapse merged branch")
                        }
                    }
            }
            .clipped()
            HStack(spacing: 5) {
                Avatar(name: commit.author, email: commit.email)
                Text(commit.author).lineLimit(1)
            }
            .frame(width: 155, alignment: .leading)
            Text(commit.shortSHA)
                .frame(width: 76, alignment: .leading)
            Text(Formatters.commitDate(commit.date))
                .lineLimit(1)
                .frame(width: 172, alignment: .leading)
        }
        .font(.system(size: 13, weight: isHead ? .bold : .regular))
        .foregroundStyle(white ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
        .frame(height: rowHeight)
        .padding(.trailing, 8)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 5)
                    .fill(emphasized ? Color.accentColor : Palette.selection)
                    .padding(.horizontal, 5)
            }
        }
        .contentShape(Rectangle())
    }

    /// 标题：Conventional Commits 前缀加粗；有正文时在末尾显示 ↩（与 Fork 一致）。
    private var subject: Text {
        let prefixLength = commit.subjectPrefixLength
        let split = commit.subject.index(commit.subject.startIndex, offsetBy: prefixLength)
        var text = Text(commit.subject[..<split]).bold() + Text(commit.subject[split...])
        if commit.hasBody { text = text + Text(" ↩").foregroundColor(.secondary) }
        return text
    }

    /// 本地分支与同名远程分支指向同一提交时合并为一个标签（左侧带云朵小框），与 Fork 一致。
    private var badges: [(label: RefLabel, hasRemote: Bool)] {
        let remoteNames = Set(commit.refs.lazy.filter { $0.kind == .remote }.map(\.name))
        var merged: Set<String> = []
        var result: [(label: RefLabel, hasRemote: Bool)] = []
        for label in commit.refs where label.kind == .head || label.kind == .local {
            let remote = remotes.sorted().first { remoteNames.contains($0 + "/" + label.name) }
            if let remote { merged.insert(remote + "/" + label.name) }
            result.append((label, remote != nil))
        }
        for label in commit.refs where label.kind == .remote && !merged.contains(label.name) { result.append((label, false)) }
        for label in commit.refs where showTags && label.kind == .tag { result.append((label, false)) }
        return result
    }
}

/// 绘制一行提交图（Fork 风格）：细线；普通提交为实心圆点；合并提交为空心圆，内含折叠（›）/ 展开（⌄）箭头。
private struct GraphCell: View {
    let row: GraphRow?
    let maxColumns: Int
    let isMerge: Bool
    let collapsed: Bool

    static let lineWidth: CGFloat = 1.3

    static func x(_ column: Int, _ maxColumns: Int) -> CGFloat {
        CGFloat(min(max(column, 0), maxColumns - 1)) * laneWidth + laneWidth / 2 + 7
    }

    var body: some View {
        Canvas { context, size in
            guard let row else { return }
            let mid = size.height / 2
            func x(_ column: Int) -> CGFloat { Self.x(column, maxColumns) }
            func stroke(_ path: Path, _ column: Int) {
                context.stroke(path, with: .color(Palette.lane(column)),
                               style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round, lineJoin: .round))
            }
            let lanes = row.drawingLanes
            for lane in lanes where lane.incoming || lane.through {
                let index = lane.column
                var path = Path()
                path.move(to: CGPoint(x: x(index), y: 0))
                if lane.incoming {
                    path.addQuadCurve(to: CGPoint(x: x(row.column), y: mid), control: CGPoint(x: x(index), y: mid))
                } else {
                    path.addLine(to: CGPoint(x: x(index), y: mid))
                }
                stroke(path, index)
            }
            for lane in lanes {
                let index = lane.column
                if lane.outgoing {
                    var path = Path()
                    path.move(to: CGPoint(x: x(row.column), y: mid))
                    path.addQuadCurve(to: CGPoint(x: x(index), y: size.height), control: CGPoint(x: x(index), y: mid))
                    stroke(path, index)
                }
                if lane.through {
                    var path = Path()
                    path.move(to: CGPoint(x: x(index), y: mid))
                    path.addLine(to: CGPoint(x: x(index), y: size.height))
                    stroke(path, index)
                }
            }
            let center = CGPoint(x: x(row.column), y: mid)
            let color = Palette.lane(row.column)
            if isMerge {
                let radius: CGFloat = 6
                let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                context.fill(circle, with: .color(Palette.history))
                context.stroke(circle, with: .color(color), lineWidth: Self.lineWidth + 0.2)
                var chevron = Path()
                if collapsed {
                    chevron.move(to: CGPoint(x: center.x - 1.2, y: center.y - 2.8))
                    chevron.addLine(to: CGPoint(x: center.x + 1.6, y: center.y))
                    chevron.addLine(to: CGPoint(x: center.x - 1.2, y: center.y + 2.8))
                } else {
                    chevron.move(to: CGPoint(x: center.x - 2.8, y: center.y - 1.2))
                    chevron.addLine(to: CGPoint(x: center.x, y: center.y + 1.6))
                    chevron.addLine(to: CGPoint(x: center.x + 2.8, y: center.y - 1.2))
                }
                context.stroke(chevron, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            } else {
                let radius: CGFloat = 3
                context.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                             with: .color(color))
            }
        }
    }
}

struct CommitDetailView: View {
    @ObservedObject var repo: RepositoryModel
    @ObservedObject var selection: ChangeSignal
    @ObservedObject var detail: ChangeSignal
    var separate = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                tabButton("Commit", .commit)
                tabButton("Changes", .changes)
                tabButton("File Tree", .tree)
                Spacer()
                if !separate {
                    Button {
                        if let commit = repo.selectedCommit { CommitDetailWindow.show(commit, from: repo) }
                    } label: { Image(systemName: "arrow.up.forward.square").frame(width: 22, height: 22) }
                        .disabled(repo.selectedCommit == nil)
                        .help("Open in new window")
                        .accessibilityLabel("Open in new window")
                    Divider().frame(height: 15).padding(.horizontal, 3)
                    Button { repo.detailsCollapsed.toggle() } label: {
                        Image(systemName: "rectangle.bottomthird.inset.filled").frame(width: 22, height: 22)
                    }
                    .help(repo.detailsCollapsed ? "Show commit details" : "Hide commit details")
                    .accessibilityLabel(repo.detailsCollapsed ? "Show commit details" : "Hide commit details")
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .foregroundStyle(.secondary)
            .background(Palette.detailTabBar)
            if !repo.detailsCollapsed {
                Divider()
                // 新提交的详情读好之前先留着上一个提交的内容（一般只有几十毫秒），超过 250ms 才显示加载圈。
                if let failure = repo.commitDetailFailure, failure.sha == repo.selectedCommitSHA, failure.mode == repo.detailMode {
                    VStack(spacing: 8) {
                        Text("Could not read commit").font(.headline)
                        Text(verbatim: failure.message).foregroundStyle(.secondary).textSelection(.enabled)
                        Button("Retry") { repo.reloadCommitDetail() }
                    }
                    .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if repo.selectedCommitSHA != nil, let detail = repo.commitDetail,
                   detail.mode == repo.detailMode,
                   detail.commit.sha == repo.selectedCommitSHA || !repo.commitDetailSlow {
                    if repo.detailMode == .commit {
                        CommitInfoView(detail: detail, reveal: repo.revealCommit)
                    } else {
                        summary(detail.commit)
                        Divider()
                        if repo.detailMode == .tree {
                            CommitTreeView(commit: detail.commit.sha, repo: repo).id(detail.commit.sha)
                        } else { changes(detail) }
                    }
                } else if repo.selectedCommitSHA != nil {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Text("No commit selected").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func tabButton(_ title: String, _ value: RepositoryModel.DetailMode) -> some View {
        // detailsCollapsed 是 @Published：写入相同的值也会让整个仓库界面重算，只在确实收起时才改。
        Button { repo.detailMode = value; if repo.detailsCollapsed { repo.detailsCollapsed = false } } label: {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(repo.detailMode == value ? .primary : .secondary)
                .padding(.horizontal, 14)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 5).fill(repo.detailMode == value ? Color.primary.opacity(0.12) : .clear))
        }
    }

    private func summary(_ commit: Commit) -> some View {
        HStack(spacing: 8) {
            Avatar(name: commit.author, email: commit.email, size: 18)
            Text(commit.author)
            Text(commit.shortSHA).foregroundStyle(.secondary)
            Text(Formatters.commitDate(commit.date)).foregroundStyle(.secondary)
            Text(commit.subject).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .textSelection(.enabled)
        .lineLimit(1)
        .font(.system(size: 13))
        .padding(.horizontal, 16)
        .frame(height: 27)
        .background(Palette.chrome)
    }

    private func changes(_ detail: RepositoryModel.CommitDetail) -> some View {
        // 分栏的直接子视图身份要保持不变：换提交、换文件时只重建 ZStack 里面的内容。
        // 否则 HSplitView 每次都会重建整个 NSSplitViewController 的分栏项和焦点链，点选提交明显卡顿。
        HSplitView {
            ZStack {
                // 过滤词、布局等状态跨提交保留，换提交时只更新内容。
                CommitChangedFiles(repo: repo, signal: repo.commitDetailSignal, detail: detail)
            }
            .frame(minWidth: 150, idealWidth: 320)
            ZStack {
                let file = detail.files.first { $0.id == repo.selectedCommitFileID }
                DiffView(source: (detail.commit.sha == repo.selectedCommitSHA ? file : nil).map { FileDiffSource($0, scope: .commit(detail.commit.sha), in: repo.directory) },
                         toolbarFile: file,
                         placeholder: detail.files.isEmpty ? "No changes" : "Select a file")
                    .id(repo.selectedCommitFileID)
            }
            .frame(minWidth: 290, maxWidth: .infinity)
        }
    }

}

/// Commit 页：与 Fork 一致，左侧为右对齐的大写小标签，右侧为内容，提交说明在分隔线下方。
private struct CommitInfoView: View {
    let detail: RepositoryModel.CommitDetail
    let reveal: (String) -> Void

    private let labelWidth: CGFloat = 76

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                    GridRow {
                        Color.clear.frame(width: labelWidth, height: 1)
                        caption("AUTHOR")
                    }
                    GridRow(alignment: .center) {
                        Avatar(name: detail.commit.author, email: detail.commit.email, size: 40)
                            .frame(width: labelWidth, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(detail.commit.author).font(.system(size: 14, weight: .medium))
                                Text(detail.commit.email).font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                            Text(Formatters.longDate(detail.commit.date)).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.bottom, 6)
                    if !detail.committer.isEmpty, detail.committer != detail.commit.author {
                        row("COMMITTER") { Text(detail.committer) }
                    }
                    if !detail.commit.refs.isEmpty {
                        row("REFS") {
                            HStack(spacing: 4) {
                                ForEach(detail.commit.refs, id: \.self) { RefBadge(label: $0, color: Color.secondary) }
                            }
                        }
                    }
                    row("SHA") { Text(detail.commit.sha) }
                    row("PARENTS") {
                        HStack(spacing: 8) {
                            ForEach(detail.commit.parents, id: \.self) { parent in
                                Button { reveal(parent) } label: {
                                    Text(parent.prefix(7)).foregroundStyle(Color.accentColor).underline()
                                }
                                .buttonStyle(.plain)
                                .help("Show parent commit")
                                .contextMenu {
                                    Button("Show Parent Commit") { reveal(parent) }
                                    Button("Copy Parent SHA") { Clipboard.copy(parent) }
                                }
                            }
                        }
                    }
                }
                .textSelection(.enabled)
                .padding(.vertical, 14)
                Divider()
                Text(detail.message)
                    .font(.system(size: 14, weight: .medium))
                    .textSelection(.enabled)
                    .padding(.leading, labelWidth + 14)
                    .padding(.vertical, 14)
                Divider()
            }
            .font(.system(size: 12))
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            caption(title).frame(width: labelWidth, alignment: .trailing)
            content()
        }
    }
}
