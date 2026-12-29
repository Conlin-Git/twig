import AppKit
import SwiftUI
import TwigCore

struct WorkingFileDisplay: Equatable {
    let version: Int
    let filter: String
    let flat: Bool
    var collapsed: Set<String> = []
    var hideUntracked = false
    var filtered: Bool { hideUntracked || !filter.isEmpty }
    var custom: Bool { flat || filtered }

    func matching(_ files: [FileChange]) -> [FileChange] {
        let included = hideUntracked ? files.filter { $0.kind != .untracked } : files
        return FileTree.matchingFiles(included, query: filter)
    }
}

/// 固定行高的 AppKit 表格只为可见行借用单元格。滚动时不发布仓库状态，也不重建文件树。
struct ChangeFileTable: NSViewRepresentable {
    @ObservedObject var repo: RepositoryModel
    let staged: Bool
    let display: WorkingFileDisplay
    let rows: [FileTreeRow]
    let preview: (FileChange) -> Void
    let toggleFolder: (String) -> Void
    /// 选中文件夹时传入路径，选中文件或取消选中时为 nil。
    let selectFolder: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(repo: repo, staged: staged) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = FileTableView()
        let column = NSTableColumn(identifier: .init("File"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 22
        table.usesAutomaticRowHeights = false
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.focusRingType = .none
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let coordinator = context.coordinator
        table.delegate = coordinator
        table.dataSource = coordinator
        table.target = coordinator
        table.navigate = { [weak coordinator, weak table] key in table.map { coordinator?.navigate(key, in: $0) == true } ?? false }
        table.clickFolder = { [weak coordinator, weak table] row in table.map { coordinator?.clickFolder(row, in: $0) == true } ?? false }
        table.selectedPaths = { [weak coordinator, weak table] in table.flatMap { coordinator?.paths(at: $0.selectedRowIndexes) } ?? [] }
        table.doubleAction = #selector(Coordinator.openSelection(_:))
        table.previewSelection = { [weak coordinator] rows in coordinator?.showPreview(rows) }
        table.fileMenu = { [weak coordinator] indexes in coordinator?.menu(for: indexes) }
        table.setAccessibilityLabel(staged ? "Staged files" : "Unstaged files")

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        table.isEnabled = context.environment.isEnabled
        context.coordinator.ready = table.isEnabled
        context.coordinator.preview = preview
        context.coordinator.onToggleFolder = toggleFolder
        context.coordinator.onSelectFolder = selectFolder
        context.coordinator.update(table, display: display, rows: rows)
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let repo: RepositoryModel
        let staged: Bool
        var ready = true
        var preview: ((FileChange) -> Void)?
        var onToggleFolder: ((String) -> Void)?
        var onSelectFolder: ((String?) -> Void)?
        private var rows: [FileTreeRow] = []
        private var positions: [String: Int] = [:]
        private var display: WorkingFileDisplay?
        private var lastSelection: Set<String> = []
        /// 选中的文件夹行。文件选区保持不变，右侧继续显示原来的 diff。
        private var folder: String? { didSet { if oldValue != folder { onSelectFolder?(folder.map { String($0.dropFirst(2)) }) } } }
        private var updating = false

        init(repo: RepositoryModel, staged: Bool) {
            self.repo = repo
            self.staged = staged
        }

        func update(_ table: NSTableView, display next: WorkingFileDisplay, rows newRows: [FileTreeRow]) {
            let rowsChanged = display != next
            let ids = repo.selectedChangeIDs
            guard rowsChanged || lastSelection != ids else { return }
            updating = true
            defer { updating = false }
            if rowsChanged {
                display = next
                rows = newRows
                positions.removeAll(keepingCapacity: true)
                for (index, row) in rows.enumerated() { positions[row.id] = index }
                table.reloadData()
            }
            if folder.map({ lastSelection != ids || positions[$0] == nil }) == true {
                // 正处于 SwiftUI 更新中，状态留到下一轮再改。
                DispatchQueue.main.async { [weak self] in self?.folder = nil }
            }
            let kept = lastSelection == ids ? folder.flatMap { positions[$0] } : nil
            let selection = kept.map { IndexSet(integer: $0) } ?? IndexSet(ids.compactMap { positions[$0] })
            if table.selectedRowIndexes != selection {
                table.selectRowIndexes(selection, byExtendingSelection: false)
                if lastSelection != ids, selection.count == 1, let row = selection.first {
                    table.scrollRowToVisible(row)
                }
            }
            lastSelection = ids
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let cell = tableView.makeView(withIdentifier: ChangeCell.reuseID, owner: nil) as? ChangeCell ?? ChangeCell()
            let collapsed = row + 1 == rows.count || rows[row + 1].depth <= rows[row].depth
            cell.display(rows[row], collapsed: collapsed)
            return cell
        }

        /// 文件夹只能单独选中，多选时略过。
        func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
            guard proposed.count > 1 else { return proposed }
            return proposed.filteredIndexSet { rows.indices.contains($0) && rows[$0].isFile }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView else { return }
            if table.selectedRowIndexes.count == 1, let row = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil, !row.isFile {
                folder = row.id
                return
            }
            folder = nil
            let ids = Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
            let previous = repo.selectedChangeIDs.filter { $0.hasPrefix(staged ? "S:" : "U:") }
            if previous != ids { repo.selectedChangeIDs = ids }
        }

        /// 单击文件夹：选中它并展开或收起，列表获得焦点。
        func clickFolder(_ row: Int, in table: NSTableView) -> Bool {
            guard rows.indices.contains(row), case .folder(let path) = rows[row].kind else { return false }
            table.window?.makeFirstResponder(table)
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            onToggleFolder?(path)
            return true
        }

        private func isCollapsed(_ row: Int) -> Bool {
            row + 1 == rows.count || rows[row + 1].depth <= rows[row].depth
        }

        /// 左键收起文件夹或回到上级，右键展开或进入下级，回车切换展开状态。
        func navigate(_ key: NSEvent.SpecialKey, in table: NSTableView) -> Bool {
            guard table.selectedRowIndexes.count == 1, rows.indices.contains(table.selectedRow) else { return false }
            let index = table.selectedRow
            func select(_ row: Int) {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                table.scrollRowToVisible(row)
            }
            if case .folder(let path) = rows[index].kind {
                switch key {
                case .carriageReturn, .enter: onToggleFolder?(path); return true
                case .leftArrow where !isCollapsed(index), .rightArrow where isCollapsed(index): onToggleFolder?(path); return true
                case .rightArrow: select(index + 1); return true
                default: break
                }
            }
            guard key == .leftArrow, let parent = rows[..<index].lastIndex(where: { $0.depth < rows[index].depth }) else { return false }
            select(parent)
            return true
        }

        @objc func openSelection(_ table: NSTableView) {
            guard ready else { return }
            let selected = files(at: table.selectedRowIndexes)
            if !selected.isEmpty, !repo.isBusy { transfer(selected) }
        }

        /// ⌘C 复制的路径：所选文件，或选中的文件夹。
        func paths(at indexes: IndexSet) -> [String] {
            indexes.compactMap { index in
                guard rows.indices.contains(index) else { return nil }
                switch rows[index].kind {
                case .file(let file): return file.path
                case .folder(let path): return path
                }
            }
        }

        private func files(at indexes: IndexSet) -> [FileChange] {
            let ids = Set(indexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
            return repo.status.selected(ids, staged: staged)
        }

        func showPreview(_ indexes: IndexSet) {
            let selection = files(at: indexes)
            if selection.count == 1, let file = selection.first, file.kind != .conflicted { preview?(file) }
        }

        private func transfer(_ files: [FileChange]) {
            Task { staged ? await repo.unstage(files) : await repo.stage(files) }
        }

        /// 文件夹菜单作用于其中的全部文件；过滤时只作用于匹配的文件。
        private func folderMenu(_ path: String) -> NSMenu {
            let all = (staged ? repo.status.staged : repo.status.unstaged).filter { $0.path.hasPrefix(path + "/") }
            let files = display?.matching(all) ?? all
            let menu = NSMenu()
            menu.autoenablesItems = false
            let enabled = !repo.isBusy && !files.isEmpty
            menu.addItem(MenuAction(staged ? "Unstage Folder" : "Stage Folder", enabled: enabled) { self.transfer(files) })
            if !staged {
                let conflicted = files.contains { $0.kind == .conflicted }
                menu.addItem(MenuAction("Discard Changes…", enabled: enabled && !conflicted) { Task { await self.repo.discard(files) } })
            }
            menu.addItem(.separator())
            menu.addItem(MenuAction("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([self.repo.directory.appendingPathComponent(path)])
            })
            menu.addItem(.separator())
            menu.addItem(MenuAction("Copy Full Path") { Clipboard.copy(self.repo.directory.appendingPathComponent(path).path) })
            menu.addItem(MenuAction("Copy Path") { Clipboard.copy(path) })
            return menu
        }

        func menu(for indexes: IndexSet) -> NSMenu? {
            guard ready else { return nil }
            if indexes.count == 1, let index = indexes.first, rows.indices.contains(index), case .folder(let path) = rows[index].kind {
                return folderMenu(path)
            }
            let files = files(at: indexes)
            guard let first = files.first else { return nil }
            let menu = NSMenu()
            menu.autoenablesItems = false
            let busy = repo.isBusy, conflicted = files.contains { $0.kind == .conflicted }
            menu.addItem(MenuAction("Quick Look Changes", enabled: files.count == 1 && !conflicted) { self.preview?(first) })
            menu.addItem(MenuAction("Open") { self.repo.open(files) })
            if files.count == 1 {
                let url = self.repo.directory.appendingPathComponent(first.path)
                let applications = NSWorkspace.shared.urlsForApplications(toOpen: url)
                if !applications.isEmpty {
                    let choices = NSMenu()
                    choices.autoenablesItems = false
                    for app in applications {
                        let title = FileManager.default.displayName(atPath: app.path)
                        choices.addItem(MenuAction(title) {
                            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) { _, error in
                                if let error { Task { @MainActor in self.repo.failure = .init(title: "Open With", message: error.localizedDescription) } }
                            }
                        })
                    }
                    let item = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
                    item.submenu = choices
                    menu.addItem(item)
                }
            }
            menu.addItem(MenuAction("External Diff…", enabled: !busy && !conflicted && first.kind != .untracked) {
                Task { await self.repo.openExternalDiff(files, staged: self.staged) }
            })
            menu.addItem(MenuAction("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(files.map { self.repo.directory.appendingPathComponent($0.path) })
            })
            menu.addItem(.separator())
            if files.count == 1, let head = repo.headSHA, ![.untracked, .added].contains(first.kind) {
                let path = first.oldPath ?? first.path
                menu.addItem(MenuAction("File History…") { FileHistoryWindow.show(self.repo, path: path, revision: head, blame: false) })
                menu.addItem(MenuAction("Blame / Timeline…") { FileHistoryWindow.show(self.repo, path: path, revision: head, blame: true) })
                menu.addItem(.separator())
            }
            menu.addItem(MenuAction(staged ? "Unstage" : "Stage", enabled: !busy) { self.transfer(files) })
            let filtered = display?.filtered == true
            let bulkTitle = (staged ? "Unstage" : "Stage") + (filtered ? " Matches" : " All")
            let bulk = MenuAction(bulkTitle, enabled: !busy) { [display] in
                guard self.ready, self.display == display, !self.repo.isBusy else { return }
                if let display, display.filtered {
                    let all = self.staged ? self.repo.status.staged : self.repo.status.unstaged
                    self.transfer(display.matching(all))
                } else {
                    Task { self.staged ? await self.repo.unstageAll() : await self.repo.stageAll() }
                }
            }
            if staged {
                menu.addItem(bulk)
            } else {
                menu.addItem(MenuAction("Discard Changes…", enabled: !busy && !conflicted) { Task { await self.repo.discard(files) } })
                menu.addItem(bulk)
                menu.addItem(.separator())
                let ignore = NSMenu()
                ignore.autoenablesItems = false
                let pattern = IgnoreRule.file(first.path)
                ignore.addItem(MenuAction("Ignore \(first.fileName)") { Task { await self.repo.ignore(pattern) } })
                if let suffix = IgnoreRule.fileExtension(first.path) {
                    ignore.addItem(MenuAction("Ignore All .\((first.path as NSString).pathExtension) Files…") { self.repo.sheet = .ignore(suffix) })
                }
                ignore.addItem(.separator())
                ignore.addItem(MenuAction("Custom Pattern…") { self.repo.sheet = .ignore(pattern) })
                let parent = NSMenuItem(title: "Ignore", action: nil, keyEquivalent: "")
                parent.submenu = ignore
                parent.isEnabled = !busy && files.count == 1
                menu.addItem(parent)
            }
            menu.addItem(.separator())
            menu.addItem(MenuAction("Stash \(files.count) File\(files.count == 1 ? "" : "s")…", enabled: !busy && !repo.isMerging && !conflicted) {
                self.repo.sheet = .saveStash(files)
            })
            menu.addItem(MenuAction("Save as Patch…", enabled: !busy && !conflicted) { self.repo.savePatch(files) })
            menu.addItem(.separator())
            menu.addItem(MenuAction("Copy Full Path") {
                let paths = files.map { self.repo.directory.appendingPathComponent($0.path).path }
                Clipboard.copy(paths.joined(separator: "\n"))
            })
            menu.addItem(MenuAction("Copy Path") { self.repo.copyPaths(files) })
            return menu
        }
    }
}

