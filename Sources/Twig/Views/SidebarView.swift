import SwiftUI
import TwigCore

struct SidebarContainer: View {
    @ObservedObject var workspace: WorkspaceModel
    var onOpen: (String) -> Void = { _ in }
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        content.background(activeState == .inactive ? Palette.inactiveSidebar : Palette.sidebar)
    }

    @ViewBuilder private var content: some View {
        if workspace.repositories.isEmpty {
            RepositoryManagerSidebar(onOpen: onOpen)
        } else {
            // 每个标签的侧边栏常驻，切换标签只切换显示：不重建列表，避免闪动和切换后点击落空，
            // 各标签的分组展开状态也得以保留。
            ZStack {
                ForEach(workspace.repositories) { repo in
                    let selected = repo.id == workspace.selectedID
                    if selected || repo.hasBeenActive {
                        SidebarView(repo: repo, sidebar: repo.sidebarSignal)
                            .opacity(selected ? 1 : 0)
                            .zIndex(selected ? 1 : 0)
                            .allowsHitTesting(selected)
                            .accessibilityHidden(!selected)
                    }
                }
            }
        }
    }
}

/// 空窗口的侧边栏（Fork 的 Repository Manager）：Recent 为最近打开的仓库，Repositories 为打开过的全部仓库（按名称排序）。
struct RepositoryManagerSidebar: View {
    let onOpen: (String) -> Void
    @State private var paths = Recents.paths
    @State private var recentExpanded = true
    @State private var repositoriesExpanded = true

    var body: some View {
        List {
            DisclosureGroup(isExpanded: $recentExpanded) {
                ForEach(paths.prefix(8), id: \.self) { row($0) }
            } label: { title("Recent") }
            DisclosureGroup(isExpanded: $repositoriesExpanded) {
                ForEach(paths.sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }, id: \.self) { row($0) }
            } label: { title("Repositories") }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .environment(\.sidebarRowSize, .small)
        .onAppear { paths = Recents.paths }
    }

    private func name(_ path: String) -> String { (path as NSString).lastPathComponent }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .bold)).foregroundStyle(.primary)
    }

    private func row(_ path: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "folder").font(.system(size: 12)).frame(width: 18)
            Text(name(path)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .foregroundStyle(.primary)
        .help((path as NSString).abbreviatingWithTildeInPath)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onOpen(path) }
        .contextMenu {
            Button("Open") { onOpen(path) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
            Button("Copy Path") { Clipboard.copy(path) }
            Divider()
            Button("Remove from List") { Recents.remove(path); paths = Recents.paths }
        }
    }
}

