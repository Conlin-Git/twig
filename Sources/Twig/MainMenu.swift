import AppKit
import TwigCore

@MainActor
enum MainMenu {
    static func make() -> NSMenu {
        let main = NSMenu()

        let app = submenu(main, "Twig")
        item(app, "About Twig", #selector(AppDelegate.showAbout(_:)), "")
        item(app, "Settings…", #selector(AppDelegate.clientSettings(_:)), ",")
        item(app, "Hosting Accounts…", #selector(AppDelegate.accounts(_:)), "")
        item(app, "Repository SSH Identity…", #selector(AppDelegate.sshSettings(_:)), "")
        item(app, "Check for Updates…", #selector(AppDelegate.checkForUpdates(_:)), "")
        app.addItem(.separator())
        NSApp.servicesMenu = submenu(app, "Services")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Twig", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        item(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Twig", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu(main, "File")
        item(file, "New Window", #selector(AppDelegate.newWorkspace(_:)), "n")
        item(file, "New Tab…", #selector(NSResponder.newWindowForTab(_:)), "t")
        item(file, "Create New Local Repository…", #selector(AppDelegate.createRepository(_:)), "")
        item(file, "Clone…", #selector(AppDelegate.cloneRepository(_:)), "n", [.command, .shift])
        item(file, "Open…", #selector(AppDelegate.openRepository(_:)), "o")
        submenu(file, "Open Recent").delegate = RecentMenu.shared
        item(file, "Quick Launch…", #selector(WorkspaceWindowController.showQuickLaunch(_:)), "p")
        let previousLaunch = item(file, "Quick Launch…", #selector(WorkspaceWindowController.showQuickLaunch(_:)), "p", [.command, .option])
        previousLaunch.isHidden = true
        previousLaunch.allowsKeyEquivalentWhenHidden = true
        item(file, "Open in New Window…", #selector(AppDelegate.openRepositoryInNewWindow(_:)), "o", [.command, .shift])
        file.addItem(.separator())
        item(file, "Close Tab", #selector(WorkspaceWindowController.closeTab(_:)), "w")
        item(file, "Close Other Tabs", #selector(WorkspaceWindowController.closeOtherRepositoryTabs(_:)), "")
        item(file, "Close All Workspace Windows", #selector(AppDelegate.closeWorkspaces(_:)), "")
        item(file, "Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift])

        let edit = submenu(main, "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        item(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let find = submenu(edit, "Find")
        // 焦点不在代码里（如文件列表、过滤框）时，查找命令交给当前窗口显示的代码视图。
        for (title, action, key, modifiers): (String, NSTextFinder.Action, String, NSEvent.ModifierFlags) in [
            ("Find…", .showFindInterface, "f", [.command]),
            ("Find and Replace…", .showReplaceInterface, "f", [.command, .option]),
            ("Find Next", .nextMatch, "g", [.command]),
            ("Find Previous", .previousMatch, "g", [.command, .shift]),
            ("Use Selection for Find", .setSearchString, "e", [.command])
        ] {
            let entry = item(find, title, #selector(NSTextView.performTextFinderAction(_:)), key, modifiers)
            entry.tag = action.rawValue
            entry.target = CodeFinder.shared
        }
        item(find, "Jump to Selection", #selector(NSTextView.centerSelectionInVisibleArea(_:)), "j")

        let spelling = submenu(edit, "Spelling and Grammar")
        item(spelling, "Show Spelling and Grammar", #selector(NSTextView.showGuessPanel(_:)), "")
        item(spelling, "Check Document Now", #selector(NSTextView.checkSpelling(_:)), "")
        item(spelling, "Check Spelling While Typing", #selector(NSTextView.toggleContinuousSpellChecking(_:)), "")
        item(spelling, "Check Grammar With Spelling", #selector(NSTextView.toggleGrammarChecking(_:)), "")
        let substitutions = submenu(edit, "Substitutions")
        item(substitutions, "Smart Quotes", #selector(NSTextView.toggleAutomaticQuoteSubstitution(_:)), "")
        item(substitutions, "Smart Dashes", #selector(NSTextView.toggleAutomaticDashSubstitution(_:)), "")
        item(substitutions, "Text Replacement", #selector(NSTextView.toggleAutomaticTextReplacement(_:)), "")
        let transformations = submenu(edit, "Transformations")
        item(transformations, "Make Upper Case", #selector(NSTextView.uppercaseWord(_:)), "")
        item(transformations, "Make Lower Case", #selector(NSTextView.lowercaseWord(_:)), "")
        item(transformations, "Capitalize", #selector(NSTextView.capitalizeWord(_:)), "")

        let view = submenu(main, "View")
        item(view, "Show Uncommitted Changes", #selector(WorkspaceWindowController.showLocalChanges(_:)), "1")
        item(view, "Show All Commits", #selector(WorkspaceWindowController.showAllCommits(_:)), "2")
        let details = submenu(view, "Commit Details")
        for command in HistoryCommand.allCases {
            item(command.inDetails ? details : view, command.rawValue, #selector(WorkspaceWindowController.historyCommand(_:)),
                 command.key, command.modifiers).representedObject = command
        }
        view.addItem(.separator())
        let insights = submenu(view, "Repository Insights")
        for tool in RepositoryInspector.Tool.allCases {
            let entry = item(insights, tool.rawValue + "…", #selector(WorkspaceWindowController.inspectRepository(_:)), "")
            entry.representedObject = tool.rawValue
        }
        view.addItem(.separator())
        item(view, "Refresh", #selector(WorkspaceWindowController.refresh(_:)), "r")
        item(view, "Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control])

        view.addItem(.separator())
        AppearancePreference.shared.populate(submenu(view, "Appearance"))

        let repository = submenu(main, "Repository")
        item(repository, "Commit", #selector(WorkspaceWindowController.composeCommit(_:)), "c", [.command, .shift])
        item(repository, "Add .gitignore…", #selector(WorkspaceWindowController.addIgnoreRule(_:)), "")
        repository.addItem(.separator())
        item(repository, "Fetch…", #selector(WorkspaceWindowController.fetch(_:)), "f", [.command, .shift])
        alternate(repository, "Quick Fetch", #selector(WorkspaceWindowController.quickFetch(_:)), "f")
        item(repository, "Pull…", #selector(WorkspaceWindowController.pull(_:)), "l", [.command, .shift])
        alternate(repository, "Quick Pull", #selector(WorkspaceWindowController.quickPull(_:)), "l")
        item(repository, "Push…", #selector(WorkspaceWindowController.push(_:)), "p", [.command, .shift])
        alternate(repository, "Quick Push", #selector(WorkspaceWindowController.quickPush(_:)), "p")
        item(repository, "Cancel Remote Operation", #selector(WorkspaceWindowController.cancelActivity(_:)), ".")
        repository.addItem(.separator())
        item(repository, "Save Stash…", #selector(WorkspaceWindowController.saveStash(_:)), "h", [.command, .shift])
        alternate(repository, "Quick Stash", #selector(WorkspaceWindowController.quickStash(_:)), "h")
        repository.addItem(.separator())
        item(repository, "Checkout Branch…", #selector(WorkspaceWindowController.checkoutBranch(_:)), "b")
        item(repository, "New Branch…", #selector(WorkspaceWindowController.newBranch(_:)), "b", [.command, .shift])
        item(repository, "New Tag…", #selector(WorkspaceWindowController.newTag(_:)), "t", [.command, .shift])
        item(repository, "New Worktree…", #selector(WorkspaceWindowController.newWorktree(_:)), "")
        repository.addItem(.separator())
        item(repository, "Apply Patch…", #selector(WorkspaceWindowController.applyPatch(_:)), "")
        for tool in RepositoryTool.allCases {
            item(repository, tool.title + "…", #selector(WorkspaceWindowController.showRepositoryTool(_:)), "")
                .representedObject = tool.rawValue
        }
        repository.addItem(.separator())
        item(repository, "Show in Finder", #selector(WorkspaceWindowController.revealInFinder(_:)), "o", [.command, .control])
        item(repository, "Open in Terminal", #selector(WorkspaceWindowController.openTerminal(_:)), "t", [.command, .control])
        repository.addItem(.separator())
        for tool in [RepositoryInspector.Tool.treemap, .statistics, .performance] {
            let title = tool == .performance ? "Performance Benchmark" : tool.rawValue
            item(repository, title + "…", #selector(WorkspaceWindowController.inspectRepository(_:)), "").representedObject = tool.rawValue
        }

        let window = submenu(main, "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        // ⇧Tab 的按键字符是 U+0019（backtab），不是制表符。
        for (title, action, key, tabKey, tabModifiers): (String, Selector, String, String, NSEvent.ModifierFlags) in [
            ("Show Next Tab", #selector(WorkspaceWindowController.selectNextRepositoryTab(_:)), "}", "\t", [.control]),
            ("Show Previous Tab", #selector(WorkspaceWindowController.selectPreviousRepositoryTab(_:)), "{", "\u{19}", [.control, .shift])
        ] {
            item(window, title, action, key, [.command, .shift])
            // 浏览器习惯的 ⌃Tab / ⌃⇧Tab：隐藏的菜单项只提供快捷键，菜单外观不变。
            let tab = item(window, title, action, tabKey, tabModifiers)
            tab.isHidden = true
            tab.allowsKeyEquivalentWhenHidden = true
        }
        item(window, "Move Tab to New Window", #selector(WorkspaceWindowController.moveTabOut(_:)), "")
        item(window, "Merge Workspace Windows", #selector(WorkspaceWindowController.mergeWorkspaceWindows(_:)), "")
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
