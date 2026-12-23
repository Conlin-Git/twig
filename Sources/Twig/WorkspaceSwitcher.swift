import AppKit
import Combine
import TwigCore

struct NamedWorkspace: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var paths: [String] = []
    var selection: String?
}

@MainActor
final class WorkspaceCatalog: ObservableObject {
    static let shared = WorkspaceCatalog()
    static let preview = WorkspaceCatalog(defaults: nil)
    fileprivate let windows = NSHashTable<WorkspaceSwitcher>.weakObjects()
    private let defaults: UserDefaults?
    @Published private(set) var entries: [NamedWorkspace] {
        didSet { if let data = try? JSONEncoder().encode(entries) { defaults?.set(data, forKey: "Twig.namedWorkspaces") } }
    }

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: "Twig.namedWorkspaces"),
           let saved = try? JSONDecoder().decode([NamedWorkspace].self, from: data), !saved.isEmpty {
            entries = saved
        } else { entries = [.init(name: "Home"), .init(name: "Work")] }
    }

    func save(_ id: UUID, paths: [String], selected: String?) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        guard entries[i].paths != paths || entries[i].selection != selected else { return }
        var entry = entries[i]
        entry.paths = paths
        entry.selection = selected
        entries[i] = entry
    }

    func setName(_ name: String, id: UUID?) -> Bool {
        let name = name.split(separator: "/").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "/")
        guard !name.isEmpty, !entries.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return false }
        if let id {
            guard let i = entries.firstIndex(where: { $0.id == id }) else { return false }
            entries[i].name = name
        } else {
            entries.append(.init(name: name))
        }
        return true
    }

    func canRemove(_ id: UUID) -> Bool {
        entries.count > 1 && !windows.allObjects.contains { $0.current == id }
    }

    func remove(_ id: UUID) {
        guard canRemove(id) else { return }
        entries.removeAll { $0.id == id }
    }
}

@MainActor
final class WorkspaceSwitcher: NSMenuToolbarItem, NSMenuDelegate {
    private weak var window: NSWindow?
    private weak var model: WorkspaceModel?
    private let catalog: WorkspaceCatalog
    fileprivate private(set) var current: UUID
    // An additional window can show the same workspace without replacing the first window’s saved tabs.
    private var writesToCatalog = false
    /// 窗口里的标签是否来自已存工作区（或该工作区本来为空）。只打开了临时仓库的窗口为 false：
    /// 它的标签不写回，避免冷启动打开单个仓库时覆盖原来的标签列表。
    private var showsSavedTabs: Bool
    /// 这次没能打开、但不能确定已被删除的路径（磁盘未挂载、没有访问权限、git 暂时不可用等），保存时留在工作区里。
    private var unopenedPaths: [String] = []
    private var localCopies: [UUID: NamedWorkspace] = [:]
    private var hasOpenedTabs = false
    private var tabObserver: AnyCancellable?
    private var switching = false
    private var observer: AnyCancellable?
    private var restoreTask: Task<Void, Never>?

    convenience init(_ identifier: NSToolbarItem.Identifier, owner: WorkspaceWindowController) {
        self.init(identifier, window: owner.window, model: owner.workspace, catalog: AppDelegate.shared.quiet ? .preview : .shared)
    }

    init(_ identifier: NSToolbarItem.Identifier, window: NSWindow?, model: WorkspaceModel, catalog: WorkspaceCatalog) {
        self.catalog = catalog
        self.window = window
        self.model = model
        current = catalog.entries[0].id
        showsSavedTabs = catalog.entries[0].paths.isEmpty
        super.init(itemIdentifier: identifier)
        paletteLabel = "Workspaces"
        toolTip = "Switch workspace"
        image = Self.workspaceImage
        showsIndicator = false
        writesToCatalog = showsSavedTabs && !hasOtherWriter(for: current)
        catalog.windows.add(self)
        catalog.objectWillChange.send()
        tabObserver = model.$repositories.combineLatest(model.$selectedID).sink { [weak self] repos, selected in
            guard let self else { return }
            if !repos.isEmpty { hasOpenedTabs = true }
            if !switching { saveTabs(repos, selectedID: selected) }
        }
        menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        observer = catalog.$entries.sink { [weak self] entries in
            guard let self, let entry = entries.first(where: { $0.id == self.current }) else { return }
            self.label = entry.name.components(separatedBy: "/").last ?? entry.name
        }
    }