/// Fork 风格侧边栏：仓库名、Local Changes / All Commits、过滤框、Branches / Remotes 树。
struct SidebarView: View {
    @ObservedObject var repo: RepositoryModel
    /// 过滤词、展开状态和选中行只刷新侧栏（见 ChangeSignal）。
    @ObservedObject var sidebar: ChangeSignal
    @State private var searching = false
    @State private var submodulesExpanded = true
    @State private var branchesExpanded = true
    @State private var remotesExpanded = true
    @State private var tagsExpanded = false
    @State private var pinnedExpanded = true
    @State private var stashesExpanded = true
    @State private var worktreesExpanded = true
    /// 过滤期间手动收起的分组；改变过滤词后重新展开。
    @State private var collapsedMatches: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(repo.info.title)
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                Menu {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([repo.directory]) }
                    Button("Copy Path") { Clipboard.copy(repo.directory.path) }
                    Divider()
                    Button("Refresh") { Task { await repo.refresh() } }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.leading, 34).padding(.trailing, 20)
            .padding(.top, 6)
            .padding(.bottom, 6)

            VStack(spacing: 0) {
                navigationRow("Local Changes" + (repo.status.changedPathCount > 0 ? " (\(repo.status.changedPathCount))" : ""),
                              section: .changes) {
                    // Fork 的图标：叠放的文档上带 ±。
                    ZStack {
                        Image(systemName: "doc.on.doc")
                        Image(systemName: "plusminus").font(.system(size: 6, weight: .bold)).offset(x: -1.5, y: 1.5)
                    }
                }
                navigationRow("All Commits", section: .commits) { Image(systemName: "tray.full.fill") }
            }
            .padding(.horizontal, 16)

            Divider().padding(.top, 8)

            HStack(spacing: 0) {
                modeButton("Repository", search: false) { BranchGlyph(size: 14, lineWidth: 1.5) }
                modeButton("Search Commits", search: true) {
                    Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .medium))
                }
            }
            .padding(.leading, 8)
            .frame(maxWidth: .infinity)
            Divider()

            if searching {
                HistorySearchSidebar(repo: repo, selection: repo.historySelectionSignal, search: repo.commitSearch)
            } else {
                branchFilter
                refList
            }
        }
    }

    private func modeButton<Icon: View>(_ title: String, search: Bool, @ViewBuilder icon: () -> Icon) -> some View {
        Button { searching = search } label: {
            icon()
                .foregroundStyle(searching == search ? Color.accentColor : Color.secondary)
                .frame(width: 40, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(searching == search ? .isSelected : [])
        .help(title)
    }

    private var branchFilter: some View {
        // Fork 的过滤框：高 20pt、12pt 字体、细边框。
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            TextField("Filter", text: $repo.branchFilter)
                .textFieldStyle(.plain)
                .onExitCommand { repo.branchFilter = "" }
                .onChange(of: repo.branchFilter) { _, _ in collapsedMatches = [] }
            if !repo.branchFilter.isEmpty {
                Button { repo.branchFilter = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 6)
        .frame(height: 20)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.25), lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// 导航选中态与当前仓库标签使用相同的底色。
    private func navigationRow<Icon: View>(_ title: String, section: RepositoryModel.Section,
                                           @ViewBuilder icon: () -> Icon) -> some View {
        let selected = repo.section == section && (section != .commits || repo.sidebarSelection == nil)
        return Button {
            repo.sidebarSelection = nil
            repo.section = section
        } label: {
            HStack(spacing: 8) {
                icon().font(.system(size: 13)).frame(width: 18)
                Text(title)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
            .foregroundStyle(Color.primary)
            .padding(.leading, 24).padding(.trailing, 3)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 5).fill(selected ? Palette.selection : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var refList: some View {
        let filter = repo.branchFilter.trimmingCharacters(in: .whitespaces)
        func matches(_ name: String) -> Bool { filter.isEmpty || name.localizedCaseInsensitiveContains(filter) }
        let pins = repo.referencePreferences.pinned.filter { id in (ref(id)?.name ?? tag(id)?.name).map(matches) ?? false }
        let worktrees = repo.otherWorktrees
        let shownWorktrees = worktrees.filter { matches($0.name) }
        let tags = filter.isEmpty ? repo.tags : repo.tags.filter { matches($0.name) }
        let stashes = repo.stashes.filter { matches($0.message) }
        let submodules = repo.submodulePaths.filter(matches)
        let branches = filter.isEmpty ? [] : repo.branches.filter { matches($0.name) }
        let empty = !filter.isEmpty && pins.isEmpty && shownWorktrees.isEmpty && tags.isEmpty && stashes.isEmpty
            && submodules.isEmpty && branches.isEmpty
        /// 过滤时临时展开有匹配项的分组（包括默认收起的 Tags），不改变平时的展开状态。
        func expanded(_ group: String, _ state: Binding<Bool>, hasMatches: Bool) -> Binding<Bool> {
            guard !filter.isEmpty, hasMatches else { return state }
            return Binding(get: { !collapsedMatches.contains(group) },
                           set: { if $0 { collapsedMatches.remove(group) } else { collapsedMatches.insert(group) } })
        }
        // 列表刷新时可能用同一个值回调，不应因此切换视图；再次点击已选中的行由 clickTarget 处理。
        let selection = Binding(get: { repo.sidebarSelection }, set: { value in
            guard value != repo.sidebarSelection else { return }
            DispatchQueue.main.async { if value != repo.sidebarSelection { select(value) } }
        })
        return List(selection: selection) {
            if !pins.isEmpty {
                DisclosureGroup(isExpanded: expanded("Pinned", $pinnedExpanded, hasMatches: true)) {
                    ForEach(pins, id: \.self) { id in
                        Label(ref(id)?.name ?? tag(id)?.name ?? id, systemImage: tag(id) == nil ? "arrow.triangle.branch" : "tag")
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .overlay { clickTarget("pin:" + id) }
                            .tag("pin:" + id)
                    }
                } label: { groupTitle("Pinned") }
            }
            // 与 Fork 一致：分组标题是加粗的普通行，展开箭头在左侧。
            // 与 Fork 一致：有其他工作树时，Worktrees 分组排在最前面。
            if !worktrees.isEmpty {
                DisclosureGroup(isExpanded: expanded("Worktrees", $worktreesExpanded, hasMatches: !shownWorktrees.isEmpty)) {
                    ForEach(shownWorktrees) { WorktreeRow(worktree: $0).tag("wt:" + $0.path) }
                } label: { groupTitle("Worktrees") }
            }
            if filter.isEmpty {
                DisclosureGroup(isExpanded: $branchesExpanded) {
                    ForEach(repo.localBranchTree) { BranchNodeView(node: $0, repo: repo, sidebar: sidebar) }
                } label: { groupTitle("Branches") }
                DisclosureGroup(isExpanded: $remotesExpanded) {
                    ForEach(repo.remoteBranchTree) { BranchNodeView(node: $0, repo: repo, sidebar: sidebar) }
                } label: { groupTitle("Remotes").contextMenu { Button("Add New Remote…") { repo.sheet = .remote(nil) } } }
            } else {
                let local = branches.filter { !$0.isRemote }, remote = branches.filter(\.isRemote)
                DisclosureGroup(isExpanded: expanded("Branches", $branchesExpanded, hasMatches: !local.isEmpty)) {
                    ForEach(local) { BranchRow(ref: $0, title: $0.name, repo: repo).tag($0.fullName) }
                } label: { groupTitle("Branches") }
                DisclosureGroup(isExpanded: expanded("Remotes", $remotesExpanded, hasMatches: !remote.isEmpty)) {
                    ForEach(remote) { BranchRow(ref: $0, title: $0.name, repo: repo).tag($0.fullName) }
                } label: { groupTitle("Remotes") }
            }
            DisclosureGroup(isExpanded: expanded("Tags", $tagsExpanded, hasMatches: !tags.isEmpty)) {
                ForEach(tags) { tag in TagRow(tag: tag).overlay { clickTarget(tag.id) }.tag(tag.id) }
            } label: { groupTitle("Tags") }
            DisclosureGroup(isExpanded: expanded("Stashes", $stashesExpanded, hasMatches: !stashes.isEmpty)) {
                ForEach(stashes) { stash in StashRow(stash: stash).overlay { clickTarget("stash:" + stash.sha) }.tag("stash:" + stash.sha) }
            } label: {
                groupTitle("Stashes").contextMenu {
                    Button("Save Stash…") { repo.sheet = .saveStash([]) }.disabled(repo.status.isEmpty || repo.isBusy)
                }
            }
            DisclosureGroup(isExpanded: expanded("Submodules", $submodulesExpanded, hasMatches: !submodules.isEmpty)) {
                ForEach(submodules, id: \.self) { path in
                    Label(path, systemImage: "shippingbox").lineLimit(1).truncationMode(.middle).help(path).tag("sub:" + path)
                }
            } label: { groupTitle("Submodules") }
        }
        .overlay {
            if empty { Text("No matching items").font(.callout).foregroundStyle(.secondary).allowsHitTesting(false) }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .environment(\.sidebarRowSize, .small)
        .font(.system(size: 13))
        .contextMenu(forSelectionType: String.self) { ids in
            if let ref = ref(ids.first) {
                BranchMenu(repo: repo, ref: ref)
            } else if let tag = tag(ids.first) {
                TagMenu(repo: repo, tag: tag)
            } else if let worktree = worktree(ids.first) {
                Button("Open '\(worktree.name)'") { repo.openWorktree(worktree) }.disabled(worktree.isPrunable)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: worktree.path)]) }
                    .disabled(worktree.isPrunable)
                Divider()
                Button("Delete '\(worktree.name)'…") { Task { await repo.deleteWorktree(worktree) } }
                    .disabled(repo.isBusy || worktree.isMain || worktree.isLocked)
                Divider()
                Button("Copy Path") { repo.copyPath(worktree) }
            } else if let stash = stash(ids.first) {
                StashMenu(repo: repo, stash: stash)
            } else if let path = submodule(ids.first) {
                let folder = repo.directory.appendingPathComponent(path)
                Button("Open '\((path as NSString).lastPathComponent)'") { openSubmodule(path) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                    .disabled(!FileManager.default.fileExists(atPath: folder.path))
                Divider()
                CopyPathButtons(paths: [path], directory: repo.directory)
            }
        } primaryAction: { ids in
            activate(ids.first)
        }
    }

    /// 双击或按回车：检出分支、定位标签、应用储藏、打开工作树或子模块。
    private func activate(_ id: String?) {
        if let ref = ref(id) {
            Task { await repo.checkout(ref, openExistingWorktree: true) }
        } else if let tag = tag(id) {
            repo.reveal(tag)
        } else if let stash = stash(id) {
            repo.sheet = .applyStash(stash)
        } else if let worktree = worktree(id), !worktree.isPrunable {
            repo.openWorktree(worktree)
        } else if let path = submodule(id) {
            openSubmodule(path)
        }
    }

    /// 已选中的行再次点击时列表选区不变，由点击直接切回对应视图。
    private func clickTarget(_ id: String) -> some View {
        RowClickTarget(reference: id) { count in
            if count == 1 { select(id) } else if count == 2 { activate(id) }
        }
        .accessibilityHidden(true)
    }

    private func submodule(_ id: String?) -> String? {
        guard let id, id.hasPrefix("sub:") else { return nil }
        return String(id.dropFirst(4))
    }

    private func openSubmodule(_ path: String) {
        let folder = repo.directory.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) else {
            repo.failure = .init(title: "Open Submodule", message: "The submodule has not been initialized.")
            return
        }
        let window = WorkspaceWindowController.all.first { $0.workspace.repositories.contains { $0 === repo } }
        AppDelegate.shared.open(OpenRequest(paths: [folder.path], placement: .currentWindow), into: window)
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 13, weight: .bold)).foregroundStyle(.primary)
    }

    private func ref(_ id: String?) -> BranchRef? {
        guard let id else { return nil }
        let fullName = id.hasPrefix("pin:") ? String(id.dropFirst(4)) : id
        return repo.branches.first { $0.fullName == fullName }
    }

    private func tag(_ id: String?) -> TagRef? {
        guard let id else { return nil }
        let fullName = id.hasPrefix("pin:") ? String(id.dropFirst(4)) : id
        return repo.tags.first { $0.id == fullName }
    }

    private func worktree(_ id: String?) -> Worktree? {
        guard let id, id.hasPrefix("wt:") else { return nil }
        return repo.otherWorktrees.first { $0.path == id.dropFirst(3) }
    }

    private func stash(_ id: String?) -> StashEntry? {
        guard let id, id.hasPrefix("stash:") else { return nil }
        return repo.stashes.first { $0.sha == id.dropFirst(6) }
    }

    private func select(_ id: String?) {
        repo.sidebarSelection = id
        if let ref = ref(id) { repo.reveal(ref) }
        if let tag = tag(id) { repo.reveal(tag) }
        if let stash = stash(id) {
            if repo.includeStashHistory, repo.commitPositions[stash.sha] != nil {
                repo.revealCommit(stash.sha)
            } else {
                repo.section = .stash(stash.sha)
            }
        }
    }
}

