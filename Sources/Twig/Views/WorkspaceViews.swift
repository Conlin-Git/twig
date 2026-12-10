import SwiftUI
import TwigCore

/// 右侧内容区：仓库标签栏 + 当前仓库内容。
struct WorkspaceContentView: View {
    @ObservedObject var workspace: WorkspaceModel
    let onAddRepository: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if !workspace.repositories.isEmpty {
                TabBarView(workspace: workspace, onAdd: onAddRepository)
                Divider()
            }
            if let repo = workspace.selected {
                RepositoryContentView(repo: repo).id(repo.id)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    TwigLogo(size: 54)
                    Text("Repository Manager").font(.title2.weight(.semibold))
                    Button(action: onAddRepository) {
                        Label("Open Local Repository…", systemImage: "folder")
                    }
                    .buttonStyle(.borderedProminent)
                    HStack(spacing: 10) {
                        Button("New Repository…") { AppDelegate.shared.createRepository(nil) }
                        Button("Clone Repository…") { AppDelegate.shared.cloneRepository(nil) }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.canvas)
                .tabDropTarget(workspace, shape: Rectangle())
            }
        }
        .background(Palette.chrome)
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
            case .changes: ChangesView(repo: repo, selection: repo.changeSelectionSignal)
            case .commits: CommitsView(repo: repo)
            case .stash(let sha): StashContentsView(repo: repo, sha: sha).id(sha)
            }
        }
        .sheet(item: $repo.sheet) { sheet in
            switch sheet {
            case .push: PushSheet(repo: repo)
            case .repositoryTool(let tool): RepositoryToolsView(repo: repo, tool: tool)
            case .tagDetails(let tag): TagDetailsView(tag: tag, directory: repo.directory)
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
            case .editCommit(let base, let sha, let action):
                InteractiveRebaseSheet(repo: repo, base: base, preset: (sha, action))
            case .reset(let commit): ResetSheet(repo: repo, commit: commit)
            case .cherryPick(let commit): CherryPickSheet(repo: repo, commit: commit, revert: false)
            case .revert(let commit): CherryPickSheet(repo: repo, commit: commit, revert: true)
            case .compare(let commit): CompareSheet(repo: repo, commit: commit)
            case .compareRevisions(let target): RevisionComparisonSheet(repo: repo, target: target)
            case .reflog: ReflogSheet(repo: repo)
            case .fileHistory(let path, let revision, let blame):
                FileHistorySheet(repo: repo, path: path, revision: revision, blame: blame)
            case .renameBranch(let ref): RenameBranchSheet(repo: repo, ref: ref)
            case .deleteBranch(let ref): DeleteBranchSheet(repo: repo, ref: ref)
            case .deleteTag(let tag): DeleteTagSheet(repo: repo, tag: tag)
            case .saveStash(let files): SaveStashSheet(repo: repo, files: files)
            case .saveSnapshot: SaveStashSheet(repo: repo, files: [], snapshot: true)
            case .leanSettings: LeanSettingsSheet(repo: repo)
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
        // Fork（macOS 原生窗口标签）：标签高 24、等分宽度、间隔 1，选中的是带细边框的胶囊，未选中的没有底色；
        // 标签可横向滚动；右侧加号始终保留自己的空间。
        HStack(spacing: 5) {
            GeometryReader { geometry in
                let count = CGFloat(max(workspace.repositories.count, 1))
                let equalWidth = max(0, (geometry.size.width - (count - 1) * Self.spacing) / count)
                ScrollViewReader { reader in
                    ScrollView(.horizontal) {
                        HStack(spacing: Self.spacing) {
                            ForEach(workspace.repositories) { repo in
                                RepositoryTab(repo: repo, selected: repo.id == workspace.selectedID,
                                              minWidth: equalWidth,
                                              onSelect: { workspace.select(repo.id) },
                                              onClose: { close(repo.id) },
                                              onCloseOthers: { workspace.closeOthers(repo.id) })
                                    .id(repo.id)
                            }
                        }
                        .frame(minWidth: geometry.size.width, alignment: .leading)
                        .background(WheelHorizontalScroll())
                    }
                    .scrollIndicators(.never)
                    .clipped()
                    .onChange(of: workspace.selectedID, initial: true) { _, id in
                        if let id { reader.scrollTo(id) }
                    }
                }
            }
            .frame(height: Self.tabHeight)
            Button(action: onAdd) {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .regular))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.05)))
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .layoutPriority(1)
            .accessibilityLabel("Open repository in a new tab")
            .help("Open repository in a new tab (⌘T)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .tabDropTarget(workspace, shape: Rectangle())
    }

    static let tabHeight: CGFloat = 24
    private static let spacing: CGFloat = 1

    private func close(_ id: UUID) {
        workspace.close(id)
        if workspace.repositories.isEmpty { NSApp.keyWindow?.performClose(nil) }
    }
}

