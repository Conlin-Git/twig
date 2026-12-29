import SwiftUI
import TwigCore

/// 文件历史可以和工作区并排查看。窗口绑定到原仓库，即使标签移动也能回到对应提交。
@MainActor
final class FileHistoryWindow: NSWindowController, NSWindowDelegate {
    private static var opened: [ObjectIdentifier: FileHistoryWindow] = [:]
    private weak var source: RepositoryModel?

    @discardableResult
    static func show(_ repo: RepositoryModel, path: String, revision: String, blame: Bool) -> FileHistoryWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 580),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        let controller = FileHistoryWindow(window: window)
        controller.source = repo
        let view = FileHistoryView(directory: repo.directory, path: path, revision: revision, blame: blame,
                                   reveal: { [weak controller] in controller?.reveal($0) },
                                   close: { [weak controller] in controller?.close() })
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(NSSize(width: 920, height: 580))
        window.title = (path as NSString).lastPathComponent + " — File History — " + repo.info.title
        window.contentMinSize = NSSize(width: 610, height: 320)
        window.isReleasedWhenClosed = false
        window.delegate = controller
        window.center()
        opened[ObjectIdentifier(controller)] = controller
        if AppDelegate.shared.quiet {
            window.placeQuietly()
            window.orderBack(nil)
        } else {
            controller.showWindow(nil)
        }
        return controller
    }

    func reveal(_ sha: String) {
        guard let source else { return }
        if let owner = WorkspaceWindowController.all.first(where: { $0.workspace.repositories.contains { $0 === source } }) {
            owner.workspace.select(source.id)
            if !AppDelegate.shared.quiet { owner.showWindow(nil) }
        } else if source.isStandalone && !AppDelegate.shared.quiet {
            CommitDetailWindow.bringForward(source)
        }
        source.revealCommit(sha)
    }

    static func closeAll(for repo: RepositoryModel) {
        for controller in opened.values.filter({ $0.source === repo }) { controller.close() }
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        Self.opened.removeValue(forKey: ObjectIdentifier(self))
    }
}

private struct FileHistoryView: View {
    let directory: URL
    let path, revision: String
    let reveal: (String) -> Void
    let close: () -> Void
    @State private var blame: Bool
    @State private var entries = [FileHistory.Entry]()
    @State private var selection: String?
    @State private var limit = 100
    @State private var more = false
    @State private var loading = true
    @State private var error: String?

