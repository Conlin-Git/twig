import SwiftUI
import TwigCore

struct DiffHeader: View {
    let file: FileChange?
    let directory: URL

    var body: some View {
        HStack(spacing: 6) {
            if let file {
                Image(systemName: "doc").foregroundStyle(.secondary)
                if let old = file.oldPath {
                    Text(old).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                }
                PathText(path: file.path)
            }
        }
        .textSelection(.enabled)
        .font(.system(size: 12))
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .background(Palette.chrome)
        .overlay { if let file { PathMenuTarget(path: file.path, directory: directory).accessibilityHidden(true) } }
    }
}

/// 路径文字可以选取时，右键会被系统的文本控件接走。这层只接右键，提供 Copy Path / Copy Full Path，其余事件照常交给文字。
struct PathMenuTarget: NSViewRepresentable {
    let path: String
    let directory: URL

    final class Target: NSView {
        var path = "", directory = URL(fileURLWithPath: "/")

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.type == .rightMouseDown || event.type == .rightMouseUp
                    || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) else { return nil }
            return super.hitTest(point)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let path = path, full = directory.appendingPathComponent(path).path
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.addItem(MenuAction("Copy Path") { Clipboard.copy(path) })
            menu.addItem(MenuAction("Copy Full Path") { Clipboard.copy(full) })
            return menu
        }
    }

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) {
        view.path = path
        view.directory = directory
    }
}

/// 各处文件右键菜单共用的 Copy Path / Copy Full Path。
struct CopyPathButtons: View {
    let paths: [String]
    let directory: URL

    var body: some View {
        Button("Copy Path") { Clipboard.copy(paths.joined(separator: "\n")) }
        Button("Copy Full Path") { Clipboard.copy(paths.map { directory.appendingPathComponent($0).path }.joined(separator: "\n")) }
    }
}

struct DiffView: View {
    let initialLines: [DiffLine]?
    let initialError: String?
    let retryInitial: (() -> Void)?
    let source: FileDiffSource?
    let toolbarFile: FileChange?
    let contentVersion: Int
    let forceSplit: Bool
    let onSpace: (() -> Void)?
    /// 仓库正忙时暂存、丢弃按钮置灰但保留在原位，正文不跳动。
    let busy: Bool
    typealias TransferHunk = (FileDiffSource, WorkingPatch, DiffDisplayOptions) -> Void
    let transferHunk: TransferHunk?
    let discardHunk: TransferHunk?
    init(lines: [DiffLine]? = nil, error: String? = nil, retry: (() -> Void)? = nil, source: FileDiffSource?, toolbarFile: FileChange? = nil, contentVersion: Int = 0, forceSplit: Bool = false,
         placeholder: String = "No file selected", busy: Bool = false, transferHunk: TransferHunk? = nil, discardHunk: TransferHunk? = nil,
         onSpace: (() -> Void)? = nil) {
        self.onSpace = onSpace
        self.busy = busy
        self.discardHunk = discardHunk
        self.transferHunk = transferHunk
        self.toolbarFile = toolbarFile
        self.contentVersion = contentVersion
        self.forceSplit = forceSplit
        self.initialLines = lines
        self.initialError = error
        self.retryInitial = retry
        self.source = source
        self.placeholder = placeholder
    }
    var placeholder = "No file selected"
    /// 超过这个行数的 diff 先不渲染，避免大文件（如锁文件、生成文件）卡住界面。
    static let largeDiffLines = 15_000
    @State private var showLarge = false
    @State private var saving = false
    @StateObject private var navigator = DiffNavigator()
    @State private var selectedLines: Set<Int> = []
    @State private var historyRequest: LineHistoryRequest?
    @AppStorage("Twig.diff.invisibles") private var invisibles = false
    @AppStorage("Twig.diff.wrapLines") private var wrap = false
    @AppStorage("Twig.diff.entireFile") private var entireFile = false
    @AppStorage("Twig.diff.ignoreWhitespace") private var ignoreWhitespace = false
    @AppStorage("Twig.diff.context") private var context = -1
    @AppStorage("Twig.diff.split") private var split = false
    private struct Request: Equatable {
        let source: FileDiffSource
        let options: DiffDisplayOptions
        let baseline: [DiffLine]?
        let version: Int
        let attempt: Int
    }
    @State private var attempt = 0
    @State private var showSource = false
    @State private var filtered: (request: Request, lines: [DiffLine], error: String?)?