/// 标签栏溢出时不显示滚动条，鼠标滚轮的纵向滚动转为横向滚动。
private struct WheelHorizontalScroll: NSViewRepresentable {
    final class Marker: NSView {
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return self.scrollHorizontally(event) ? nil : event
            }
        }

        private func scrollHorizontally(_ event: NSEvent) -> Bool {
            guard event.window === window, let scroll = enclosingScrollView,
                  abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
                  scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) else { return false }
            let clip = scroll.contentView
            let maxX = clip.documentRect.width - clip.bounds.width
            guard maxX > 0 else { return false }
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 16
            var origin = clip.bounds.origin
            origin.x = min(max(origin.x - delta, 0), maxX)
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
            return true
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {}
}

private struct RepositoryTab: View {
    @ObservedObject var repo: RepositoryModel
    let selected: Bool
    let minWidth: CGFloat
    let onSelect: () -> Void
    let onClose: () -> Void
    let onCloseOthers: () -> Void
    @Environment(\.controlActiveState) private var activeState
    @State private var hovering = false

    private var selectedBackground: Color { activeState == .inactive ? Palette.selection : Palette.activeTab }
    private var background: Color {
        if selected { return selectedBackground }
        return hovering ? Color.primary.opacity(0.05) : .clear
    }

    var body: some View {
        Text(repo.info.tabTitle)
            .font(.system(size: 12, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? .primary : .secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 26)
            .frame(minWidth: minWidth)
            .frame(height: TabBarView.tabHeight)
            .overlay {
                // Fork：关闭按钮距左缘 4 点（18 点见方），本地修改圆点中心距右缘 10 点。
                HStack(spacing: 0) {
                    if hovering {
                        Button(action: onClose) {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Close Tab")
                    }
                    Spacer()
                    if repo.isBusy {
                        ProgressView().controlSize(.mini).padding(.trailing, 2)
                    } else if repo.status.changedPathCount > 0 {
                        Circle().fill(Color.primary.opacity(0.75)).frame(width: 9, height: 9)
                            .padding(.trailing, 1.5).help("Has local changes")
                    }
                }
                .padding(.horizontal, 4)
            }
            .background(Capsule().fill(background))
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
                // 拖动活动框可以将仓库标签移到其他窗口。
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 4).fill(Palette.repositoryCard))
        .tabDropTarget(workspace, shape: RoundedRectangle(cornerRadius: 4))
    }
}

private struct ActivityContent: View {
    @ObservedObject var repo: RepositoryModel
    @State private var showingActivity = false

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
                    .truncationMode(.tail)
                    .offset(y: -3)
                HStack(spacing: 4) {
                    Button {
                        if let window = NSApp.currentEvent?.window ?? NSApp.keyWindow {
                            CheckoutBranchPanel.show(for: repo, in: window)
                        }
                    } label: {
                        HStack(spacing: 3) {
                            BranchGlyph(size: 11, lineWidth: 1)
                            Text(branchTitle).lineLimit(1).truncationMode(.tail)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 7, weight: .semibold))
                                .padding(.leading, 6)
                                .fixedSize()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Checkout Branch")
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomLeading) {
            Button { showingActivity.toggle() } label: {
                Canvas { context, size in
                    for row in 0..<4 {
                        let rect = CGRect(x: 0, y: CGFloat(row) * 2, width: row == 3 ? 6 : size.width, height: 1)
                        context.fill(Path(rect), with: .foreground)
                    }
                }
                    .frame(width: 10, height: 7)
                    .foregroundStyle(.primary.opacity(0.83))
                    .frame(width: 23, height: 21)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Activity Manager")
            .accessibilityLabel("Activity Manager")
        }
        .popover(isPresented: $showingActivity, arrowEdge: .bottom) {
            let screen = NSApp.keyWindow?.screen?.visibleFrame.size ?? CGSize(width: 1024, height: 768)
            RepositoryActivityView(repo: repo, availableSize: CGSize(width: screen.width - 48, height: screen.height - 110))
        }
    }

    private var branchTitle: String {
        if let branch = repo.headBranch { return branch }
        if let sha = repo.headSHA { return "Detached HEAD at " + sha.prefix(7) }
        return "No commits yet"
    }
}
