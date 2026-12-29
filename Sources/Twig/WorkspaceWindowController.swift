import AppKit
import Combine
import SwiftUI
import TwigCore

extension NSToolbarItem.Identifier {
    static let fetch = Self("twig.fetch")
    static let pull = Self("twig.pull")
    static let push = Self("twig.push")
    static let activity = Self("twig.activity")
    static let quickLaunch = Self("twig.quickLaunch")
    static let stash = Self("twig.stash")
    static let branch = Self("twig.branch")
    static let openIn = Self("twig.openIn")
    static let repositoryActions = Self("twig.repositoryActions")
    static let workspaces = Self("twig.workspaces")
}

/// 一个窗口：左侧整高侧边栏，右侧工具栏 + 仓库标签栏 + 内容。
@MainActor
final class WorkspaceWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSToolbarItemValidation, NSMenuItemValidation {
    private(set) static var all: [WorkspaceWindowController] = []

    let workspace = WorkspaceModel()
    private lazy var workspaceSwitcher = WorkspaceSwitcher(.workspaces, owner: self)
    private var cancellables: Set<AnyCancellable> = []
    private var repoCancellable: AnyCancellable?
    private weak var sidebarItem: NSSplitViewItem?
    /// NSToolbar 在侧栏分隔之后的第一个项前留出的边距，左侧按钮组按它换算成相对侧栏右缘的位置。
    static let toolbarLeadingInset: CGFloat = 13

    static var frontmost: WorkspaceWindowController? {
        NSApp.orderedWindows.lazy.compactMap { $0.windowController as? WorkspaceWindowController }.first
    }

