import AppKit
import TwigCore

/// NSMenuToolbarItem gives the primary action and menu arrow independent keyboard and accessibility actions.
@MainActor
final class RepositoryActionToolbarItem: NSMenuToolbarItem, NSMenuDelegate {
    enum Kind { case stash, branch }
    private let kind: Kind
    private weak var controller: WorkspaceWindowController?
    private var repository: RepositoryModel? { controller?.workspace.selected }
    private var menuRepositoryID: UUID?
    private var menuRepository: RepositoryModel? {
        guard let repo = repository, repo.id == menuRepositoryID, !repo.isBusy else { return nil }
        return repo
    }

    init(_ kind: Kind, identifier: NSToolbarItem.Identifier, controller: WorkspaceWindowController) {
        self.kind = kind
        self.controller = controller
        super.init(itemIdentifier: identifier)
        label = kind == .stash ? "Stash" : "Branch"
        paletteLabel = label
        image = kind == .stash ? NSImage(systemSymbolName: "archivebox", accessibilityDescription: label) : MenuIcons.branch
        toolTip = kind == .stash ? "Stash changes" : "Create a branch"
        isBordered = true
        showsIndicator = true
        target = self
        action = #selector(primary(_:))
        menu = NSMenu(title: label)
        menu.autoenablesItems = false
        menu.delegate = self
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func validate() { isEnabled = repository != nil && repository?.isBusy == false }

    @objc private func primary(_ sender: Any?) {
        guard let controller, let repo = repository, !repo.isBusy else { return }
        switch kind {
        case .stash: controller.saveStash(sender)
        case .branch: if repo.hasHEAD { controller.newBranch(sender) }
        }
    }

    private struct Selection {
        let repository: UUID
        let stash: StashEntry
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menuRepositoryID = repository?.id
        guard let repo = repository, let controller else { return }
        @discardableResult func add(_ title: String, _ selector: Selector, _ enabled: Bool, target: AnyObject) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
            item.target = target
            item.isEnabled = enabled
            return item
        }
        let ready = repo.hasHEAD && !repo.isBusy
        switch kind {
        case .stash:
            menu.addItem(.sectionHeader(title: "Recent Stashes:"))
            for stash in repo.stashes {
                let item = add(stash.title, #selector(recentStash(_:)), ready, target: self)
                item.representedObject = Selection(repository: repo.id, stash: stash)
                item.toolTip = stash.ref
            }
            menu.addItem(.separator())
            add("Save Snapshot…", #selector(saveSnapshot(_:)), ready && !repo.status.isEmpty, target: self)
            let canQuickSnapshot = ready && repo.status.all.contains { $0.kind != .untracked }
            let quick = add("Save Snapshot", #selector(quickSnapshot(_:)), canQuickSnapshot, target: self)
            quick.keyEquivalentModifierMask = [.option]
            quick.isAlternate = true
        case .branch:
            add("New Branch…", #selector(WorkspaceWindowController.newBranch(_:)), ready, target: controller)
            add("New Worktree…", #selector(WorkspaceWindowController.newWorktree(_:)), ready, target: controller)
            menu.addItem(.separator())
            let settings = add("Lean Branching", #selector(openLeanSettings(_:)), !repo.localBranches.isEmpty && !repo.isBusy, target: self)
            settings.view = settingsHeader(enabled: settings.isEnabled)
            let base = repo.leanMainBranch
            let remote = base.flatMap { repo.upstreamRemote(of: $0) }
            let current = repo.currentBranch
            let destination = base?.name ?? "target"
            let startTarget = base?.ahead == 0 ? (remote ?? base) : base
            let syncTarget = current?.name == base?.name ? (remote ?? base) : startTarget
            let plan = ToolbarLeanPlan(source: current, target: base, start: startTarget)
            let syncPlan = ToolbarLeanPlan(source: current, target: base, start: syncTarget)
            let active = current?.name ?? "HEAD"
            let label = startTarget?.name ?? destination
            let leanReady = ready && !repo.isMerging && plan != nil
            let diverged = (base?.ahead ?? 0) > 0 && (base?.behind ?? 0) > 0
            add("Start Branch on '" + label + "'…", #selector(startLean(_:)), leanReady && !diverged, target: self).representedObject = plan
            add("Sync '" + active + "' (Rebase on '" + (syncTarget?.name ?? destination) + "')", #selector(syncLean(_:)),
                leanReady && (active != destination ? !diverged : remote != nil), target: self).representedObject = syncPlan
            add("Finish '" + active + "' (Merge into '" + destination + "')…", #selector(finishLean(_:)),
                leanReady && active != destination && (base?.behind ?? 0) == 0, target: self).representedObject = plan
        }
    }

    private func settingsHeader(enabled: Bool) -> NSView {
        let header = NSView(frame: NSRect(x: 0, y: 0, width: 175, height: 24))
        header.autoresizingMask = [.width]
        let title = NSTextField(labelWithString: "Lean Branching")
        title.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        title.textColor = .secondaryLabelColor
        title.translatesAutoresizingMaskIntoConstraints = false
        let button = NSButton(image: NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)!,
                              target: self, action: #selector(openLeanSettings(_:)))
        button.isBordered = false
        button.isEnabled = enabled
        button.toolTip = "Lean Branching Settings"
        button.setAccessibilityLabel("Lean Branching Settings")
        button.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(title)
        header.addSubview(button)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 14),
            title.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            button.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            button.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 22),
            button.heightAnchor.constraint(equalToConstant: 22)
        ])
        return header
    }

    @objc private func openLeanSettings(_ sender: Any?) {
        guard let repo = menuRepository, !repo.localBranches.isEmpty else { return }
        menu.cancelTracking()
        repo.sheet = .leanSettings
    }

    @objc private func recentStash(_ item: NSMenuItem) {
        guard let repo = repository, !repo.isBusy, let selection = item.representedObject as? Selection, repo.id == selection.repository,
              repo.stashes.contains(selection.stash) else { return }
        repo.sheet = .applyStash(selection.stash)
    }

    private func ask(_ title: String, message: String, field: NSView, button: String, confirm: @escaping () -> Void) {
        guard let window = controller?.window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        if field is NSTextField { alert.window.initialFirstResponder = field }
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { confirm() } }
    }

    @objc private func quickSnapshot(_ sender: Any?) {
        guard let repo = menuRepository else { return }
        Task { await repo.saveSnapshot(message: "", stageNewFiles: false) }
    }
    @objc private func saveSnapshot(_ sender: Any?) {
        guard let repo = menuRepository else { return }
        repo.sheet = .saveSnapshot
    }

    @objc private func startLean(_ item: NSMenuItem) {
        guard let repo = menuRepository, let plan = item.representedObject as? ToolbarLeanPlan else { return }
        let name = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        name.placeholderString = "New branch name"
        ask("Start Branch", message: "Create and check out a branch from " + plan.start.name + ".", field: name, button: "Start Branch") {
            self.run(.start(name.stringValue), plan: plan, in: repo)
        }
    }
    @objc private func syncLean(_ item: NSMenuItem) {
        guard let repo = menuRepository, let plan = item.representedObject as? ToolbarLeanPlan else { return }
        run(.sync, plan: plan, in: repo)
    }
    @objc private func finishLean(_ item: NSMenuItem) {
        guard let repo = menuRepository, let plan = item.representedObject as? ToolbarLeanPlan else { return }
        let choices = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 270, height: 26))
        choices.addItems(withTitles: ["Fast-forward only", "Create a merge commit"])
        ask("Finish Branch", message: "Merge " + plan.source.name + " into " + plan.target.name + " and keep the feature branch.",
            field: choices, button: "Merge") {
            self.run(.finish(fastForwardOnly: choices.indexOfSelectedItem == 0), plan: plan, in: repo)
        }
    }
    private func run(_ action: ToolbarLeanPlan.Action, plan: ToolbarLeanPlan, in repo: RepositoryModel) {
        Task {
            let ok = await repo.perform(action.title + "…", mayConflict: true) { try await plan.run(action, in: repo.directory) }
            if ok, case .start = action { repo.setLeanMainBranch(plan.target.name) }
            repo.showConflictsIfAny()
        }
    }
}