    private static let workspaceImage: NSImage = {
        let image = NSImage(size: NSSize(width: 15, height: 13), flipped: false) { _ in
            for index in 0..<3 {
                let offset = CGFloat(index) * 2
                let rect = NSRect(x: 1 + offset, y: 5 - offset, width: 9, height: 7)
                rect.fill(using: .clear)
                let outline = NSBezierPath(rect: rect)
                outline.lineWidth = 0.8
                NSColor.black.setStroke()
                outline.stroke()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Workspaces"
        return image
    }()

    required init(coder: NSCoder) { fatalError() }
    func finish() {
        guard catalog.windows.contains(self) else { return }
        restoreTask?.cancel()
        if let model { saveTabs(model.repositories, selectedID: model.selectedID) }
        catalog.windows.remove(self)
        tabObserver?.cancel()
        handOffWriting()
        catalog.objectWillChange.send()
    }

    private func hasOtherWriter(for id: UUID) -> Bool {
        catalog.windows.allObjects.contains { $0 !== self && $0.current == id && $0.writesToCatalog }
    }

    /// 负责写入的窗口关闭或切走后，由显示同一工作区的另一个窗口接着保存。只打开了临时仓库的窗口不接手。
    private func handOffWriting() {
        guard writesToCatalog else { return }
        writesToCatalog = false
        let next = catalog.windows.allObjects.first { $0 !== self && $0.current == current && $0.showsSavedTabs && !$0.switching }
        next?.takeOverWriting()
    }

    /// 本窗口的标签都移到了 target：工作区跟着标签走，由 target 继续保存。
    func handOffWriting(to target: WorkspaceSwitcher) {
        guard writesToCatalog, model?.repositories.isEmpty == true, target !== self, target.current == current, !target.switching else { return }
        writesToCatalog = false
        target.unopenedPaths += unopenedPaths
        target.takeOverWriting()
    }

    private func takeOverWriting() {
        guard let model else { return }
        writesToCatalog = true
        showsSavedTabs = true
        localCopies[current] = nil
        saveTabs(model.repositories, selectedID: model.selectedID)
    }

    private func saveTabs(_ repos: [RepositoryModel], selectedID: UUID?) {
        // An untouched Repository Manager window has not loaded the saved Home tabs yet.
        guard hasOpenedTabs, var entry = catalog.entries.first(where: { $0.id == current }) else { return }
        let open = repos.map(\.directory.path)
        // 之后又打开过的仓库按普通标签处理，关掉就不再保留。
        unopenedPaths.removeAll(where: open.contains)
        entry.paths = open + unopenedPaths
        entry.selection = repos.first(where: { $0.id == selectedID })?.directory.path
        if writesToCatalog {
            catalog.save(current, paths: entry.paths, selected: entry.selection)
        } else {
            localCopies[current] = entry
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(.sectionHeader(title: "Workspaces:"))
        var folders: [String: NSMenu] = [:]
        for entry in catalog.entries {
            let parts = entry.name.components(separatedBy: "/")
            var parent = menu, path = ""
            for folder in parts.dropLast() {
                path += "/" + folder
                if let existing = folders[path] { parent = existing; continue }
                let group = NSMenu(title: folder)
                group.autoenablesItems = false
                parent.addItem(withTitle: folder, action: nil, keyEquivalent: "").submenu = group
                folders[path] = group
                parent = group
            }
            let item = parent.addItem(withTitle: parts.last ?? entry.name, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.id
            item.state = entry.id == current && showsSavedTabs ? .on : .off
            item.isEnabled = !switching && model?.repositories.contains(where: \.isBusy) == false
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Configure…", action: #selector(configure), keyEquivalent: "").target = self
    }

    @objc private func choose(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { load(id) }
    }

    /// 启动或重新打开应用时恢复默认工作区。没有可恢复的标签时返回 false。
    func restoreDefault() -> Bool {
        guard !showsSavedTabs, !hasOpenedTabs, !hasOtherWriter(for: current) else { return false }
        return load(current, restoring: true)
    }

    /// restoring：启动时的自动恢复。恢复完成前用户已经打开了别的仓库时，两者合并，不丢下任何一边。
    @discardableResult
    private func load(_ id: UUID, restoring: Bool = false) -> Bool {
        guard !switching, let model, !model.repositories.contains(where: \.isBusy),
              let shared = catalog.entries.first(where: { $0.id == id }) else { return false }
        // 临时窗口再次选择当前工作区时载入已存的标签，而不是自己的临时副本。
        let local = id == current && !showsSavedTabs ? nil : localCopies[id]
        let dest = local ?? shared
        guard id != current || !showsSavedTabs || (!hasOpenedTabs && !dest.paths.isEmpty) else { return false }
        switching = true
        let tabs = model.repositories.map(\.id)
        restoreTask = Task { [weak self] in
            let results = await RepositoryInfo.resolvePaths(dest.paths)
            guard let self else { return }
            defer { switching = false }
            let opened = model.repositories.map(\.id), merging = restoring && opened != tabs
            guard !Task.isCancelled, merging || (tabs == opened && !model.repositories.contains(where: \.isBusy)),
                  catalog.entries.contains(where: { $0.id == id }) else { return }
            // 打不开的目录跳过，其余仓库照常打开。
            var infos: [RepositoryInfo] = [], skipped: [String] = [], selection = dest.selection
            for (path, result) in zip(dest.paths, results) {
                switch result {
                case .success(let info):
                    infos.append(info)
                    if path == dest.selection { selection = info.root.path }
                case .failure: skipped.append(path)
                }
            }
            if id != current {
                saveTabs(model.repositories, selectedID: model.selectedID)
                handOffWriting()
            }
            writesToCatalog = local == nil && !hasOtherWriter(for: id)
            showsSavedTabs = local == nil
            if local == nil { localCopies[id] = nil }
            let removed = skipped.filter(Self.wasDeleted)
            unopenedPaths = skipped.filter { !removed.contains($0) }
            current = id
            label = catalog.entries.first(where: { $0.id == id })?.name.components(separatedBy: "/").last ?? dest.name
            hasOpenedTabs = true
            if merging {
                // 已存的标签排在前面，保持用户正在看的标签。
                model.add(infos, selectFirst: false)
                let roots = infos.map(\.root)
                for tab in model.repositories where opened.contains(tab.id) && !roots.contains(tab.info.root) {
                    model.moveRepository(id: tab.id, to: model.repositories.count)
                }
                var seen = Set<URL>()
                model.orderNewTabs(roots.filter { seen.insert($0).inserted })
            } else {
                model.replace(with: infos, selectedPath: selection)
            }
            saveTabs(model.repositories, selectedID: model.selectedID)
            catalog.objectWillChange.send()
            if !skipped.isEmpty { report(kept: unopenedPaths, removed: removed) }
        }
        return true
    }

    /// 确实已被删除或移走：最近一级仍存在的目录可以读取，里面有别的内容，但没有它。
    /// 磁盘没挂载（挂载点不存在或是空目录）、没有访问权限或 git 暂时不可用时，仓库只是现在打不开。
    static func wasDeleted(_ path: String) -> Bool {
        var missing = path
        while true {
            var info = stat()
            guard lstat(missing, &info) != 0, errno == ENOENT else { return false }
            let parent = (missing as NSString).deletingLastPathComponent
            guard parent != "/Volumes", parent != "/", !parent.isEmpty else { return false }
            if lstat(parent, &info) == 0 {
                guard let siblings = try? FileManager.default.contentsOfDirectory(atPath: parent), !siblings.isEmpty else { return false }
                return !siblings.contains((missing as NSString).lastPathComponent)
            }
            missing = parent
        }
    }

    private func report(kept: [String], removed: [String]) {
        guard let window, window.isVisible, !AppDelegate.shared.quiet else { return }
        let alert = NSAlert(), count = kept.count + removed.count
        alert.messageText = count == 1 ? "1 repository could not be opened" : "\(count) repositories could not be opened"
        var parts: [String] = []
        if !kept.isEmpty { parts.append("Unavailable right now, kept in this workspace:\n" + kept.joined(separator: "\n")) }
        if !removed.isEmpty { parts.append("No longer on disk, removed from this workspace:\n" + removed.joined(separator: "\n")) }
        alert.informativeText = parts.joined(separator: "\n\n")
        alert.beginSheetModal(for: window)
    }

    @objc private func configure() {
        guard let window else { return }
        let panel = NSPanel(contentRect: .init(x: 0, y: 0, width: 300, height: 320),
                            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = "Workspaces"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.contentViewController = WorkspaceEditor(catalog: catalog, selected: current)
        window.beginSheet(panel)
    }
}

@MainActor
private final class WorkspaceEditor: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let catalog: WorkspaceCatalog
    private let table = NSTableView()
    private let remove = NSButton()
    private var selected: UUID?
    private var rows: [NamedWorkspace] = []
    private var observer: AnyCancellable?

    init(catalog: WorkspaceCatalog, selected: UUID) {
        self.catalog = catalog
        self.selected = selected
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 320))
        preferredContentSize = view.frame.size
        let title = NSTextField(labelWithString: "Workspaces")
        title.font = .boldSystemFont(ofSize: 13)
        title.frame = NSRect(x: 20, y: 283, width: 260, height: 17)
        view.addSubview(title)
        let help = NSTextField(labelWithString: "Use '/' as path separator to create folders")
        help.font = .systemFont(ofSize: 11)
        help.textColor = .secondaryLabelColor
        help.frame = NSRect(x: 20, y: 264, width: 260, height: 16)
        view.addSubview(help)

        let column = NSTableColumn(identifier: .init("workspace"))
        let cell = NSTextFieldCell(textCell: "")
        cell.isEditable = true
        column.dataCell = cell
        column.isEditable = true
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.allowsEmptySelection = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 72, width: 260, height: 188))
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        view.addSubview(scroll)
        table.sizeLastColumnToFit()

        let footer = NSBox(frame: NSRect(x: 20, y: 53, width: 260, height: 19))
        footer.boxType = .custom
        footer.borderColor = .separatorColor
        footer.borderWidth = 1
        footer.fillColor = .controlBackgroundColor
        view.addSubview(footer)

        let add = NSButton()
        for (index, button) in [add, remove].enumerated() {
            let title = index == 0 ? "Add workspace" : "Remove workspace"
            button.image = NSImage(systemSymbolName: index == 0 ? "plus" : "minus", accessibilityDescription: title)
            button.imagePosition = .imageOnly
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.bezelStyle = .smallSquare
            button.controlSize = .small
            button.target = self
            button.action = index == 0 ? #selector(addWorkspace) : #selector(removeWorkspace)
            button.frame = NSRect(x: 20 + CGFloat(index) * 24, y: 53, width: 24, height: 19)
            view.addSubview(button)
        }

        let close = NSButton(title: "Close", target: self, action: #selector(closeSheet))
        close.bezelStyle = .rounded
        close.keyEquivalent = "\r"
        close.frame = NSRect(x: 204, y: 12, width: 80, height: 32)
        view.addSubview(close)
        reload()
        observer = catalog.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in self?.reload() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(table)
    }

    private func reload() {
        let entries = catalog.entries
        if rows.map(\.id) != entries.map(\.id) || rows.map(\.name) != entries.map(\.name) {
            let wanted = selected
            // End editing against the old row IDs before replacing the backing array.
            table.abortEditing()
            rows = entries
            table.reloadData()
            let row = entries.firstIndex { $0.id == wanted } ?? 0
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            selected = entries[row].id
        }
        remove.isEnabled = selected.map(catalog.canRemove) ?? false
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        rows[row].name
    }

    func tableView(_ tableView: NSTableView, setObjectValue value: Any?, for tableColumn: NSTableColumn?, row: Int) {
        guard rows.indices.contains(row), let name = value as? String else { return }
        if !catalog.setName(name, id: rows[row].id), let window = view.window {
            let alert = NSAlert()
            alert.messageText = "Enter a unique workspace name."
            alert.beginSheetModal(for: window)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard rows.indices.contains(table.selectedRow) else { return }
        selected = rows[table.selectedRow].id
        remove.isEnabled = catalog.canRemove(rows[table.selectedRow].id)
    }

    @objc private func addWorkspace() {
        guard view.window?.makeFirstResponder(table) == true else { return }
        var suffix = 1
        var name = "New Workspace"
        while !catalog.setName(name, id: nil) {
            suffix += 1
            name = "New Workspace \(suffix)"
        }
        selected = catalog.entries.last?.id
        reload()
        table.scrollRowToVisible(table.selectedRow)
        table.editColumn(0, row: table.selectedRow, with: nil, select: true)
    }

    @objc private func removeWorkspace() {
        guard let selected, view.window?.makeFirstResponder(table) == true else { return }
        catalog.remove(selected)
        reload()
    }

    @objc private func closeSheet() {
        guard let window = view.window, window.makeFirstResponder(nil), window.attachedSheet == nil else { return }
        window.sheetParent?.endSheet(window)
    }
}
