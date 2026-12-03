import AppKit
import SwiftUI
import TwigCore

/// 固定行高的 AppKit 表格只为可见行借用单元格。滚动时不发布仓库状态，也不重建文件树。
struct ChangeFileTable: NSViewRepresentable {
    @ObservedObject var repo: RepositoryModel
    let staged: Bool

    func makeCoordinator() -> Coordinator { Coordinator(repo: repo, staged: staged) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = FileTableView()
        let column = NSTableColumn(identifier: .init("File"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 21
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
        table.toggleFolder = { [weak coordinator] row in coordinator?.toggleFolder(row) == true }
        table.doubleAction = #selector(Coordinator.openSelection(_:))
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
        context.coordinator.update(table)
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let repo: RepositoryModel
        let staged: Bool
        private var rows: [FileTreeRow] = []
        private var positions: [String: Int] = [:]
        private var version: Int?
        private var lastSelection: Set<String> = []
        private var updating = false

        init(repo: RepositoryModel, staged: Bool) {
            self.repo = repo
            self.staged = staged
        }

        func update(_ table: NSTableView) {
            let next = staged ? repo.stagedRowsVersion : repo.unstagedRowsVersion
            let ids = repo.selectedChangeIDs
            guard version != next || lastSelection != ids else { return }
            updating = true
            defer { updating = false }
            if version != next {
                version = next
                rows = staged ? repo.stagedRows : repo.unstagedRows
                positions.removeAll(keepingCapacity: true)
                for (index, row) in rows.enumerated() { positions[row.id] = index }
                table.reloadData()
            }
            let selection = IndexSet(ids.compactMap { positions[$0] })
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

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            if case .file = rows[row].kind { return true }
            return false
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView else { return }
            let ids = Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
            let previous = repo.selectedChangeIDs.filter { $0.hasPrefix(staged ? "S:" : "U:") }
            if previous != ids { repo.selectedChangeIDs = ids }
        }

        func toggleFolder(_ row: Int) -> Bool {
            guard rows.indices.contains(row), case .folder(let path) = rows[row].kind else { return false }
            let key = (staged ? "S|" : "U|") + path
            if repo.collapsedFolders.contains(key) { repo.collapsedFolders.remove(key) }
            else { repo.collapsedFolders.insert(key) }
            return true
        }

        @objc func openSelection(_ table: NSTableView) {
            let selected = files(at: table.selectedRowIndexes)
            if !selected.isEmpty { transfer(selected) }
        }

        private func files(at indexes: IndexSet) -> [FileChange] {
            let ids = Set(indexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
            return repo.status.selected(ids, staged: staged)
        }

        private func transfer(_ files: [FileChange]) {
            Task { staged ? await repo.unstage(files) : await repo.stage(files) }
        }

        func menu(for indexes: IndexSet) -> NSMenu? {
            let files = files(at: indexes)
            guard let first = files.first else { return nil }
            let menu = NSMenu()
            menu.autoenablesItems = false
            let busy = repo.isBusy, conflicted = files.contains { $0.kind == .conflicted }
            menu.addItem(FileAction("Open") { self.repo.open(files) })
            menu.addItem(FileAction("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(files.map { self.repo.directory.appendingPathComponent($0.path) })
            })
            menu.addItem(.separator())
            menu.addItem(FileAction(staged ? "Unstage" : "Stage", enabled: !busy) { self.transfer(files) })
            if staged {
                menu.addItem(FileAction("Unstage All", enabled: !busy) { Task { await self.repo.unstageAll() } })
            } else {
                menu.addItem(FileAction("Discard Changes…", enabled: !busy && !conflicted) { Task { await self.repo.discard(files) } })
                menu.addItem(FileAction("Stage All", enabled: !busy) { Task { await self.repo.stageAll() } })
                menu.addItem(.separator())
                let ignore = NSMenu()
                ignore.autoenablesItems = false
                let pattern = IgnoreRule.file(first.path)
                ignore.addItem(FileAction("Ignore \(first.fileName)") { Task { await self.repo.ignore(pattern) } })
                if let suffix = IgnoreRule.fileExtension(first.path) {
                    ignore.addItem(FileAction("Ignore All .\((first.path as NSString).pathExtension) Files…") { self.repo.sheet = .ignore(suffix) })
                }
                ignore.addItem(.separator())
                ignore.addItem(FileAction("Custom Pattern…") { self.repo.sheet = .ignore(pattern) })
                let parent = NSMenuItem(title: "Ignore", action: nil, keyEquivalent: "")
                parent.submenu = ignore
                parent.isEnabled = !busy && files.count == 1
                menu.addItem(parent)
            }
            menu.addItem(.separator())
            menu.addItem(FileAction("Stash \(files.count) File\(files.count == 1 ? "" : "s")…", enabled: !busy && !repo.isMerging && !conflicted) {
                self.repo.sheet = .saveStash(files)
            })
            menu.addItem(FileAction("Save as Patch…", enabled: !busy && !conflicted) { self.repo.savePatch(files) })
            menu.addItem(.separator())
            menu.addItem(FileAction("Copy Path") { self.repo.copyPaths(files) })
            return menu
        }
    }
}

private final class FileAction: NSMenuItem {
    private let performAction: () -> Void
    init(_ title: String, enabled: Bool = true, action: @escaping () -> Void) {
        performAction = action
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        isEnabled = enabled
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func run() { performAction() }
}

private final class FileTableView: NSTableView {
    var fileMenu: ((IndexSet) -> NSMenu?)?
    var toggleFolder: ((Int) -> Bool)?

    override func mouseDown(with event: NSEvent) {
        let index = row(at: convert(event.locationInWindow, from: nil))
        if toggleFolder?(index) == true { return }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76), event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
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
    private static let document = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
    private static let directory = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)
    private static let closed = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
    private static let open = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)

    func display(_ row: FileTreeRow, collapsed: Bool) {
        indent = CGFloat(row.depth) * 14
        var attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13)]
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
            icon.image = Self.document
            icon.contentTintColor = .secondaryLabelColor
            if file.kind == .deleted { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        }
        label.attributedStringValue = NSAttributedString(string: row.name, attributes: attributes)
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