/// Fork 的分支右键菜单（本地分支、当前分支、远程分支）。
struct BranchMenu: View {
    @ObservedObject var repo: RepositoryModel
    let ref: BranchRef

    var body: some View {
        let busy = repo.isBusy
        let current = repo.headBranch
        let canIntegrate = current != nil && !ref.isHead && !busy && !repo.isMerging
        if ref.isRemote {
            Button("Checkout…") { Task { await repo.checkout(ref) } }.disabled(busy)
            if let current {
                Button("Pull into '\(current)'…") { repo.sheet = .pullFrom(ref) }.disabled(busy || repo.isMerging)
            }
        } else if !ref.isHead {
            Button("Checkout…") { Task { await repo.checkout(ref) } }.disabled(busy || repo.worktree(checkingOut: ref.name) != nil)
            Button("Checkout as Worktree…") { repo.sheet = .newWorktree(ref) }
                .disabled(busy || !repo.hasHEAD || repo.worktree(checkingOut: ref.name) != nil)
            Divider()
        }
        if !ref.isRemote {
            if let upstream = repo.upstreamRemote(of: ref) {
                Button("Fast-Forward to '\(upstream.name)'") { Task { await repo.fastForward(ref) } }
                    .disabled(busy || ref.behind == 0 || ref.ahead > 0)
                if ref.isHead {
                    Button("Pull '\(upstream.name)'") { Task { await repo.pull(remote: nil, branch: nil, rebase: false) } }
                        .disabled(busy || repo.isMerging)
                }
            }
            Button("Push to '\(pushRemote)'…") { repo.sheet = ref.isHead ? .push : .pushBranch(ref) }
                .disabled(busy || repo.remotes.isEmpty)
        }
        Divider()
        Button("Merge into '\(current ?? "HEAD")'…") { repo.sheet = .merge(repo.target(ref)) }.disabled(!canIntegrate)
        Button("Rebase on '\(ref.name)'…") { repo.sheet = .rebase(repo.target(ref)) }.disabled(!canIntegrate)
        Button("Interactively Rebase on '\(ref.name)'…") { repo.sheet = .interactiveRebase(repo.target(ref)) }
            .disabled(!canIntegrate)
        Divider()
        Button("New Branch…") { repo.sheet = .newBranch(repo.target(ref)) }.disabled(busy)
        Button("New Tag…") { repo.sheet = .newTag(repo.target(ref)) }.disabled(busy)
        Divider()
        if ref.isRemote {
            Button("Delete '\(ref.name)'…") { Task { await repo.deleteRemoteBranch(ref) } }
            .disabled(busy)
        } else {
            Menu("Tracking") {
                Button("Remove tracking reference") { Task { await repo.setUpstream(ref, to: nil) } }
                    .disabled(ref.upstream == nil)
                Divider()
                ForEach(repo.remoteBranches) { remote in
                    Toggle(remote.name, isOn: Binding(get: { ref.upstream == remote.name && !ref.upstreamGone },
                                                       set: { _ in Task { await repo.setUpstream(ref, to: remote) } }))
                }
            }
            .disabled(busy)
            Button("Rename…") { repo.sheet = .renameBranch(ref) }.disabled(busy)
            Button("Delete…") { repo.sheet = .deleteBranch(ref) }.disabled(ref.isHead || busy)
        }
        Divider()
        Button("Show Only This Branch’s History") { repo.showHistory(of: ref.fullName, at: ref.sha) }
        ReferenceOptions(repo: repo, ref: ref.fullName)
        Button("Compare Revisions…") { repo.sheet = .compareRevisions(repo.target(ref)) }
        Button("Copy Branch Name") {
            Clipboard.copy(ref.isRemote ? ref.branchName : ref.name)
        }
    }

