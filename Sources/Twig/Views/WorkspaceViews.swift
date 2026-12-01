import SwiftUI
import TwigCore

/// 右侧内容区：仓库标签栏 + 当前仓库内容。
struct WorkspaceContentView: View {
    @ObservedObject var workspace: WorkspaceModel
    let onAddRepository: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // 与 Fork 一致：窗口里只有一个仓库时不显示标签栏。
            if workspace.repositories.count > 1 {
                TabBarView(workspace: workspace, onAdd: onAddRepository)
                Divider()
            }
            if let repo = workspace.selected {
                RepositoryContentView(repo: repo).id(repo.id)
            } else {
                // Fork 的空状态：一个 “Repository Manager” 标签 + 居中的灰色标志。
                HStack(spacing: 6) {
                    Text("Repository Manager")
                        .font(.system(size: 12))
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(Capsule().fill(Color.primary.opacity(0.13)))
                        .overlay(Capsule().stroke(Color.primary.opacity(0.18), lineWidth: 1))
                    Button(action: onAddRepository) {
                        Image(systemName: "plus")
                            .font(.system(size: 13))
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(Color.primary.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .help("Open repository (⌘O)")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .tabDropTarget(workspace, shape: Rectangle())
                Divider()
                TwigLogo(size: 112)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
            }
        }
    }
}

struct RepositoryContentView: View {
    @ObservedObject var repo: RepositoryModel

