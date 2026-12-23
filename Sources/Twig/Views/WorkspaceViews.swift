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
    /// 正在屏幕上的弹窗。关闭通知可能晚于内容切换到达，据此判断关的是哪一个。
    @State private var shown: String?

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
        .sheet(item: presented) { presented in
            Group {
                switch presented {
                case .sheet(let sheet):
                    content(sheet)
                        .environment(\.repositoryBusy, repo.isBusy)
                        // 弹窗开着时出错，在弹窗里提示。
                        .modifier(FailureAlert(repo: repo))
                case .failure(let failure): ErrorSheet(failure: failure)
                }
            }
            .onAppear { shown = presented.id }
            .id(presented.id)
        }
    }

    private enum Presented: Identifiable {
        case sheet(RepositoryModel.Sheet), failure(RepositoryModel.Failure)
        var id: String {
            switch self {
            case .sheet(let sheet): "sheet:" + sheet.id
            case .failure(let failure): "failure:" + failure.id.uuidString
            }
        }
    }

    private var current: Presented? { repo.sheet.map(Presented.sheet) ?? repo.failure.map(Presented.failure) }

    /// 弹窗和错误提示共用一个入口：两个 .sheet 同时出现时系统会丢掉后一个。弹窗优先，关闭后再显示错误。
    private var presented: Binding<Presented?> {
        Binding {
            current
        } set: { value in
            guard value == nil, shown == nil || shown == current?.id else { return }
            if repo.sheet != nil { repo.sheet = nil } else { repo.failure = nil }
        }
    }

    @ViewBuilder private func content(_ sheet: RepositoryModel.Sheet) -> some View {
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
}

/// 在当前弹窗或独立窗口里直接提示错误。
struct FailureAlert: ViewModifier {
    @ObservedObject var repo: RepositoryModel

    func body(content: Content) -> some View {
        content.alert(repo.failure?.title ?? "", isPresented: Binding(get: { repo.failure != nil && (repo.sheet != nil || repo.isStandalone) },
                                                                      set: { if !$0 { repo.failure = nil } }), presenting: repo.failure) { failure in
            Button("OK", role: .cancel) {}
            Button("Copy") { Clipboard.copy(failure.message) }
        } message: { failure in
            Text(failure.message)
        }
    }
}

extension EnvironmentValues {
    /// 仓库正在执行操作，弹窗此时提交会丢掉输入。
    @Entry var repositoryBusy = false
}

struct TabBarView: View {
    @ObservedObject var workspace: WorkspaceModel
    let onAdd: () -> Void
    @State private var tabsOverflow = false
    @State private var frames = TabFrames()

    var body: some View {
        HStack(spacing: 5) {
            GeometryReader { geometry in
                let count = CGFloat(max(workspace.repositories.count, 1))
                let equalWidth = max(0, (geometry.size.width - (count - 1) * Self.spacing) / count)
                ScrollViewReader { reader in
                    HorizontalOverflowScrollView(.horizontal) {
                        HStack(spacing: Self.spacing) {
                            ForEach(workspace.repositories) { repo in
                                RepositoryTab(repo: repo, workspace: workspace, selected: repo.id == workspace.selectedID,
                                              isOnly: workspace.repositories.count == 1, isLast: repo.id == workspace.repositories.last?.id,
                                              minWidth: equalWidth)
                                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: {
                                        frames.values[repo.id] = $0
                                    }
                                    .onDisappear { frames.values[repo.id] = nil }
                                    .id(repo.id)
                            }
                        }
                        .frame(minWidth: geometry.size.width, alignment: .leading)
                        .background(WheelHorizontalScroll())
                        .onGeometryChange(for: Bool.self) { content in
                            content.size.width - geometry.size.width >= 1
                        } action: { tabsOverflow = $0 }
                        .padding(.bottom, tabsOverflow ? Self.scrollbarHeight : 0)
                    }
                    .clipped()
                    .onChange(of: workspace.selectedID, initial: true) { _, id in
                        if let id { reader.scrollTo(id) }
                    }
                }
            }
            .frame(height: Self.tabHeight + (tabsOverflow ? Self.scrollbarHeight : 0))
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
            HStack(spacing: 5) {
                if let repo = workspace.selected {
                    HistoryOptionsMenu(repo: repo)
                }
                Button(action: onAdd) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .regular))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.primary.opacity(0.05)))
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open repository in a new tab")
                .help("Open repository in a new tab (⌘T)")
            }
            .fixedSize()
            .layoutPriority(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .coordinateSpace(.named(Self.space))
        .tabDropTarget(workspace, shape: Rectangle(), frames: frames)
    }

    private static let space = "TabBar"
    static let tabHeight: CGFloat = 24
    private static let scrollbarHeight = NSScroller.scrollerWidth(for: .mini, scrollerStyle: .legacy)
    private static let spacing: CGFloat = 1
}