    static func make() -> WorkspaceWindowController {
        let controller = WorkspaceWindowController()
        all.append(controller)
        return controller
    }

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)

        let split = NSSplitViewController()
        let sidebarView = SidebarContainer(workspace: workspace) { [weak self] path in
            guard let self else { return }
            AppDelegate.shared.open(OpenRequest(paths: [path], placement: .currentWindow), into: self)
        }
        let sidebarHost = NSHostingController(rootView: sidebarView)
        sidebarHost.sizingOptions = []
        let sidebar = NSSplitViewItem(sidebarWithViewController: sidebarHost)
        let useDefaultWidth = AppDelegate.shared.quiet || UserDefaults.standard.object(forKey: "NSSplitView Subview Frames TwigWorkspaceSplit") == nil
        // AppKit 初始化侧栏时会先收缩到最小宽度。首次打开给出与默认布局一致的宽度，保留既有分栏设置。
        sidebar.minimumThickness = useDefaultWidth ? 257 : 220
        sidebar.maximumThickness = 460
        sidebar.holdingPriority = .defaultHigh
        sidebar.canCollapse = true
        sidebarItem = sidebar
        let contentHost = NSHostingController(rootView: WorkspaceContentView(workspace: workspace) { [weak self] in
            self?.newWindowForTab(nil)
        })
        contentHost.sizingOptions = []
        let content = NSSplitViewItem(viewController: contentHost)
        content.minimumThickness = 620
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(content)
        if !AppDelegate.shared.quiet { split.splitView.autosaveName = "TwigWorkspaceSplit" }

        window.contentViewController = split
        window.setContentSize(Self.defaultSize)
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        // Fork 的工具栏和标签栏之间没有分隔线（浅色外观下系统默认会画一条）。
        window.titlebarSeparatorStyle = .none
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 980, height: 600)
        window.isReleasedWhenClosed = false
        window.delegate = self

        let toolbar = NSToolbar(identifier: "TwigToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.publisher(for: \.effectiveAppearance, options: [.initial, .new])
            .map { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
            .removeDuplicates()
            .sink { [weak window] dark in
                window?.backgroundColor = dark ? NSColor(Palette.chrome) : .windowBackgroundColor
                window?.titlebarAppearsTransparent = dark
            }
            .store(in: &cancellables)

        restoreFrame(window)

        workspace.$selectedID
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.bindSelectedRepository() }
            .store(in: &cancellables)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var selected: RepositoryModel? { workspace.selected }

    /// 侧栏右缘在窗口中的横坐标；侧栏收起时为 0。
    private var sidebarMaxX: CGFloat {
        guard let item = sidebarItem, !item.isCollapsed, item.viewController.isViewLoaded else { return 0 }
        let view = item.viewController.view
        return view.convert(view.bounds, to: nil).maxX
    }

    private func bindSelectedRepository() {
        defer { window?.toolbar?.validateVisibleItems() }
        guard let repo = selected else {
            repoCancellable = nil
            window?.representedURL = nil
            window?.title = "Twig"
            return
        }
        window?.title = repo.info.title
        window?.representedURL = repo.directory
        repoCancellable = repo.objectWillChange
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.window?.toolbar?.validateVisibleItems() }
    }

    // MARK: - 窗口位置

    private static let frameKey = "TwigLastWindowFrame"

    private func restoreFrame(_ window: NSWindow) {
        // 挂上内容视图后窗口会被缩成分栏视图的默认大小，这里总是显式设定尺寸。
        // 新窗口开在鼠标所在的屏幕（从其他应用点开时，就是用户正在操作的那块屏幕）。
        let screen = Self.screenUnderMouse
        let frame: NSRect
        if let front = Self.frontmost?.window, front.screen == screen || screen == nil {
            let base = Self.fitted(front.frame, minSize: window.minSize, screen: front.screen)
            frame = Self.fitted(base.offsetBy(dx: 28, dy: -28), minSize: window.minSize, screen: front.screen)
        } else if let saved = UserDefaults.standard.string(forKey: Self.frameKey) {
            frame = Self.moved(NSRectFromString(saved), to: screen, minSize: window.minSize)
        } else {
            let visible = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let size = Self.defaultSize
            frame = Self.fitted(NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                                       width: size.width, height: size.height),
                                minSize: window.minSize, screen: screen)
        }
        if AppDelegate.shared.quiet {
            // 自检：保持真实尺寸计算，只把窗口移到屏幕外。
            window.setFrame(NSRect(origin: .zero, size: Snapshot.windowSize ?? frame.size), display: false)
            window.placeQuietly()
        } else {
            window.setFrame(frame, display: false)
        }
    }

    static var screenUnderMouse: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
    }

    /// 把上次保存的窗口位置换算到目标屏幕：保持尺寸与相对位置；同一块屏幕则原样使用。
    static func moved(_ saved: NSRect, to screen: NSScreen?, minSize: NSSize) -> NSRect {
        guard let screen, !screen.visibleFrame.intersects(saved) else { return fitted(saved, minSize: minSize, screen: screen) }
        let source = NSScreen.screens.first { $0.visibleFrame.intersects(saved) }?.visibleFrame ?? saved
        let target = screen.visibleFrame
        var rect = saved
        rect.origin.x = target.minX + (saved.minX - source.minX)
        rect.origin.y = target.minY + (saved.minY - source.minY)
        return fitted(rect, minSize: minSize, screen: screen)
    }

    static let defaultSize = NSSize(width: 1280, height: 820)

    /// 把窗口尺寸限制在最小尺寸与屏幕可见区域之间，并保证窗口落在屏幕内。
    static func fitted(_ rect: NSRect, minSize: NSSize, screen: NSScreen?) -> NSRect {
        let target = screen ?? NSScreen.screens.first { $0.visibleFrame.intersects(rect) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = target?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var result = rect
        if result.width < minSize.width || result.height < minSize.height {
            result.size = NSSize(width: max(defaultSize.width, minSize.width), height: max(defaultSize.height, minSize.height))
            result.origin = NSPoint(x: rect.minX, y: rect.maxY - result.height)
        }
        result.size.width = min(result.width, visible.width)
        result.size.height = min(result.height, visible.height)
        result.origin.x = min(max(result.minX, visible.minX), visible.maxX - result.width)
        result.origin.y = min(max(result.minY, visible.minY), visible.maxY - result.height)
        return result
    }

    func windowDidEndLiveResize(_ notification: Notification) { saveFrame() }
    func windowDidMove(_ notification: Notification) { saveFrame() }

    private func saveFrame() {
        guard let window, !AppDelegate.shared.quiet,
              window.frame.width >= window.minSize.width, window.frame.height >= window.minSize.height else { return }
        UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: Self.frameKey)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if let repo = selected { Task { await repo.refresh() } }
    }

    func windowWillClose(_ notification: Notification) {
        // 先按关闭前的标签保存工作区，再停掉各仓库的监听。
        workspaceSwitcher.finish()
        Self.all.removeAll { $0 === self }
        for repository in workspace.repositories { repository.shutdown() }
    }

    // MARK: - 打开仓库

    /// 恢复默认工作区上次打开的标签。
    func restoreDefaultWorkspace() { _ = workspaceSwitcher.restoreDefault() }

    static func owner(of workspace: WorkspaceModel) -> WorkspaceWindowController? {
        all.first { $0.workspace === workspace }
    }

    /// 移动标签：同一窗口内调整顺序，否则移入目标窗口（index 为插入位置，默认末尾），原窗口空了就关闭。
    static func moveRepository(_ id: UUID, to target: WorkspaceModel, at index: Int? = nil) {
        guard let source = all.first(where: { $0.workspace.repositories.contains { $0.id == id } }),
              let destination = owner(of: target) else { return }
        if source === destination {
            target.moveRepository(id: id, to: index ?? target.repositories.count)
            return
        }
        guard let repo = source.workspace.detach(id) else { return }
        destination.workspace.attach(repo, at: index)
        destination.present()
        if source.workspace.repositories.isEmpty {
            source.workspaceSwitcher.handOffWriting(to: destination.workspaceSwitcher)
            source.window?.close()
        }
    }

    /// 关闭一个标签。它是窗口里最后一个时直接关闭窗口，与红色关闭按钮一致：已存工作区保留这个标签。
    static func closeRepository(_ id: UUID, in workspace: WorkspaceModel) {
        if workspace.repositories.count == 1, workspace.repositories[0].id == id, let window = owner(of: workspace)?.window {
            window.performClose(nil)
        } else {
            workspace.close(id)
        }
    }

    /// 松开的位置落在新窗口顶部往下这么多的地方。
    private static let tearOffTopInset: CGFloat = 26

    /// 把标签拖到窗口外：仓库拆出为独立窗口，窗口顶部中间对准松开的位置。窗口里只有这一个仓库时不动。
    static func tearOffRepository(_ id: UUID, at point: NSPoint) {
        guard let source = all.first(where: { $0.workspace.repositories.contains { $0.id == id } }),
              source.workspace.repositories.count > 1,
              let repo = source.workspace.detach(id) else { return }
        let controller = make()
        controller.workspace.attach(repo)
        if let window = controller.window, !AppDelegate.shared.quiet {
            var frame = window.frame
            frame.origin = NSPoint(x: point.x - frame.width / 2, y: point.y - frame.height + tearOffTopInset)
            let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
            window.setFrame(fitted(frame, minSize: window.minSize, screen: screen), display: false)
        }
        controller.present()
    }

    /// 菜单里的 Move Tab to New Window：新窗口相对原窗口向右下错开。
    static func moveTabOut(_ id: UUID, from workspace: WorkspaceModel) {
        guard let frame = owner(of: workspace)?.window?.frame else { return }
        tearOffRepository(id, at: NSPoint(x: frame.midX + 22, y: frame.maxY - 22 - tearOffTopInset))
    }

    /// 显示窗口；自检时留在屏幕外，不抢焦点。
    func present() {
        if AppDelegate.shared.quiet { window?.orderBack(nil); return }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// 已打开全部这些仓库的窗口：优先仓库恰好一致的，其次最靠前的。
    static func containing(_ roots: [URL]) -> WorkspaceWindowController? {
        let order = NSApp.orderedWindows
        let candidates = all
            .filter { controller in
                let open = Set(controller.workspace.repositories.map(\.info.root))
                return !roots.isEmpty && roots.allSatisfy(open.contains)
            }
            .sorted { lhs, rhs in
                (order.firstIndex { $0 === lhs.window } ?? .max) < (order.firstIndex { $0 === rhs.window } ?? .max)
            }
        return candidates.first { $0.workspace.repositories.count == Set(roots).count } ?? candidates.first
    }

    func add(_ infos: [RepositoryInfo], selectFirst: Bool = true) {
        workspace.add(infos, selectFirst: selectFirst)
        if !AppDelegate.shared.quiet { Recents.add(infos.map(\.root.path)) }
    }

    /// 标签栏 “+” / ⌘T：选择仓库加入当前窗口。
    override func newWindowForTab(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Open"
        panel.message = "Choose repositories to open in this window"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self else { return }
            AppDelegate.shared.open(OpenRequest(paths: panel.urls.map(\.path), placement: .currentWindow), into: self)
        }
    }

    // MARK: - 菜单 / 工具栏动作

    @objc func closeOtherRepositoryTabs(_ sender: Any?) {
        if let selected { workspace.closeOthers(selected.id) }
    }

    @objc func moveTabOut(_ sender: Any?) {
        if let selected { Self.moveTabOut(selected.id, from: workspace) }
    }

    @objc func mergeWorkspaceWindows(_ sender: Any?) {
        let original = selected?.id
        for source in Self.all where source !== self {
            for repository in source.workspace.repositories {
                // Keep a second tab for the same path in its original window to preserve its draft.
                if !workspace.repositories.contains(where: { $0.info.root == repository.info.root }) {
                    Self.moveRepository(repository.id, to: workspace)
                }
            }
        }
        if let original { workspace.select(original) }
    }

    @objc func closeTab(_ sender: Any?) {
        // 设置面板等作为 key window 时，菜单动作也会沿主窗口的响应链到这里，此时应关闭面板而不是后面的标签。
        if let key = NSApp.keyWindow, key !== window { key.performClose(sender); return }
        guard let selected else { window?.performClose(sender); return }
        Self.closeRepository(selected.id, in: workspace)
    }

    @objc func selectNextRepositoryTab(_ sender: Any?) { workspace.selectAdjacent(1) }
    @objc func selectPreviousRepositoryTab(_ sender: Any?) { workspace.selectAdjacent(-1) }
    @objc func showLocalChanges(_ sender: Any?) {
        selected?.sidebarSelection = nil
        selected?.section = .changes
    }
    @objc func showAllCommits(_ sender: Any?) {
        selected?.sidebarSelection = nil
        selected?.section = .commits
    }

    @objc func inspectRepository(_ sender: NSMenuItem) {
        guard let selected, let name = sender.representedObject as? String,
              let tool = RepositoryInspector.Tool(rawValue: name) else { return }
        RepositoryInspector.show(tool, for: selected)
    }
    @objc func refresh(_ sender: Any?) { if let repo = selected { Task { await repo.refresh() } } }
    /// 与 Fork 一致：Fetch… 打开弹窗，Quick Fetch / Pull / Push 直接执行（按住 ⌥ 显示）。
    @objc func fetch(_ sender: Any?) { selected?.sheet = .fetch }
    @objc func pull(_ sender: Any?) { selected?.sheet = .pull }
    @objc func push(_ sender: Any?) { selected?.sheet = .push }
    @objc func quickFetch(_ sender: Any?) { if let repo = selected { Task { await repo.fetch() } } }
    @objc func quickPull(_ sender: Any?) { if let repo = selected { Task { await repo.quickPull() } } }
    @objc func quickPush(_ sender: Any?) { if let repo = selected { Task { await repo.quickPush() } } }
    @objc func cancelActivity(_ sender: Any?) { selected?.cancelActivity() }
    @objc func saveStash(_ sender: Any?) { selected?.sheet = .saveStash([]) }
    @objc func newBranch(_ sender: Any?) { if let repo = selected, let target = repo.headTarget { repo.sheet = .newBranch(target) } }
    @objc func newTag(_ sender: Any?) { if let repo = selected, let target = repo.headTarget { repo.sheet = .newTag(target) } }
    @objc func applyPatch(_ sender: Any?) { selected?.applyPatch() }
    @objc func showRepositoryTool(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String, let tool = RepositoryTool(rawValue: value) else { return }
        selected?.sheet = .repositoryTool(tool)
    }
    @objc func newWorktree(_ sender: Any?) { selected?.sheet = .newWorktree(nil) }
    @objc func revealInFinder(_ sender: Any?) {
        if let repo = selected { NSWorkspace.shared.activateFileViewerSelecting([repo.directory]) }
    }

    private func isEnabled(_ action: Selector?) -> Bool {
        guard let action else { return true }
        let repoActions: [Selector] = [#selector(fetch(_:)), #selector(pull(_:)), #selector(push(_:)), #selector(quickFetch(_:)),
                                       #selector(quickPull(_:)), #selector(quickPush(_:))]
        if repoActions.contains(action) {
            guard let repo = selected, !repo.isBusy else { return false }
            if [#selector(pull(_:)), #selector(push(_:)), #selector(quickPull(_:)), #selector(quickPush(_:))].contains(action) {
                return repo.headBranch != nil && !repo.remotes.isEmpty
            }
            return !repo.remotes.isEmpty
        }
        if action == #selector(cancelActivity(_:)) { return selected?.canCancelActivity == true }
        if action == #selector(quickStash(_:)) { return selected?.canQuickStash == true }
        if action == #selector(saveStash(_:)) {
            guard let repo = selected else { return false }
            return !repo.isBusy && !repo.isMerging && repo.hasHEAD && !repo.status.isEmpty
        }
        if action == #selector(checkoutBranch(_:)) {
            guard let repo = selected else { return false }
            return !repo.isBusy && !repo.isMerging && !repo.branches.isEmpty
        }
        if [#selector(newBranch(_:)), #selector(newTag(_:)), #selector(newWorktree(_:))].contains(action) {
            guard let repo = selected else { return false }
            return !repo.isBusy && repo.headTarget != nil
        }
        if [#selector(applyPatch(_:)), #selector(showRepositoryTool(_:)), #selector(addIgnoreRule(_:)), #selector(composeCommit(_:))].contains(action) {
            guard let repo = selected else { return false }
            return !repo.isBusy
        }
        if [#selector(refresh(_:)), #selector(showLocalChanges(_:)), #selector(showAllCommits(_:)),
            #selector(inspectRepository(_:)), #selector(revealInFinder(_:)), #selector(openTerminal(_:))].contains(action) {
            return selected != nil
        }
        if action == #selector(mergeWorkspaceWindows(_:)) {
            let roots = Set(workspace.repositories.map { $0.info.root })
            return Self.all.contains { other in other !== self && other.workspace.repositories.contains { !roots.contains($0.info.root) } }
        }
        if [#selector(closeOtherRepositoryTabs(_:)), #selector(moveTabOut(_:)),
            #selector(selectNextRepositoryTab(_:)), #selector(selectPreviousRepositoryTab(_:))].contains(action) {
            return workspace.repositories.count > 1
        }
        return true
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool { isEnabled(item.action) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(historyCommand(_:)) {
            guard let command = menuItem.representedObject as? HistoryCommand else { return false }
            menuItem.state = selected.map { command.checked(in: $0) } == true ? .on : .off
            return selected.map { command.enabled(in: $0) } == true
        }
        if menuItem.action == #selector(showLocalChanges(_:)) { menuItem.state = selected?.section == .changes ? .on : .off }
        if menuItem.action == #selector(showAllCommits(_:)) { menuItem.state = selected?.section == .commits ? .on : .off }
        return isEnabled(menuItem.action)
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // 与 Fork 一致：左侧按钮紧随侧栏，仓库框在侧栏右侧区域居中、Branch 紧跟其后（同在 activity 项内），Open in / Home 靠窗口右缘。
        [.sidebarTrackingSeparator, .repositoryActions, .activity, .openIn, .workspaces]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch identifier {
        case .repositoryActions:
            let quickLaunch = button(.quickLaunch, "Quick Launch", NSImage(systemSymbolName: "folder", accessibilityDescription: nil)!, #selector(showQuickLaunch(_:)), "Quick Launch (⌘P)")
            let stash = RepositoryActionToolbarItem(.stash, identifier: .stash, controller: self)
            // 位置取自 Fork（相对侧栏右缘）：Quick Launch 图标中心 46，Fetch | Pull | Push 为 46 宽的分段，Stash 52 宽。
            let x = -Self.toolbarLeadingInset
            return ToolbarActionView.clusterItem(identifier, label: "Repository Actions", slots: [
                .init(source: quickLaunch, x: x + 23, width: 46),
                .init(source: button(.fetch, "Fetch", ToolbarIcons.fetch, #selector(fetch(_:)), "Fetch (⇧⌘F)"), x: x + 100, width: 46),
                .init(source: button(.pull, "Pull", ToolbarIcons.pull, #selector(pull(_:)), "Pull (⇧⌘L)"), x: x + 147, width: 45, separatorBefore: true),
                .init(source: button(.push, "Push", ToolbarIcons.push, #selector(push(_:)), "Push (⇧⌘P)"), x: x + 193, width: 46, separatorBefore: true),
                .init(source: stash, x: x + 253, width: 52)
            ])
        // Fork 右侧最后两个按钮的位置：图标中心距窗口右缘约 89 和 37。
        case .openIn: return ToolbarActionView.toolbarItem(for: OpenInToolbarItem(identifier, workspace: workspace), width: 45)
        case .workspaces: return ToolbarActionView.toolbarItem(for: workspaceSwitcher, width: 46)
        case .activity:
            let host = NSHostingView(rootView: ActivityView(workspace: workspace))
            host.translatesAutoresizingMaskIntoConstraints = false
            let branch = RepositoryActionToolbarItem(.branch, identifier: .branch, controller: self)
            return ToolbarActionView.centeredItem(identifier, card: host, cardSize: NSSize(width: 300, height: 40),
                                                  trailing: branch) { [weak self] window in
                guard let self else { return nil }
                return (sidebarMaxX + window.frame.width) / 2
            }
        default:
            return nil
        }
    }

    private func button(_ identifier: NSToolbarItem.Identifier, _ label: String, _ image: NSImage,
                        _ action: Selector, _ tip: String) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.paletteLabel = label
        item.toolTip = tip
        item.image = image
        item.target = self
        item.action = action
        item.isBordered = true
        return item
    }
}

/// Fork 工具栏的 Fetch / Pull / Push 图标：弯曲的箭头，Pull 实心朝下，Push 实心朝上，Fetch 为空心的 Pull。
enum ToolbarIcons {
    static let pull = make(filled: true, flipped: false)
    static let push = make(filled: true, flipped: true)
    static let fetch = make(filled: false, flipped: false)

    private static func make(filled: Bool, flipped: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let shaft = CGMutablePath()
            shaft.move(to: CGPoint(x: 15.5, y: 2))
            shaft.addQuadCurve(to: CGPoint(x: 8.5, y: 10), control: CGPoint(x: 9, y: 3.2))
            let head = CGMutablePath()
            head.addLines(between: [CGPoint(x: 3.2, y: 9.6), CGPoint(x: 13.6, y: 9.6), CGPoint(x: 8.2, y: 16.2)])
            head.closeSubpath()
            var shape = shaft.copy(strokingWithWidth: 3.4, lineCap: .butt, lineJoin: .round, miterLimit: 4).union(head)
            if flipped {
                var transform = CGAffineTransform(translationX: rect.width, y: rect.height).rotated(by: .pi)
                shape = shape.copy(using: &transform) ?? shape
            }
            context.setFillColor(NSColor.black.cgColor)
            context.setStrokeColor(NSColor.black.cgColor)
            context.addPath(shape)
            if filled {
                context.fillPath()
            } else {
                context.setLineWidth(1.1)
                context.setLineJoin(.round)
                context.strokePath()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

enum Recents {
    private static let key = "TwigRecentRepositories"

    static var paths: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    static func add(_ new: [String]) {
        var list = paths.filter { !new.contains($0) }
        list.insert(contentsOf: new, at: 0)
        UserDefaults.standard.set(Array(list.prefix(30)), forKey: key)
    }

    static func remove(_ path: String) {
        UserDefaults.standard.set(paths.filter { $0 != path }, forKey: key)
    }
}
