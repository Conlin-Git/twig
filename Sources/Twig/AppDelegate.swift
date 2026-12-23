import AppKit
import SwiftUI
import TwigCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let shared = AppDelegate()

    private var openedSomething = false
    private var openingWindows: [[String]: WorkspaceOpening] = [:]
    /// 自检模式：不激活应用、窗口放到屏幕外，避免打扰正在使用电脑的人。
    var quiet = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        AppearancePreference.shared.restore()
        NSApp.mainMenu = MainMenu.make()
        // 关闭系统原生窗口标签，仓库标签由窗口内的标签栏管理。
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A login shell may source slow plugins. Git workers share the result,
        // while AppKit can create the first window immediately.
        Task.detached(priority: .userInitiated) { _ = ShellEnvironment.shared }
        if Snapshot.runIfRequested() { openedSomething = true; return }
        Updater.shared.checkOnLaunchIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, !self.openedSomething, WorkspaceWindowController.all.isEmpty else { return }
            self.showDefaultWorkspace()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // 只剩最小化的窗口时交给系统恢复它，不再另开空窗口。
        if !flag, WorkspaceWindowController.all.isEmpty { showDefaultWorkspace() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// URL Scheme（twig://open?...）与 Finder / `open -a Twig 目录...` 都会到这里。
    func application(_ application: NSApplication, open urls: [URL]) {
        openedSomething = true
        var folders: [String] = []
        for url in urls {
            if url.isFileURL {
                folders.append(url.path)
            } else if let request = OpenRequest(url: url) {
                open(request)
            } else {
                alert("Unsupported link", url.absoluteString)
            }
        }
        // 一次打开多个目录 → 新窗口；单个目录 → 加入当前窗口（与 Fork 一致）。
        if !folders.isEmpty {
            open(OpenRequest(paths: folders, placement: folders.count > 1 ? .newWindow : .currentWindow))
        }
    }

    func open(_ request: OpenRequest, into target: WorkspaceWindowController? = nil) {
        openedSomething = true
        let reusePending = request.placement == .newWindow && target == nil
        if reusePending, let pending = openingWindows[request.paths], !pending.windowWasClosed { return }
        let opening = WorkspaceOpening(placement: request.placement, target: target)
        if reusePending { openingWindows[request.paths] = opening }
        Task { @MainActor in
            defer {
                if reusePending, openingWindows[request.paths] === opening { openingWindows[request.paths] = nil }
            }
            let results = await RepositoryInfo.resolvePaths(request.paths) { index, result in
                if case .success(let info) = result { await opening.receive(info, at: index) }
            }
            opening.finish()
            let errors = results.compactMap { result -> String? in
                if case .failure(let error) = result { return error.localizedDescription }
                return nil
            }
            if !errors.isEmpty { alert("Some folders could not be opened", errors.joined(separator: "\n")) }
        }
    }

    private func alert(_ title: String, _ message: String) {
        if quiet {
            FileHandle.standardError.write(Data("alert: \(title)\n\(message)\n".utf8))
            return
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        NSApp.activate()
        alert.runModal()
    }

    // MARK: - 菜单动作

    @objc func openRepository(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Open"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        open(OpenRequest(paths: panel.urls.map(\.path), placement: .currentWindow))
    }

    @objc func openRepositoryInNewWindow(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Open"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        open(OpenRequest(paths: panel.urls.map(\.path), placement: .newWindow))
    }

    /// 没有窗口时 ⌘T 等同于打开仓库。
    @objc func newWindowForTab(_ sender: Any?) { openRepository(sender) }

    @objc func showAbout(_ sender: Any?) { AboutWindowController.shared.show() }

    @objc func checkForUpdates(_ sender: Any?) {
        Task { await Updater.shared.check(userInitiated: true) }
    }

    /// 没有仓库时显示 Fork 式的空窗口：侧边栏 Recent / Repositories，内容区为 Repository Manager。
    @objc func showWelcome(_ sender: Any?) {
        let controller = WorkspaceWindowController.all.first { $0.workspace.repositories.isEmpty } ?? WorkspaceWindowController.make()
        controller.present()
        if !quiet { NSApp.activate() }
    }

    /// 启动或点程序坞图标重新打开时，恢复默认工作区上次的标签；没有可恢复的就是空窗口。
    private func showDefaultWorkspace() {
        showWelcome(nil)
        WorkspaceWindowController.all.last?.restoreDefaultWorkspace()
    }

    @objc func showCommandLineHelp(_ sender: Any?) {
        let cli = Bundle.main.resourceURL?.appendingPathComponent("twig").path ?? "Twig.app/Contents/Resources/twig"
        alert("Open repositories from other apps",
              """
              URL scheme (one new window, every repository as a tab):
              twig://open?path=/repo/a&path=/repo/b

              Add to the current window:
              twig://open?window=current&path=/repo/a

              Command line:
              \(cli) /repo/a /repo/b
              """)
    }
}

extension NSWindow {
    /// 自检窗口放到屏幕外，并排在桌面层级之下：系统会把离屏窗口的弹窗拉回屏幕内，弹窗沿用这个层级，同样不会露出来。
    func placeQuietly() {
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        ignoresMouseEvents = true
        animationBehavior = .none
        setFrameOrigin(NSPoint(x: -12000, y: 80))
    }
}

/// Routes a batch progressively while keeping tab order independent of filesystem response times.
@MainActor
final class WorkspaceOpening {
    private let placement: OpenRequest.Placement
    private var destination: WorkspaceWindowController?
    private var presented: WorkspaceWindowController?
    private var automaticSelection: UUID?
    private var resolved: [URL: (index: Int, info: RepositoryInfo)] = [:]
    private var originalRoots = Set<URL>()
    private var delivered = Set<URL>()

    init(placement: OpenRequest.Placement, target: WorkspaceWindowController?) {
        self.placement = placement
        destination = target
    }

    var windowWasClosed: Bool {
        guard let presented else { return false }
        return !WorkspaceWindowController.all.contains { $0 === presented }
    }

    func receive(_ info: RepositoryInfo, at index: Int) {
        if let old = resolved[info.root], old.index <= index { return }
        resolved[info.root] = (index, info)
        let ordered = resolved.values.sorted { $0.index < $1.index }.map(\.info)
        if windowWasClosed { return }
        if destination == nil {
            if placement == .newWindow, let existing = WorkspaceWindowController.containing(ordered.map(\.root)) {
                // This window can display the first result already. Don't add tabs until routing is certain.
                if presented !== existing, let first = existing.workspace.repositories.first(where: { $0.info.root == ordered[0].root }) {
                    existing.workspace.select(first.id)
                    present(existing)
                }
                return
            }
            destination = WorkspaceWindowController.all.first { $0.workspace.repositories.isEmpty }
                ?? (placement == .currentWindow ? WorkspaceWindowController.frontmost : nil)
                ?? WorkspaceWindowController.make()
        }
        guard let controller = destination, WorkspaceWindowController.all.contains(where: { $0 === controller }) else { return }
        if delivered.isEmpty { originalRoots = Set(controller.workspace.repositories.map(\.info.root)) }
        let new = ordered.filter { !delivered.contains($0.root) }
        if !new.isEmpty {
            controller.add(new, selectFirst: delivered.isEmpty)
            delivered.formUnion(new.map(\.root))
        }
        controller.workspace.orderNewTabs(ordered.map(\.root).filter { !originalRoots.contains($0) })
        present(controller)
    }

    func finish() {
        guard let presented, WorkspaceWindowController.all.contains(where: { $0 === presented }),
              presented.workspace.selectedID == automaticSelection,
              let first = resolved.values.min(by: { $0.index < $1.index }),
              let tab = presented.workspace.repositories.first(where: { $0.info.root == first.info.root }) else { return }
        presented.workspace.select(tab.id)
    }

    private func present(_ controller: WorkspaceWindowController) {
        guard presented !== controller else { return }
        presented = controller
        automaticSelection = controller.workspace.selectedID
        if AppDelegate.shared.quiet { controller.window?.orderBack(nil); return }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}
