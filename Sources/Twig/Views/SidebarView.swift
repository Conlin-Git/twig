import SwiftUI
import TwigCore

struct SidebarContainer: View {
    @ObservedObject var workspace: WorkspaceModel

    var body: some View {
        if let repo = workspace.selected {
            SidebarView(repo: repo).id(repo.id)
        } else {
            Color.clear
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
                    .font(.system(size: 14, weight: .semibold))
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

            VStack(spacing: 2) {
                navigationRow("Local Changes" + (repo.status.changedPathCount > 0 ? " (\(repo.status.changedPathCount))" : ""),
                              icon: "doc.badge.plus", section: .changes)
                navigationRow("All Commits", icon: "list.bullet.rectangle", section: .commits)
            }
            .padding(.horizontal, 8)

            Divider().padding(.top, 10)

            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filter", text: $repo.branchFilter)
                    .textFieldStyle(.plain)
                if !repo.branchFilter.isEmpty {
                    Button { repo.branchFilter = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            refList
        }
    }

    private func navigationRow(_ title: String, icon: String, section: RepositoryModel.Section) -> some View {
        let selected = repo.section == section
        return Button {
            repo.section = section
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 18)
                Text(title)
                Spacer()
            }
            .font(.system(size: 13))
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var refList: some View {
        let filter = repo.branchFilter.trimmingCharacters(in: .whitespaces)
        return List(selection: Binding(get: { repo.sidebarSelection }, set: select)) {
            if filter.isEmpty {
                Section(isExpanded: $branchesExpanded) {
                    ForEach(BranchTree.local(repo.branches)) { BranchNodeView(node: $0, repo: repo) }
                } header: { Text("Branches") }
                Section(isExpanded: $remotesExpanded) {
                    ForEach(BranchTree.remotes(repo.branches, remotes: repo.remotes)) { BranchNodeView(node: $0, repo: repo) }
                } header: { Text("Remotes") }
            } else {
                let matches = repo.branches.filter { $0.name.localizedCaseInsensitiveContains(filter) }
                Section("Branches") {
                    ForEach(matches.filter { !$0.isRemote }) { BranchRow(ref: $0, title: $0.name).tag($0.fullName) }
                }
                Section("Remotes") {
                    ForEach(matches.filter(\.isRemote)) { BranchRow(ref: $0, title: $0.name).tag($0.fullName) }
                }
            }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: String.self) { ids in
            if let ref = ref(ids.first) {
                Button(ref.isRemote ? "Checkout \(ref.name)…" : "Checkout \(ref.name)") { Task { await repo.checkout(ref) } }
                    .disabled(ref.isHead || repo.isBusy)
                if ref.isHead {
                    Divider()
                    Button("Push…") { repo.sheet = .push }
                    Button("Pull…") { repo.sheet = .pull }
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
                Label(node.name, systemImage: node.isRemoteRoot ? "cloud" : "folder")
                    .lineLimit(1)
            }
        } else if let ref = node.ref {
            BranchRow(ref: ref, title: node.name).tag(ref.fullName)
        }
    }
}

private struct BranchRow: View {
    let ref: BranchRef
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: ref.isHead ? "checkmark" : "arrow.triangle.branch")
                .font(.system(size: 11, weight: ref.isHead ? .bold : .regular))
                .foregroundStyle(ref.isHead ? Color.primary : Color.secondary)
                .frame(width: 16)
            Text(title)
                .fontWeight(ref.isHead ? .semibold : .regular)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if ref.ahead > 0 { Text("\(ref.ahead)↑").foregroundStyle(.secondary) }
            if ref.behind > 0 { Text("\(ref.behind)↓").foregroundStyle(.secondary) }
            if ref.upstreamGone { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help("Upstream branch is gone") }
        }
        .font(.system(size: 13))
        .help(ref.name)
    }
}