    private var pushRemote: String {
        repo.upstreamRemote(of: ref)?.remote ?? (repo.remotes.contains("origin") ? "origin" : repo.remotes.first ?? "origin")
    }
}

/// Fork 的标签右键菜单。
struct TagMenu: View {
    @ObservedObject var repo: RepositoryModel
    let tag: TagRef

    var body: some View {
        let busy = repo.isBusy
        let current = repo.headBranch
        let canIntegrate = current != nil && !busy && !repo.isMerging
        Button("Show Tag Details…") { repo.sheet = .tagDetails(tag) }
        Button("Checkout Commit…") { Task { await repo.checkoutDetached(repo.target(tag)) } }.disabled(busy)
        ForEach(repo.remotes, id: \.self) { remote in
            Button("Push to '\(remote)'…") { Task { await repo.pushTag(tag, to: remote) } }.disabled(busy)
        }
        Divider()
        Button("Merge into '\(current ?? "HEAD")'…") { repo.sheet = .merge(repo.target(tag)) }.disabled(!canIntegrate)
        Button("Rebase on '\(tag.name)'…") { repo.sheet = .rebase(repo.target(tag)) }.disabled(!canIntegrate)
        Button("Interactively Rebase on '\(tag.name)'…") { repo.sheet = .interactiveRebase(repo.target(tag)) }.disabled(!canIntegrate)
        Divider()
        Button("New Branch…") { repo.sheet = .newBranch(repo.target(tag)) }.disabled(busy)
        Button("New Tag…") { repo.sheet = .newTag(repo.target(tag)) }.disabled(busy)
        Divider()
        Button("Delete…") { repo.sheet = .deleteTag(tag) }.disabled(busy)
        Divider()
        Button("Show Only This Tag’s History") { repo.showHistory(of: tag.id, at: tag.sha) }
        ReferenceOptions(repo: repo, ref: tag.id)
        Button("Compare Revisions…") { repo.sheet = .compareRevisions(repo.target(tag)) }
        Button("Copy Tag Name") { Clipboard.copy(tag.name) }
    }
}