    private var options: DiffDisplayOptions { DiffDisplayOptions(ignoreWhitespace: ignoreWhitespace, context: context >= 0 ? context : nil, entireFile: entireFile) }
    private var request: Request? {
        guard let source, !isImage, source.prefersImagePreview || initialLines == nil || options != DiffDisplayOptions() else { return nil }
        return Request(source: source, options: options, baseline: initialLines, version: contentVersion, attempt: attempt)
    }
    private var lines: [DiffLine] {
        if isImage { return [] }
        guard let request else { return initialLines ?? [] }
        return filtered?.request == request ? filtered?.lines ?? [] : []
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                    if !isImage { DiffHunkButtons(navigator: navigator) }
                    HStack(spacing: 5) {
                        if let file = toolbarFile {
                            CommitFileIcon(name: file.fileName)
                            if let old = file.oldPath {
                                Text(old).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                            }
                            Text(file.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        }
                    }
                    .font(.system(size: 12))
                    .frame(maxWidth: .infinity)
                    .overlay {
                        if let file = toolbarFile, let source {
                            PathMenuTarget(path: file.path, directory: source.directory).accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 4)
                    .help(toolbarFile?.path ?? "")
                    if !isImage {
                    tool("Ignore whitespaces", "space", active: ignoreWhitespace) { ignoreWhitespace.toggle() }.disabled(source == nil)
                    tool("Show invisible characters", "paragraphsign", active: invisibles) { invisibles.toggle() }
                    tool("Word wrap", "arrow.turn.down.left", active: wrap) { wrap.toggle() }
                    tool("Decrease number of visible lines", "minus", contextLines: true, active: false) { changeContext(-1) }
                        .disabled(source == nil || entireFile || context == 0)
                    tool("Increase number of visible lines", "plus", contextLines: true, active: false) { changeContext(1) }
                        .disabled(source == nil || entireFile)
                    tool("Show entire file", "arrow.up.and.down", contextLines: true, active: entireFile) { entireFile.toggle() }.disabled(source == nil)
                    tool("Side by side diff", "rectangle.split.2x1", active: split || forceSplit) { split.toggle() }
                        .disabled(forceSplit)
                    }
                    if let source, ImageComparison.isSVG(source.file.path) || source.file.oldPath.map(ImageComparison.isSVG) == true {
                        ImageSourceToggle(showSource: $showSource)
                    }
                }
            .padding(.horizontal, 4).frame(height: 20)
            Divider()
            if !isImage, !selectedLines.isEmpty, let source {
                HStack(spacing: 8) {
                    Text("\(selectedLines.count) selected").foregroundStyle(.secondary)
                    if let transferHunk {
                        Button(source.file.staged ? "Unstage Selected Lines" : "Stage Selected Lines") {
                            if let patch = WorkingPatch(lineIDs: selectedLines, in: lines) {
                                transferHunk(source, patch, options)
                            }
                        }
                        .disabled(busy)
                    }
                    Menu("More") {
                        if let id = selectedLines.min(), let index = position(of: id) {
                            Button("History for Selected Lines…") { handle(.history, line: lines[index], source: source) }
                            Button("Copy as Patch") { handle(.copy, line: lines[index], source: source) }
                            if discardHunk != nil, !source.file.staged {
                                Button("Discard Changes…", role: .destructive) { handle(.discard, line: lines[index], source: source) }
                                    .disabled(busy)
                            }
                        }
                    }.fixedSize()
                    Button("Clear") { selectedLines.removeAll() }
                    Spacer()
                }
                .font(.system(size: 12)).padding(.horizontal, 8).padding(.vertical, 3)
                Divider()
            }
            if lines.last?.isPreviewLimit == true, let source {
                HStack {
                    Text("Partial diff preview").foregroundStyle(.secondary)
                    Spacer()
                    Button(saving ? "Saving…" : "Save Full Diff…") { save(source) }.disabled(saving)
                }
                .font(.system(size: 12))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                Divider()
            }
            if let source, isImage {
                ImageDiffView(source: source).id(contentVersion)
            } else if let request, filtered?.request != request {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let message = request == nil ? initialError : filtered?.error {
                VStack(spacing: 8) {
                    Text("Could not read diff").font(.headline)
                    Text(verbatim: message).foregroundStyle(.secondary).textSelection(.enabled)
                    Button("Retry") {
                        if request == nil { retryInitial?() } else { attempt += 1 }
                    }
                }
                .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if source != nil, lines.isEmpty {
                Text(options == DiffDisplayOptions() ? "No text changes" : "No diff with these options").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { content }
        }
        .sheet(item: $historyRequest) { SelectedLineHistorySheet(request: $0) }
        .onChange(of: source) { _, _ in showSource = false; selectedLines.removeAll() }
        .onChange(of: lines) { _, _ in selectedLines.removeAll() }
        .onChange(of: options) { _, _ in selectedLines.removeAll() }
        .task(id: request) {
            guard let request else { filtered = nil; return }
            do {
                let rows = try await request.source.preview(options: request.options)
                if !Task.isCancelled { filtered = (request, rows, nil) }
            } catch {
                if !Task.isCancelled { filtered = (request, [], error.localizedDescription) }
            }
        }
    }

    private func tool(_ title: String, _ icon: String, contextLines: Bool = false, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 1) {
                Image(systemName: icon).font(.system(size: contextLines ? 8 : 11))
                if contextLines {
                    Image(systemName: "line.3.horizontal").font(.system(size: 8))
                }
            }
            .frame(width: 20, height: 19)
            .background(RoundedRectangle(cornerRadius: 4).fill(active ? Color.accentColor.opacity(0.18) : .clear))
        }
        .buttonStyle(.plain).accessibilityLabel(title).help(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func changeContext(_ step: Int) {
        guard let source else { return }
        if context >= 0 { context = max(0, min(Int(Int32.max) - 1, context) + step); return }
        Task {
            let configured = await source.defaultContext()
            context = max(0, min(Int(Int32.max) - 1, context >= 0 ? context : configured) + step)
        }
    }

    private func save(_ source: FileDiffSource) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = source.file.fileName + ".diff"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let settings = options
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                try await source.save(to: destination, options: settings)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    @ViewBuilder private var content: some View {
        if lines.count > Self.largeDiffLines, !showLarge {
            VStack(spacing: 10) {
                if lines.last?.kind == .meta, lines.last?.text == DiffParser.truncationMessage {
                    Text("Preview limited to the first \((lines.count - 1).formatted()) lines").foregroundStyle(.secondary)
                    Button("Show Preview") { showLarge = true }
                } else {
                    Text("This diff is large (\(lines.count.formatted()) lines)").foregroundStyle(.secondary)
                    Button("Show Diff") { showLarge = true }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.canvas)
        } else if lines.isEmpty {
            // Fork 在没有可显示的 diff 时只显示一个灰色的应用标志。
            TwigLogo(size: 112)
                .help(placeholder)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.canvas)
        } else {
            VStack(spacing: 0) {
                if forceSplit || split {
                    HStack(spacing: 0) {
                        Text("Before").frame(maxWidth: .infinity, alignment: .leading)
                        Text("After").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    Divider()
                }
                DiffTextArea(lines: lines, split: forceSplit || split, wrap: wrap, invisibles: invisibles, navigator: navigator,
                             staging: staging, limitation: limitation, actions: rowActions, onSpace: onSpace,
                             syntax: DiffSyntax.language(for: source?.file.path))
            }
            .background(Palette.canvas)
        }
    }

    /// 改动行的 id 目前就是下标，仍按 id 查找，不依赖这一点。
    private func position(of id: Int) -> Int? {
        lines.indices.contains(id) && lines[id].id == id ? id : lines.firstIndex { $0.id == id }
    }

    private var isImage: Bool {
        !showSource && source?.prefersImagePreview == true
    }

    private var patchable: Bool {
        guard let source else { return false }
        return [.added, .deleted, .untracked, .modified].contains(source.file.kind) &&
            !options.ignoreWhitespace && lines.last?.isPreviewLimit != true
    }

    /// 本地改动里不能按块、按行暂存的原因。
    private var limitation: String? {
        guard let source, source.scope == .changes, !patchable else { return nil }
        if options.ignoreWhitespace { return "Turn off “Ignore whitespaces” to stage by hunk or line." }
        if lines.last?.isPreviewLimit == true { return "This is a partial preview. Stage the whole file instead." }
        return "This kind of change can only be staged as a whole file."
    }

    private var rowActions: DiffSelectionActions? {
        guard let source else { return nil }
        return DiffSelectionActions(canPatch: patchable, canDiscard: discardHunk != nil && !source.file.staged && !busy) {
            handle($0, line: $1, selected: $2, source: source)
        }
    }

    private func handle(_ command: DiffSelectionCommand, line: DiffLine, selected: [DiffLine] = [], source: FileDiffSource) {
        let visible = lines, settings = options
        guard let index = position(of: line.id) else { return }
        func changed(_ rows: some Sequence<DiffLine>) -> [DiffLine] { rows.filter { $0.kind == .added || $0.kind == .removed } }
        let rows: [DiffLine]
        if line.kind == .hunk {
            rows = changed(visible.dropFirst(index + 1).prefix { $0.kind != .hunk })
        } else if selectedLines.contains(line.id) { rows = visible.filter { selectedLines.contains($0.id) } }
        else if !selected.isEmpty { rows = command == .history ? selected.filter { $0.kind != .hunk && $0.kind != .meta } : changed(selected) }
        else { rows = [line] }
        if command == .history {
            historyRequest = LineHistoryRequest(source: source, selected: rows, preview: visible, options: settings)
            return
        }
        let selection = line.kind == .hunk ? WorkingPatch(heading: index, in: visible)
            : WorkingPatch(lineIDs: Set(rows.map(\.id)), in: visible)
        guard let selection else { return }
        if command == .discard { discardHunk?(source, selection, settings); return }
        Task { @MainActor in
            do {
                let patch = try await source.patchText(selection, options: settings)
                Clipboard.copy(patch)
            } catch { NSAlert(error: error).runModal() }
        }
    }

    private var staging: DiffStaging? {
        guard let source, patchable else { return nil }
        let visible = lines, settings = options
        return DiffStaging(title: transferHunk == nil ? nil : source.file.staged ? "Unstage Hunk" : "Stage Hunk", busy: busy,
                           selection: selectedLines, select: { selectedLines = $0 }) { id in
            if let index = position(of: id), let hunk = WorkingPatch(heading: index, in: visible) { transferHunk?(source, hunk, settings) }
        }
    }
}
