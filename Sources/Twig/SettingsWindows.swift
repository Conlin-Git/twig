import AppKit
import SwiftUI
import TwigCore

@MainActor
final class ClientPanel: NSObject, NSWindowDelegate {
    private static var visible: [String: ClientPanel] = [:]
    let window: NSWindow
    let key: String

    static func show<V: View>(_ title: String, key: String, size: CGSize, @ViewBuilder content: () -> V) {
        if let current = visible[key] { current.window.makeKeyAndOrderFront(nil); return }
        let panel = ClientPanel(title, key: key, size: size, content: content())
        visible[key] = panel
        panel.window.makeKeyAndOrderFront(nil)
    }

    private init<V: View>(_ title: String, key: String, size: CGSize, content: V) {
        self.key = key
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = title
        window.isReleasedWhenClosed = false
        let host = NSHostingController(rootView: content)
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(size)
        window.minSize = CGSize(width: min(size.width, 420), height: min(size.height, 220))
        window.delegate = self
        window.center()
    }

    func windowWillClose(_ notification: Notification) { Self.visible.removeValue(forKey: key) }
}

extension AppDelegate {
    @objc func clientSettings(_ sender: Any?) {
        ClientPanel.show("Twig Settings", key: "preferences", size: CGSize(width: 520, height: 270)) { ClientSettingsView() }
    }
    @objc func accounts(_ sender: Any?) {
        ClientPanel.show("Hosting Accounts", key: "accounts", size: CGSize(width: 540, height: 420)) { AccountsView() }
    }
    @objc func sshSettings(_ sender: Any?) {
        let repo = WorkspaceWindowController.frontmost?.workspace.selected
        ClientPanel.show("SSH Identity", key: "ssh:" + (repo?.directory.path ?? ""), size: CGSize(width: 620, height: 240)) {
            SSHSettingsView(repo: repo)
        }
    }
}

extension AppDelegate {
    @objc func newWorkspace(_ sender: Any?) {
        let controller = WorkspaceWindowController.make()
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    @objc func openRecentPath(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        open(OpenRequest(paths: [path], placement: .currentWindow))
    }
    /// ⌘W 在设置、关于等窗口里关闭该窗口（工作区窗口由 WorkspaceWindowController 关闭标签）。
    @objc func closeTab(_ sender: Any?) { NSApp.keyWindow?.performClose(sender) }

    @objc func closeWorkspaces(_ sender: Any?) {
        for controller in WorkspaceWindowController.all { controller.window?.performClose(sender) }
    }
}

@MainActor
final class RecentMenu: NSObject, NSMenuDelegate {
    static let shared = RecentMenu()
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for path in Recents.paths {
            let item = menu.addItem(withTitle: (path as NSString).abbreviatingWithTildeInPath, action: #selector(AppDelegate.openRecentPath(_:)), keyEquivalent: "")
            item.representedObject = path
            item.target = AppDelegate.shared
        }
        if menu.items.isEmpty { menu.addItem(withTitle: "No Recent Repositories", action: nil, keyEquivalent: "") }
    }
}