private struct ReferenceOptions: View {
    @ObservedObject var repo: RepositoryModel
    let ref: String

    var body: some View {
        Button(repo.referencePreferences.pinned.contains(ref) ? "Unpin from Sidebar" : "Pin to Sidebar") { repo.togglePin(ref) }
        Button(repo.referencePreferences.hidden.contains(ref) ? "Show in History" : "Hide from History") {
            repo.toggleHistoryVisibility(ref)
        }
    }
}

private struct TagRow: View {
    let tag: TagRef

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "tag").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 18)
            Text(tag.name).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .frame(height: 16)
        .foregroundStyle(.primary)
        .help(tag.annotated && !tag.subject.isEmpty ? "\(tag.name)\n\(tag.subject)" : tag.name)
    }
}

private struct WorktreeRow: View {
    let worktree: Worktree

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 18)
            Text(worktree.name).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(worktree.isPrunable ? .secondary : .primary)
            Spacer(minLength: 0)
            if worktree.isLocked { Image(systemName: "lock").font(.system(size: 10)).foregroundStyle(.secondary) }
            if worktree.isPrunable {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help("Worktree folder is missing")
            }
        }
        .frame(height: 16)
        .help(worktree.path + (worktree.branch.map { "\n" + $0 } ?? "\ndetached HEAD"))
    }
}