    var body: some View {
        VStack(spacing: 0) {
            if repo.isMerging {
                MergeBanner(repo: repo)
                Divider()
            }
            switch repo.section {
            case .changes: ChangesView(repo: repo)
            case .commits: CommitsView(repo: repo)
            }
        }
        .sheet(item: $repo.sheet) { sheet in
            switch sheet {
            case .push: PushSheet(repo: repo)
            case .pull: PullSheet(repo: repo)
            case .fetch: FetchSheet(repo: repo)
            case .pushBranch(let ref): PushSheet(repo: repo, initialBranch: ref.name)
            case .pullFrom(let ref): PullSheet(repo: repo, preset: ref)
            case .checkoutRemote(let ref): CheckoutRemoteSheet(repo: repo, ref: ref)
            case .merge(let ref): MergeSheet(repo: repo, ref: ref)
            case .mergeTool(let file): MergeToolSheet(repo: repo, file: file)
            case .newBranch(let target): NewBranchSheet(repo: repo, target: target)
            case .newTag(let target): NewTagSheet(repo: repo, target: target)
            case .rebase(let target): RebaseSheet(repo: repo, target: target)
            case .interactiveRebase(let target): InteractiveRebaseSheet(repo: repo, base: target)
            case .reset(let commit): ResetSheet(repo: repo, commit: commit)
            case .cherryPick(let commit): CherryPickSheet(repo: repo, commit: commit, revert: false)
            case .revert(let commit): CherryPickSheet(repo: repo, commit: commit, revert: true)
            case .compare(let commit): CompareSheet(repo: repo, commit: commit)
            case .renameBranch(let ref): RenameBranchSheet(repo: repo, ref: ref)
            case .deleteBranch(let ref): DeleteBranchSheet(repo: repo, ref: ref)
            case .deleteTag(let tag): DeleteTagSheet(repo: repo, tag: tag)
            case .saveStash(let files): SaveStashSheet(repo: repo, files: files)
            case .applyStash(let stash): ApplyStashSheet(repo: repo, stash: stash)
            case .renameStash(let stash): RenameStashSheet(repo: repo, stash: stash)
            case .remote(let name): RemoteSheet(repo: repo, original: name)
            case .ignore(let pattern): IgnoreSheet(repo: repo, initial: pattern)
            case .newWorktree(let ref): NewWorktreeSheet(repo: repo, ref: ref)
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
        // Fork 的标签：每个标签是独立的胶囊，选中的更亮并带细边框；右侧是圆形 + 按钮。
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(workspace.repositories) { repo in
                    RepositoryTab(repo: repo, selected: repo.id == workspace.selectedID,
                                  closable: true,
                                  onSelect: { workspace.select(repo.id) },
                                  onClose: { close(repo.id) },
                                  onCloseOthers: { workspace.closeOthers(repo.id) })
                }
            }
            Button(action: onAdd) {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .regular))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help("Open repository in a new tab (⌘T)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .tabDropTarget(workspace, shape: Rectangle())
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
                .font(.system(size: 12))
                .foregroundStyle(selected ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 26)
            HStack {
                if hovering && closable {
                    Button(action: onClose) {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Close Tab")
                }
                Spacer()
                if repo.isBusy {
                    ProgressView().controlSize(.mini)
                } else if repo.status.changedPathCount > 0 {
                    Circle().fill(Color.primary.opacity(0.75)).frame(width: 9, height: 9).help("Has local changes")
                }
            }
            .padding(.horizontal, 8)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 26)
        .background(Capsule().fill(Color.primary.opacity(selected ? 0.13 : 0.05)))
        .overlay(Capsule().stroke(Color.primary.opacity(selected ? 0.18 : 0), lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .tabDraggable(repo)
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
                // 单仓库窗口没有标签栏，拖动活动框即拖动这个仓库标签。
                ActivityContent(repo: repo).id(repo.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .tabDraggable(repo)
            } else {
                VStack(spacing: 1) {
                    Text("Welcome to Twig!").font(.system(size: 13, weight: .bold))
                    Text("Open a repository to start").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 300, height: 40)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
        .tabDropTarget(workspace, shape: RoundedRectangle(cornerRadius: 7))
        // 图标+文字模式下工具栏为标签预留了底部空间，自定义视图被放在上方；
        // 把活动框下移到整条工具栏的垂直中间（与 Fork 一致）。
        .offset(y: 9)
    }
}

private struct ActivityContent: View {
    @ObservedObject var repo: RepositoryModel
    @State private var picking = false

    var body: some View {
        VStack(spacing: 1) {
            if let activity = repo.activity {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(activity).font(.system(size: 13, weight: .medium))
                }
            } else {
                Text(repo.info.title)
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 4) {
                    // 与 Fork 一致：分支名后是下拉箭头，点击弹出可搜索的 Checkout Branch 面板；已过滤时显示蓝色漏斗。
                    Button { picking = true } label: {
                        HStack(spacing: 3) {
                            BranchGlyph(size: 11, lineWidth: 1)
                            Text(branchTitle).lineLimit(1).truncationMode(.tail)
                            if let ref = repo.currentBranch {
                                if ref.ahead > 0 { Text("\(ref.ahead)↑") }
                                if ref.behind > 0 { Text("\(ref.behind)↓") }
                            }
                            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Checkout Branch")
                    .popover(isPresented: $picking, arrowEdge: .bottom) {
                        BranchPicker(repo: repo) { picking = false }
                    }
                    if !repo.filteredRefs.isEmpty {
                        FunnelShape()
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1, lineJoin: .round))
                            .frame(width: 9, height: 10)
                            .help("Commits are filtered")
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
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

/// Fork 的 Checkout Branch 面板：顶部搜索框，下方列出本地和远程分支，回车检出第一个匹配项。
private struct BranchPicker: View {
    @ObservedObject var repo: RepositoryModel
    let dismiss: () -> Void
    @State private var query = ""
    @FocusState private var focused: Bool

    private var matches: [BranchRef] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let all = repo.localBranches + repo.branches.filter(\.isRemote)
        return trimmed.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text("Checkout Branch")
                    .padding(.horizontal, 4)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.15)))
                TextField("", text: $query, prompt: Text("branch to checkout"))
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { if let first = matches.first { checkout(first) } }
            }
            .font(.system(size: 15))
            .padding(10)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text("Branches")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                    ForEach(matches) { ref in
                        BranchPickerRow(ref: ref) { checkout(ref) }
                    }
                }
                .padding(.bottom, 6)
            }
            .frame(maxHeight: 260)
        }
        .frame(width: 400)
        .onAppear { focused = true }
    }

    private func checkout(_ ref: BranchRef) {
        dismiss()
        guard !ref.isHead else { return }
        Task { await repo.checkout(ref) }
    }
}

private struct BranchPickerRow: View {
    let ref: BranchRef
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if ref.isHead {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).frame(width: 14)
                } else {
                    BranchGlyph(size: 12).foregroundStyle(.secondary).frame(width: 14)
                }
                Text(ref.name).lineLimit(1).truncationMode(.middle)
                Spacer()
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(hovering ? Color.accentColor.opacity(0.25) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