/// 标签栏溢出时也支持用普通鼠标的纵向滚轮浏览。
private struct WheelHorizontalScroll: NSViewRepresentable {
    final class Marker: NSView {
        private var monitor: Any?

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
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
    static func dismantleNSView(_ view: Marker, coordinator: ()) { view.stop() }
}

/// 鼠标中键关闭标签。只在中键事件时参与命中，不影响单击、拖动、右键和悬停。
struct MiddleClickTarget: NSViewRepresentable {
    let action: () -> Void

    final class Target: NSView {
        var action: (() -> Void)?
        private var pressed = false

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let type = NSApp.currentEvent?.type, [.otherMouseDown, .otherMouseUp, .otherMouseDragged].contains(type) else { return nil }
            return super.hitTest(point)
        }

        override func otherMouseDown(with event: NSEvent) { pressed = event.buttonNumber == 2 }
        override func otherMouseUp(with event: NSEvent) {
            defer { pressed = false }
            if pressed, event.buttonNumber == 2, bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
        }
    }

    func makeNSView(context: Context) -> Target {
        let view = Target()
        view.action = action
        return view
    }
    func updateNSView(_ view: Target, context: Context) { view.action = action }
}

private struct RepositoryTab: View {
    @ObservedObject var repo: RepositoryModel
    let workspace: WorkspaceModel
    let selected: Bool
    /// 由标签栏传入，换位后右键菜单的可用状态随之更新。
    let isOnly, isLast: Bool
    let minWidth: CGFloat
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
                        Button(action: close) {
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
            .background(RoundedRectangle(cornerRadius: 5).fill(background))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(selected ? 0.15 : 0)))
            .contentShape(Rectangle())
            .onTapGesture { workspace.select(repo.id) }
            .tabDraggable(repo)
            .overlay { MiddleClickTarget(action: close).accessibilityHidden(true) }
            .onHover { hovering = $0 }
            .help(repo.directory.path)
            .contextMenu {
                Button("Close Tab", action: close)
                Button("Close Other Tabs") { workspace.closeOthers(repo.id) }
                    .disabled(isOnly)
                Button("Close Tabs to the Right") { workspace.closeToRight(of: repo.id) }
                    .disabled(isLast)
                Divider()
                Button("Move Tab to New Window") { WorkspaceWindowController.moveTabOut(repo.id, from: workspace) }
                    .disabled(isOnly)
                Divider()
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([repo.directory]) }
            }
    }

    private func close() { WorkspaceWindowController.closeRepository(repo.id, in: workspace) }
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
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 1) {
            if let activity = repo.activity {
                HStack(spacing: 6) {
                    // 远程操作进行中时，指针移到活动区把转圈换成同样大小的取消按钮。
                    ZStack {
                        let cancellable = repo.canCancelActivity && hovering
                        ProgressView().controlSize(.small).opacity(cancellable ? 0 : 1)
                        if cancellable {
                            Button { repo.cancelActivity() } label: {
                                Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(.secondary).contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help("Cancel (⌘.)")
                            .accessibilityLabel("Cancel")
                        }
                    }
                    Text(activity).font(.system(size: 13, weight: .medium))
                }
                .contextMenu { Button("Cancel") { repo.cancelActivity() }.disabled(!repo.canCancelActivity) }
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
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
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
