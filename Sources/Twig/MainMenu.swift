import AppKit

@MainActor
enum MainMenu {
    static func make() -> NSMenu {
        let main = NSMenu()

        let app = submenu(main, "Twig")
        item(app, "About Twig", #selector(AppDelegate.showAbout(_:)), "")
        item(app, "Check for Updates…", #selector(AppDelegate.checkForUpdates(_:)), "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Twig", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        item(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Twig", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu(main, "File")
        item(file, "New Tab…", #selector(NSResponder.newWindowForTab(_:)), "t")
        item(file, "Open Repository…", #selector(AppDelegate.openRepository(_:)), "o")
        item(file, "Open in New Window…", #selector(AppDelegate.openRepositoryInNewWindow(_:)), "o", [.command, .shift])
        file.addItem(.separator())
        item(file, "Close Tab", #selector(WorkspaceWindowController.closeTab(_:)), "w")
        item(file, "Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift])

        let edit = submenu(main, "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        item(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let view = submenu(main, "View")
        item(view, "Local Changes", #selector(WorkspaceWindowController.showLocalChanges(_:)), "1")
        item(view, "All Commits", #selector(WorkspaceWindowController.showAllCommits(_:)), "2")
        view.addItem(.separator())
        item(view, "Refresh", #selector(WorkspaceWindowController.refresh(_:)), "r")
        item(view, "Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control])

        view.addItem(.separator())
        AppearancePreference.shared.populate(submenu(view, "Appearance"))

        let repository = submenu(main, "Repository")
        item(repository, "Fetch…", #selector(WorkspaceWindowController.fetch(_:)), "f", [.command, .shift])
        alternate(repository, "Quick Fetch", #selector(WorkspaceWindowController.quickFetch(_:)), "f")
        item(repository, "Pull…", #selector(WorkspaceWindowController.pull(_:)), "l", [.command, .shift])
        alternate(repository, "Quick Pull", #selector(WorkspaceWindowController.quickPull(_:)), "l")
        item(repository, "Push…", #selector(WorkspaceWindowController.push(_:)), "p", [.command, .shift])
        alternate(repository, "Quick Push", #selector(WorkspaceWindowController.quickPush(_:)), "p")
        repository.addItem(.separator())
        item(repository, "Save Stash…", #selector(WorkspaceWindowController.saveStash(_:)), "h", [.command, .shift])
        repository.addItem(.separator())
        item(repository, "New Branch…", #selector(WorkspaceWindowController.newBranch(_:)), "b", [.command, .shift])
        item(repository, "New Tag…", #selector(WorkspaceWindowController.newTag(_:)), "t", [.command, .shift])
        item(repository, "New Worktree…", #selector(WorkspaceWindowController.newWorktree(_:)), "")
        repository.addItem(.separator())
        item(repository, "Apply Patch…", #selector(WorkspaceWindowController.applyPatch(_:)), "")
        repository.addItem(.separator())
        item(repository, "Reveal in Finder", #selector(WorkspaceWindowController.revealInFinder(_:)), "")

        let window = submenu(main, "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        item(window, "Show Next Tab", #selector(WorkspaceWindowController.selectNextRepositoryTab(_:)), "}", [.command])
        item(window, "Show Previous Tab", #selector(WorkspaceWindowController.selectPreviousRepositoryTab(_:)), "{", [.command])
        window.addItem(.separator())
        item(window, "Welcome to Twig", #selector(AppDelegate.showWelcome(_:)), "0", [.command, .shift])
        window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window

        let help = submenu(main, "Help")
        item(help, "Open from Other Apps…", #selector(AppDelegate.showCommandLineHelp(_:)), "")
        NSApp.helpMenu = help

        return main
    }

    private static func submenu(_ main: NSMenu, _ title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        main.addItem(holder)
        return menu
    }

    /// 按住 ⌥ 时替换上一项显示（Fork 的 Quick Fetch / Pull / Push）。
    private static func alternate(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String) {
        let item = item(menu, title, action, key, [.command, .shift, .option])
        item.isAlternate = true
    }

    @discardableResult
    private static func item(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String,
                             _ modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        menu.addItem(item)
        return item
    }
}
