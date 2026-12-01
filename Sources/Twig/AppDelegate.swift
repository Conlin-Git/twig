import AppKit
import SwiftUI
import TwigCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let shared = AppDelegate()

    private var welcomeWindow: NSWindow?
    private var openedSomething = false
    /// 自检模式：不激活应用、窗口放到屏幕外，避免打扰正在使用电脑的人。
    var quiet = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
        // 关闭系统原生窗口标签，仓库标签由窗口内的标签栏管理。
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = ShellEnvironment.shared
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
            for path in request.paths {
                do {
                    let info = try await RepositoryInfo.resolve(path)
                    if !infos.contains(where: { $0.root == info.root }) { infos.append(info) }
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
            if !infos.isEmpty {
                let controller: WorkspaceWindowController
                if let target {
                    controller = target
                } else if request.placement == .currentWindow, let front = WorkspaceWindowController.frontmost {
                    controller = front
                } else {
                    controller = WorkspaceWindowController.make()
                }
                controller.add(infos)
                controller.showWindow(nil)
                controller.window?.makeKeyAndOrderFront(nil)
                welcomeWindow?.close()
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

    @objc func checkForUpdates(_ sender: Any?) {
        Task { await Updater.shared.check(userInitiated: true) }
    }

    @objc func showWelcome(_ sender: Any?) {
        if let welcomeWindow {
            welcomeWindow.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: WelcomeView(
            onOpen: { [weak self] in self?.openRepository(nil) },
            onOpenRecent: { [weak self] path in self?.open(OpenRequest(paths: [path], placement: .newWindow)) }
        ))
        window.center()
        welcomeWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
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

struct WelcomeView: View {
    let onOpen: () -> Void
    let onOpenRecent: (String) -> Void
    @State private var recents = Recents.paths

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 112, height: 112)
                Text("Twig").font(.system(size: 28, weight: .semibold))
                Text("A Fork-style Git client").foregroundStyle(.secondary)
                Button("Open Repository…", action: onOpen)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .padding(.top, 8)
            }
            .frame(width: 280)
            .frame(maxHeight: .infinity)

            Divider()

            VStack(alignment: .leading, spacing: 0) {
                Text("Recent").font(.headline).padding(12)
                if recents.isEmpty {
                    Text("No recent repositories").foregroundStyle(.secondary).padding(12)
                    Spacer()
                } else {
                    List(recents, id: \.self) { path in
                        VStack(alignment: .leading, spacing: 1) {
                            Text((path as NSString).lastPathComponent).font(.system(size: 13, weight: .medium))
                            Text((path as NSString).abbreviatingWithTildeInPath)
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.head)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { onOpenRecent(path) }
                        .contextMenu {
                            Button("Open") { onOpenRecent(path) }
                            Button("Remove from List") { Recents.remove(path); recents = Recents.paths }
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 640, height: 420)
    }
}
