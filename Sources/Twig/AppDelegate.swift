import AppKit
import SwiftUI
import TwigCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let shared = AppDelegate()

    private var openedSomething = false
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
            self.showWelcome(nil)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWelcome(nil) }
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
        Task { @MainActor in
            var infos: [RepositoryInfo] = []
            var errors: [String] = []
            var seen = Set<URL>()
            for result in await RepositoryInfo.resolvePaths(request.paths) {
                do {
                    let info = try result.get()
                    if seen.insert(info.root).inserted { infos.append(info) }
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
            if !infos.isEmpty {
                let controller: WorkspaceWindowController
                if let target {
                    controller = target
                } else if request.placement == .newWindow,
                          let existing = WorkspaceWindowController.containing(infos.map(\.root)) {
                    // 要打开的仓库已全部在某个窗口里（如 Jiraboard 重复点击）：切到那个窗口和标签，不再新开。
                    controller = existing
                } else if let empty = WorkspaceWindowController.all.first(where: { $0.workspace.repositories.isEmpty }) {
                    // 空状态窗口（Repository Manager）直接用来打开仓库，与 Fork 一致。
                    controller = empty
                } else if request.placement == .currentWindow, let front = WorkspaceWindowController.frontmost {
                    controller = front
                } else {
                    controller = WorkspaceWindowController.make()
                }
                controller.add(infos)
                controller.showWindow(nil)
                controller.window?.makeKeyAndOrderFront(nil)
                if !quiet { NSApp.activate() }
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
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        if !quiet { NSApp.activate() }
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