private struct StashRow: View {
    let stash: StashEntry

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "archivebox").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 18)
            Text(stash.title).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .frame(height: 16)
        .foregroundStyle(.primary)
        .help(stash.ref + "  " + stash.message)
    }
}

private struct BranchNodeView: View {
    let node: BranchNode
    @ObservedObject var repo: RepositoryModel
    @ObservedObject var sidebar: ChangeSignal

    var body: some View {
        if let children = node.children {
            DisclosureGroup(isExpanded: Binding(
                get: { repo.expandedNodes.contains(node.id) },
                set: { expanded in
                    guard expanded != repo.expandedNodes.contains(node.id) else { return }
                    if expanded { repo.expandedNodes.insert(node.id) } else { repo.expandedNodes.remove(node.id) }
                }
            )) {
                ForEach(children) { BranchNodeView(node: $0, repo: repo, sidebar: sidebar) }
            } label: {
                HStack(spacing: 6) {
                    if node.isRemoteRoot {
                        RemoteGlyph(size: 13).frame(width: 18)
                    } else {
                        Image(systemName: "folder").font(.system(size: 12)).frame(width: 18)
                    }
                    Text(node.name).lineLimit(1)
                }
                .foregroundStyle(.primary)
                .contextMenu {
                    // Fork 的远程右键菜单。
                    if node.isRemoteRoot {
                        Button("Fetch \(node.name)…") { Task { await repo.fetch(remote: node.name) } }.disabled(repo.isBusy)
                        Divider()
                        Button("Edit \(node.name)…") { repo.sheet = .remote(node.name) }.disabled(repo.isBusy)
                        Button("Delete \(node.name)…") { Task { await repo.deleteRemote(node.name) } }.disabled(repo.isBusy)
                        Divider()
                        Button("Add New Remote…") { repo.sheet = .remote(nil) }
                    }
                }
            }
        } else if let ref = node.ref {
            BranchRow(ref: ref, title: node.name, repo: repo).tag(ref.fullName)
        }
    }
}

private struct BranchRow: View {
    let ref: BranchRef
    let title: String
    @ObservedObject var repo: RepositoryModel
    @State private var hovering = false