private final class FileTableView: NSTableView {
    var previewSelection: ((IndexSet) -> Void)?
    var fileMenu: ((IndexSet) -> NSMenu?)?
    var navigate: ((NSEvent.SpecialKey) -> Bool)?
    var clickFolder: ((Int) -> Bool)?
    var selectedPaths: () -> [String] = { [] }

    override func mouseDown(with event: NSEvent) {
        let index = row(at: convert(event.locationInWindow, from: nil))
        if event.modifierFlags.intersection([.command, .shift, .control]).isEmpty, clickFolder?(index) == true { return }
        super.mouseDown(with: event)
    }

    @objc func copy(_ sender: Any?) {
        let paths = selectedPaths()
        if !paths.isEmpty { Clipboard.copy(paths.joined(separator: "\n")) }
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(copy(_:)) ? !selectedRowIndexes.isEmpty : super.validateUserInterfaceItem(item)
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, let key = event.specialKey, navigate?(key) == true { return }
        if event.keyCode == 49, event.modifierFlags.intersection([.command, .option, .control]).isEmpty, selectedRowIndexes.count == 1 {
            previewSelection?(selectedRowIndexes)
        } else if (event.keyCode == 36 || event.keyCode == 76), event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           !selectedRowIndexes.isEmpty, let doubleAction {
            sendAction(doubleAction, to: target)
        } else { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        return fileMenu?(selectedRowIndexes.contains(row) ? selectedRowIndexes : IndexSet(integer: row))
    }
}

private final class ChangeCell: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("ChangeCell")
    private let mark = NSImageView()
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var indent: CGFloat = 0
    private var folder = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuseID
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        addSubview(mark)
        addSubview(icon)
        addSubview(label)
        textField = label
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static let badges: [ChangeKind: NSImage] = {
        let kinds: [ChangeKind] = [.modified, .added, .deleted, .renamed, .copied, .typeChanged, .untracked, .conflicted]
        return Dictionary(uniqueKeysWithValues: kinds.map { kind in
            if kind == .conflicted {
                let warning = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Conflict")!
                return (kind, warning.withSymbolConfiguration(.preferringMulticolor()) ?? warning)
            }
            let renderer = ImageRenderer(content: StatusBadge(kind: kind))
            renderer.scale = 2
            return (kind, renderer.nsImage ?? NSImage())
        })
    }()
    private static let directory = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)
    private static let closed = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
    private static let open = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)

    func display(_ row: FileTreeRow, collapsed: Bool) {
        indent = CGFloat(row.depth) * 14
        var deleted = false
        switch row.kind {
        case .folder:
            folder = true
            mark.image = collapsed ? Self.closed : Self.open
            mark.contentTintColor = .secondaryLabelColor
            icon.image = Self.directory
            icon.contentTintColor = .systemBlue
        case .file(let file):
            folder = false
            mark.image = Self.badges[file.kind]
            mark.contentTintColor = nil
            icon.image = CommitFileIcon.image(for: file.fileName)
            icon.contentTintColor = nil
            deleted = file.kind == .deleted
        }
        if deleted {
            label.attributedStringValue = NSAttributedString(string: row.name, attributes: [
                .font: NSFont.systemFont(ofSize: 13), .strikethroughStyle: NSUnderlineStyle.single.rawValue
            ])
        } else {
            label.stringValue = row.name
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let x = indent + (folder ? 0 : 15)
        let size: CGFloat = folder ? 10 : 14
        mark.frame = NSRect(x: x, y: (bounds.height - size) / 2, width: size, height: size)
        icon.frame = NSRect(x: mark.frame.maxX + 5, y: (bounds.height - 14) / 2, width: 14, height: 14)
        let leading = icon.frame.maxX + 5
        label.frame = NSRect(x: leading, y: floor((bounds.height - 17) / 2), width: max(0, bounds.width - leading), height: 17)
    }
}
