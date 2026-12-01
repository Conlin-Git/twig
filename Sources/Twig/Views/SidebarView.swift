import SwiftUI
import TwigCore

struct SidebarContainer: View {
    @ObservedObject var workspace: WorkspaceModel
    var onOpen: (String) -> Void = { _ in }

    var body: some View {
        if let repo = workspace.selected {
            SidebarView(repo: repo).id(repo.id)
        } else {
            RepositoryManagerSidebar(onOpen: onOpen)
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
            Divider()
            Button("Remove from List") { Recents.remove(path); paths = Recents.paths }
        }
    }
}

/// Fork 风格侧边栏：仓库名、Local Changes / All Commits、过滤框、Branches / Remotes 树。
struct SidebarView: View {
    @ObservedObject var repo: RepositoryModel
    @State private var branchesExpanded = true
    @State private var remotesExpanded = true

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
                    Button("Copy Path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(repo.directory.path, forType: .string)
                    }
                    Divider()
                    Button("Refresh") { Task { await repo.refresh() } }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.horizontal, 14)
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
            .padding(.horizontal, 8)

            Divider().padding(.top, 10)

            // Fork 的过滤框：高 20pt、12pt 字体、细边框。
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                TextField("Filter", text: $repo.branchFilter)
                    .textFieldStyle(.plain)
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

            refList
        }
    }

    /// 与 Fork 一致：选中项是灰色圆角底，文字不反白。
    private func navigationRow<Icon: View>(_ title: String, section: RepositoryModel.Section,
                                           @ViewBuilder icon: () -> Icon) -> some View {
        let selected = repo.section == section
        return Button {
            repo.section = section
        } label: {
            HStack(spacing: 8) {
                icon().font(.system(size: 13)).frame(width: 18)
                Text(title)
                Spacer()
            }
            .font(.system(size: 13))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 5).fill(selected ? Color.primary.opacity(0.12) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var refList: some View {
        let filter = repo.branchFilter.trimmingCharacters(in: .whitespaces)
        return List(selection: Binding(get: { repo.sidebarSelection }, set: select)) {
            // 与 Fork 一致：分组标题是加粗的普通行，展开箭头在左侧。
            if filter.isEmpty {
                DisclosureGroup(isExpanded: $branchesExpanded) {
                    ForEach(BranchTree.local(repo.branches)) { BranchNodeView(node: $0, repo: repo) }
                } label: { groupTitle("Branches") }
                DisclosureGroup(isExpanded: $remotesExpanded) {
                    ForEach(BranchTree.remotes(repo.branches, remotes: repo.remotes)) { BranchNodeView(node: $0, repo: repo) }
                } label: { groupTitle("Remotes") }
            } else {
                let matches = repo.branches.filter { $0.name.localizedCaseInsensitiveContains(filter) }
                DisclosureGroup(isExpanded: $branchesExpanded) {
                    ForEach(matches.filter { !$0.isRemote }) { BranchRow(ref: $0, title: $0.name, repo: repo).tag($0.fullName) }
                } label: { groupTitle("Branches") }
                DisclosureGroup(isExpanded: $remotesExpanded) {
                    ForEach(matches.filter(\.isRemote)) { BranchRow(ref: $0, title: $0.name, repo: repo).tag($0.fullName) }
                } label: { groupTitle("Remotes") }
            }
        }
        .listStyle(.sidebar)
        .environment(\.sidebarRowSize, .small)
        .font(.system(size: 13))
        .contextMenu(forSelectionType: String.self) { ids in
            if let ref = ref(ids.first) {
                Button(ref.isRemote ? "Checkout \(ref.name)…" : "Checkout \(ref.name)") { Task { await repo.checkout(ref) } }
                    .disabled(ref.isHead || repo.isBusy)
                if ref.isHead {
                    Divider()
                    Button("Push…") { repo.sheet = .push }
                    Button("Pull…") { repo.sheet = .pull }
                } else if let current = repo.headBranch {
                    Divider()
                    // 与 Fork 一致：把这个分支合并进当前分支。
                    Button("Merge into '\(current)'…") { repo.sheet = .merge(ref) }
                        .disabled(repo.isBusy || repo.isMerging)
                }
                Divider()
                Button("Copy Branch Name") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ref.isRemote ? ref.branchName : ref.name, forType: .string)
                }
            }
        } primaryAction: { ids in
            if let ref = ref(ids.first) { Task { await repo.checkout(ref) } }
        }
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 13, weight: .bold)).foregroundStyle(.primary)
    }

    private func ref(_ id: String?) -> BranchRef? {
        guard let id else { return nil }
        return repo.branches.first { $0.fullName == id }
    }

    private func select(_ id: String?) {
        repo.sidebarSelection = id
        if let ref = ref(id) { repo.reveal(ref) }
    }
}

private struct BranchNodeView: View {
    let node: BranchNode
    @ObservedObject var repo: RepositoryModel

    var body: some View {
        if let children = node.children {
            DisclosureGroup(isExpanded: Binding(
                get: { repo.expandedNodes.contains(node.id) },
                set: { expanded in
                    if expanded { repo.expandedNodes.insert(node.id) } else { repo.expandedNodes.remove(node.id) }
                }
            )) {
                ForEach(children) { BranchNodeView(node: $0, repo: repo) }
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