    var body: some View {
        let filtered = repo.isFiltered(ref)
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Group {
                    if ref.isHead {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                    } else {
                        BranchGlyph(size: 13)
                    }
                }
                .foregroundStyle(ref.isHead ? Color.primary : Color.secondary)
                .frame(width: 18)
                Text(title)
                    .fontWeight(ref.isHead ? .bold : .regular)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if ref.ahead > 0 { Text("\(ref.ahead)↑") }
                if ref.behind > 0 { Text("\(ref.behind)↓") }
                if ref.upstreamGone { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help("Upstream branch is gone") }
            }
            .contentShape(Rectangle())
            .overlay {
                RowClickTarget(reference: ref.fullName) { count in
                    if count == 2 {
                        Task { await repo.checkout(ref, openExistingWorktree: true) }
                    } else if count == 1 {
                        repo.sidebarSelection = ref.fullName
                        repo.reveal(ref)
                    }
                }
                .accessibilityHidden(true)
            }
            // 与 Fork 一致：ahead/behind 保留，悬停时在其后出现过滤按钮；已过滤时一直显示蓝色漏斗。
            if hovering || filtered {
                Button { repo.toggleFilter(ref) } label: {
                    FunnelShape()
                        .stroke(filtered ? Color.accentColor : Color.primary,
                                style: StrokeStyle(lineWidth: 1.1, lineJoin: .round))
                        .frame(width: 8, height: 9)
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(filtered ? "Remove from filter" : "Filter commits by this branch")
            }
        }
        // 固定内容高度：悬停出现漏斗时行高不变，避免列表抖动。
        .frame(height: 16)
        .font(.system(size: 13))
        // 显式用主色：侧边栏列表在窗口非活跃时会把可选行灰显，Fork 不会。
        .foregroundStyle(.primary)
        .help(ref.name)
        .onHover { hovering = $0 }
    }
}

/// 直接接收列表行上的单击和双击：List 的 primaryAction 使用当前选区，双击应交给指针下的那一行；
/// 再次点击已选中的行，List 也不会通知选区变化。右键和 Control-单击仍交给列表。
struct RowClickTarget: NSViewRepresentable {
    let reference: String
    let click: (Int) -> Void

    final class Target: NSView {
        var click: ((Int) -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) {
                super.mouseDown(with: event)
            } else {
                // 点击后列表获得焦点，可以接着用方向键和回车。
                var ancestor = superview
                while let view = ancestor, !(view is NSTableView) { ancestor = view.superview }
                if let ancestor { window?.makeFirstResponder(ancestor) }
                click?(event.clickCount)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            if let event = NSApp.currentEvent,
               event.type == .rightMouseDown || event.type == .rightMouseUp || event.modifierFlags.contains(.control) { return nil }
            return super.hitTest(point)
        }
    }

    func makeNSView(context: Context) -> Target {
        let view = Target()
        updateTarget(view)
        return view
    }

    func updateNSView(_ view: Target, context: Context) { updateTarget(view) }

    private func updateTarget(_ view: Target) {
        view.identifier = NSUserInterfaceItemIdentifier(reference)
        view.click = click
    }
}

/// Fork 风格的漏斗图标。
struct FunnelShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width, h = rect.height
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + w, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.62, y: rect.minY + h * 0.5))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.62, y: rect.minY + h * 0.88))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.38, y: rect.minY + h))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.38, y: rect.minY + h * 0.5))
        path.closeSubpath()
        return path
    }
}


struct StashMenu: View {
    @ObservedObject var repo: RepositoryModel
    let stash: StashEntry

    var body: some View {
        Button("Inspect Changes") { repo.section = .stash(stash.sha) }
        Button("Apply '\(stash.title)'…") { repo.sheet = .applyStash(stash) }.disabled(repo.isBusy)
        Button("Rename '\(stash.title)'…") { repo.sheet = .renameStash(stash) }.disabled(repo.isBusy)
        Button("Delete '\(stash.title)'…") { Task { await repo.deleteStash(stash) } }.disabled(repo.isBusy)
        Divider()
        Button("Copy Stash Message") { Clipboard.copy(stash.title) }
        Button("Copy Stash Name") { Clipboard.copy(stash.ref) }
        Button("Copy Stash SHA") { Clipboard.copy(stash.sha) }
    }
}
