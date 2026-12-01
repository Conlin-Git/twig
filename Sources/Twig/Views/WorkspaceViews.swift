import SwiftUI
import TwigCore

/// 右侧内容区：仓库标签栏 + 当前仓库内容。
struct WorkspaceContentView: View {
    @ObservedObject var workspace: WorkspaceModel
    let onAddRepository: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            TabBarView(workspace: workspace, onAdd: onAddRepository)
            Divider()
            if let repo = workspace.selected {
                RepositoryContentView(repo: repo).id(repo.id)
            } else {
                Text("No repository").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

struct RepositoryContentView: View {
    @ObservedObject var repo: RepositoryModel

    var body: some View {
        Group {
            switch repo.section {
            case .changes: ChangesView(repo: repo)
            case .commits: CommitsView(repo: repo)
            }
        }
        .sheet(item: $repo.sheet) { sheet in
            switch sheet {
            case .push: PushSheet(repo: repo)
            case .pull: PullSheet(repo: repo)
            case .checkoutRemote(let ref): CheckoutRemoteSheet(repo: repo, ref: ref)
            }
        }
        .sheet(item: $repo.failure) { failure in
            ErrorSheet(failure: failure)
        }
    }
}

struct TabBarView: View {
    @ObservedObject var workspace: WorkspaceModel
    let onAdd: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(workspace.repositories) { repo in
                    RepositoryTab(repo: repo, selected: repo.id == workspace.selectedID,
                                  closable: true,
                                  onSelect: { workspace.select(repo.id) },
                                  onClose: { close(repo.id) },
                                  onCloseOthers: { workspace.closeOthers(repo.id) })
                }
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.05)))
            Button(action: onAdd) {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.primary.opacity(0.07)))
            }
            .buttonStyle(.plain)
            .help("Open repository in a new tab (⌘T)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func close(_ id: UUID) {
        workspace.close(id)
        if workspace.repositories.isEmpty { NSApp.keyWindow?.performClose(nil) }
    }
}

private struct RepositoryTab: View {
    @ObservedObject var repo: RepositoryModel
    let selected: Bool
    let closable: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    let onCloseOthers: () -> Void
    @State private var hovering = false

    var body: some View {
        ZStack {
            Text(repo.info.title)
                .font(.system(size: 12, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 26)
            HStack {
                if hovering && closable {
                    Button(action: onClose) {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(Color.primary.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                    .help("Close Tab")
                }
                Spacer()
                if repo.isBusy {
                    ProgressView().controlSize(.mini)
                } else if repo.status.changedPathCount > 0 {
                    Circle().fill(Color.secondary).frame(width: 7, height: 7).help("Has local changes")
                }
            }
            .padding(.horizontal, 7)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color(nsColor: .controlBackgroundColor) : Color.clear)
            .shadow(color: .black.opacity(selected ? 0.2 : 0), radius: 1, y: 0.5))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        .help(repo.directory.path)
        .contextMenu {
            Button("Close Tab", action: onClose)
            Button("Close Other Tabs", action: onCloseOthers)
            Divider()
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([repo.directory]) }
        }
    }
}

/// 工具栏中间的活动区：仓库标题 + 当前分支（下拉可切换分支），执行操作时显示进度。
struct ActivityView: View {
    @ObservedObject var workspace: WorkspaceModel

    var body: some View {
        Group {
            if let repo = workspace.selected {
                ActivityContent(repo: repo).id(repo.id)
            } else {
                Text("Twig").foregroundStyle(.secondary)
            }
        }
        .frame(width: 440, height: 44)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        // 图标+文字模式下工具栏为标签预留了底部空间，自定义视图被放在上方；
        // 把活动框下移到整条工具栏的垂直中间（与 Fork 一致）。
        .offset(y: 9)
    }
}

private struct ActivityContent: View {
    @ObservedObject var repo: RepositoryModel

    var body: some View {
        VStack(spacing: 1) {
            if let activity = repo.activity {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(activity).font(.system(size: 13, weight: .medium))
                }
            } else {
                Text(repo.info.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Menu {
                    ForEach(repo.localBranches) { ref in
                        Button {
                            Task { await repo.checkout(ref) }
                        } label: {
                            if ref.isHead { Label(ref.name, systemImage: "checkmark") } else { Text(ref.name) }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch")
                        Text(branchTitle).lineLimit(1).truncationMode(.middle)
                        if let ref = repo.currentBranch {
                            if ref.ahead > 0 { Text("\(ref.ahead)↑") }
                            if ref.behind > 0 { Text("\(ref.behind)↓") }
                        }
                    }
                    .font(.system(size: 11))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .foregroundStyle(.secondary)
                .help("Switch branch")
            }
        }
        .padding(.horizontal, 10)
    }

    private var branchTitle: String {
        if let branch = repo.headBranch { return branch }
        if let sha = repo.headSHA { return "Detached HEAD at " + sha.prefix(7) }
        return "No commits yet"
    }
}