    init(directory: URL, path: String, revision: String, blame: Bool,
         reveal: @escaping (String) -> Void, close: @escaping () -> Void) {
        self.directory = directory
        self.path = path
        self.revision = revision
        self.reveal = reveal
        self.close = close
        _blame = State(initialValue: blame)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("File History").font(.headline)
                    Text(path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                Spacer()
                Picker("Preview", selection: $blame) {
                    Text("Changes").tag(false)
                    Text("Line Authors").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
            }.padding(12)
            Divider()
            HSplitView {
                List(selection: $selection) {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                StatusBadge(kind: entry.file.kind)
                                Text(entry.subject).lineLimit(2)
                            }
                            Text(entry.author + " · " + entry.id.prefix(8)).foregroundStyle(.secondary).font(.caption)
                            Text(entry.date.formatted(date: .abbreviated, time: .shortened)).font(.caption2)
                        }
                        .tag(entry.id)
                        .help(entry.file.path)
                    }
                    if more {
                        Button("Load Earlier Revisions") { limit += 100 }.disabled(loading)
                    }
                }
                .listStyle(.sidebar)
                .contextMenu(forSelectionType: String.self) { ids in
                    if let entry = entries.first(where: { ids.contains($0.id) }) {
                        Button("Copy Commit SHA") { Clipboard.copy(entry.id) }
                        Button("Copy Subject") { Clipboard.copy(entry.subject) }
                        Divider()
                        CopyPathButtons(paths: [entry.file.path], directory: directory)
                    }
                }
                .copyable { selection }
                .frame(minWidth: 190, idealWidth: 260, maxWidth: 340)
                .background(InitialColumnWidth(.changes))
                Group {
                    if let entry = entries.first(where: { $0.id == selection }) {
                        if blame {
                            if entry.file.kind == .deleted {
                                Text("This file was deleted in this revision.").foregroundStyle(.secondary)
                            } else {
                                LineAttributionView(directory: directory, revision: entry.id, path: entry.file.path, reveal: reveal)
                                .id(entry.id)
                            }
                        } else {
                            RevisionDiff(source: FileDiffSource(entry.file, scope: .commit(entry.id), in: directory))
                        }
                    } else if loading { ProgressView().controlSize(.small) }
                    else { Text(error ?? "No commits for this path").foregroundStyle(.secondary).textSelection(.enabled) }
                }
                .frame(minWidth: 390, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                if let error, !entries.isEmpty { Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled) }
                Spacer()
                Button("Show Commit") {
                    if let selection { reveal(selection) }
                }
                .disabled(selection == nil)
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }.padding(10)
        }
        .task(id: limit) {
            loading = true
            error = nil
            do {
                let found = try await FileHistory.entries(path: path, revision: revision, limit: limit + 1, in: directory)
                try Task.checkCancellation()
                entries = Array(found.prefix(limit))
                more = found.count > limit
                if selection == nil { selection = entries.first?.id }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}

private struct LineAttributionView: View {
    let directory: URL
    let revision, path: String
    let reveal: (String) -> Void
    @State private var lines = [FileHistory.Line]()
    @State private var start = 1
    @State private var hasMore = false
    @State private var loading = true
    @State private var error: String?
    private let pageSize = 150

    var body: some View {
        VStack(spacing: 0) {
            if loading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if lines.isEmpty {
                Text(error ?? "Empty file").foregroundStyle(.secondary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding()
            } else {
                BlamePane(lines: lines, reveal: reveal)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if start > 1 || hasMore {
                Divider()
                HStack {
                    Button("Previous Lines") { start -= pageSize }.disabled(start == 1 || loading)
                    Spacer()
                    Button("Next Lines") { start += pageSize }.disabled(!hasMore || loading)
                }.padding(6)
            }
        }
        .task(id: start) {
            loading = true
            error = nil
            do {
                let found = try await FileHistory.blame(path: path, revision: revision, start: start, count: pageSize + 1, in: directory)
                try Task.checkCancellation()
                lines = Array(found.prefix(pageSize))
                hasMore = found.count > pageSize
            } catch {
                guard !Task.isCancelled else { return }
                lines = []
                hasMore = false
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}

/// 左侧固定显示来源提交、作者和行号，正文可以跨行选取、复制和查找。
private struct BlamePane: NSViewRepresentable {
    let lines: [FileHistory.Line]
    let reveal: (String) -> Void

    func makeNSView(context: Context) -> CodePane {
        let pane = CodePane(gutter: BlameGutter())
        pane.text.codeFont = BlameGutter.font
        return pane
    }

    func updateNSView(_ pane: CodePane, context: Context) {
        guard let gutter = pane.gutter as? BlameGutter else { return }
        gutter.reveal = reveal
        guard gutter.lines.map(\.id) != lines.map(\.id) || gutter.lines.map(\.text) != lines.map(\.text) else { return }
        gutter.lines = lines
        let widest = lines.map { $0.text.replacingOccurrences(of: "\t", with: "    ").codeWidth(BlameGutter.font) }.max() ?? 0
        pane.setRows(lines.map { CodeRow(text: $0.text.hasSuffix("\r") ? String($0.text.dropLast()) : $0.text) },
                     textWidth: ceil(widest) + 2, wraps: false, leading: 8, trailing: 8, lineInset: 1.5)
        pane.text.setAccessibilityLabel("Line authors")
    }
}

private final class BlameGutter: CodeGutter {
    var lines: [FileHistory.Line] = [] { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var reveal: ((String) -> Void)?
    static let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private static let shaWidth: CGFloat = 55, authorX: CGFloat = 71, authorWidth: CGFloat = 95
    override var width: CGFloat { 216 }

    override func draw(row: Int, in rect: NSRect) {
        guard lines.indices.contains(row) else { return }
        let line = lines[row], y = rect.minY + 1.5
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        func text(_ value: String, _ color: NSColor, x: CGFloat, width: CGFloat) {
            (value as NSString).draw(in: NSRect(x: x, y: y, width: width, height: 15),
                                     withAttributes: [.font: Self.font, .foregroundColor: color, .paragraphStyle: style])
        }
        text(String(line.sha.prefix(8)), .linkColor, x: 8, width: Self.shaWidth)
        text(line.author, .labelColor, x: Self.authorX, width: Self.authorWidth)
        Self.number(line.id, font: Self.font, right: Self.authorX + Self.authorWidth + 8 + 42, y: y)
    }

    override func resetCursorRects() {
        addCursorRect(NSRect(x: 8, y: 0, width: Self.shaWidth, height: bounds.height), cursor: .pointingHand)
    }

    /// 点来源提交的短 SHA 跳到该提交。
    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        if x >= 8, x <= 8 + Self.shaWidth, let row = row(at: event), lines.indices.contains(row) { reveal?(lines[row].sha) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let menu = super.menu(for: event), let row = row(at: event), lines.indices.contains(row) else { return nil }
        let sha = lines[row].sha
        menu.addItem(MenuAction("Copy Commit SHA") { Clipboard.copy(sha) })
        return menu
    }
}
