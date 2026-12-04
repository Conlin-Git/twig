import SwiftUI
import TwigCore

struct DiffHeader: View {
    let file: FileChange?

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
        .font(.system(size: 12))
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .background(Palette.chrome)
    }
}

struct DiffView: View {
    let initialLines: [DiffLine]
    let source: FileDiffSource?
    let toolbarFile: FileChange?
    let forceSplit: Bool
    init(lines: [DiffLine], source: FileDiffSource?, toolbarFile: FileChange? = nil, forceSplit: Bool = false,
         placeholder: String = "No file selected") {
        self.toolbarFile = toolbarFile
        self.forceSplit = forceSplit
        self.initialLines = lines
        self.source = source
        self.placeholder = placeholder
    }
    var placeholder = "No file selected"
    /// 超过这个行数的 diff 先不渲染，避免大文件（如锁文件、生成文件）卡住界面。
    static let largeDiffLines = 15_000
    @State private var showLarge = false
    @State private var saving = false
    @State private var topLine: Int?
    @AppStorage("Twig.diff.invisibles") private var invisibles = false
    @AppStorage("Twig.diff.wrapLines") private var wrap = false
    @AppStorage("Twig.diff.entireFile") private var entireFile = false
    @AppStorage("Twig.diff.ignoreWhitespace") private var ignoreWhitespace = false
    @AppStorage("Twig.diff.context") private var context = -1
    @AppStorage("Twig.diff.split") private var split = false
    private struct Request: Equatable {
        let source: FileDiffSource
        let options: DiffDisplayOptions
        let baseline: [DiffLine]
    }
    @State private var filtered: (request: Request, lines: [DiffLine])?

    private var options: DiffDisplayOptions { DiffDisplayOptions(ignoreWhitespace: ignoreWhitespace, context: context >= 0 ? context : nil, entireFile: entireFile) }
    private var request: Request? {
        guard let source, options != DiffDisplayOptions() else { return nil }
        return Request(source: source, options: options, baseline: initialLines)
    }
    private var lines: [DiffLine] {
        guard let request else { return initialLines }
        return filtered?.request == request ? filtered?.lines ?? [] : []
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    DiffHunkButtons(hunks: lines.compactMap { $0.kind == .hunk ? $0.id : nil }, topLine: $topLine) { id in
                        proxy.scrollTo(id, anchor: .topLeading)
                    }
                    HStack(spacing: 5) {
                        if let file = toolbarFile {
                            CommitFileIcon(name: file.fileName)
                            Text(file.path).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .font(.system(size: 12))
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 4)
                    .help(toolbarFile?.path ?? "")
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
                .padding(.horizontal, 4).frame(height: 19)
                Divider()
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
            if let request, filtered?.request != request {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if request != nil, lines.isEmpty {
                Text("No diff with these options").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { content }
            }
        }
        .task(id: request) {
            guard let request else { filtered = nil; return }
            let rows = await request.source.preview(options: request.options)
            if !Task.isCancelled { filtered = (request, rows) }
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
            DiffLayout(lines: lines, split: forceSplit || split, wrap: wrap, invisibles: invisibles, topLine: $topLine)
                .equatable()
            .background(Palette.canvas)
        }
    }
}

private struct DiffHunkButtons: View {
    let hunks: [Int]
    @Binding var topLine: Int?
    let jump: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            button("Go to previous change", "chevron.up", hunks.last { $0 < (topLine ?? 0) })
            button("Go to next change", "chevron.down", hunks.first { $0 > (topLine ?? 0) })
        }
    }

    private func button(_ title: String, _ icon: String, _ id: Int?) -> some View {
        Button { if let id { jump(id) } } label: { Image(systemName: icon).font(.system(size: 10)).frame(width: 18, height: 19) }
            .buttonStyle(.plain).disabled(id == nil).accessibilityLabel(title).help(title)
    }
}

private struct DiffLayout: View, Equatable {
    let lines: [DiffLine]
    let split: Bool
    let wrap: Bool
    let invisibles: Bool
    @Binding var topLine: Int?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.split == rhs.split && lhs.wrap == rhs.wrap && lhs.invisibles == rhs.invisibles && lhs.lines == rhs.lines
    }

    var body: some View {
        DiffScrollPane(lines: lines, split: split, wrap: wrap, invisibles: invisibles, topLine: $topLine)
    }
}

private struct DiffScrollPane: View {
    let lines: [DiffLine]
    let gutter: CGFloat
    let textWidth: CGFloat
    let pairs: [SplitDiffRow]?
    let wrap: Bool
    let invisibles: Bool
    @Binding var topLine: Int?

    init(lines: [DiffLine], split: Bool, wrap: Bool, invisibles: Bool, topLine: Binding<Int?>) {
        self.lines = lines
        self.wrap = wrap
        self.invisibles = invisibles
        self._topLine = topLine
        pairs = split ? SplitDiffRow.rows(lines) : nil
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let advance = ("0" as NSString).size(withAttributes: attributes).width
        var widest: CGFloat = 0, number = 0
        for line in lines {
            number = max(number, line.oldNumber ?? 0, line.newNumber ?? 0)
            guard !wrap else { continue }
            let display = line.displayText(invisibles: invisibles)
            let bytes = display.utf8
            // 可打印 ASCII 等宽；制表符、不可见字符标记及非 ASCII 按实际字形量宽。
            let width = bytes.allSatisfy { (32..<127).contains($0) }
                ? CGFloat(bytes.count) * advance : (display as NSString).size(withAttributes: attributes).width
            widest = max(widest, width)
        }
        textWidth = ceil(widest) + 2
        gutter = CGFloat(max(3, String(number).count)) * 6.5 + 8
    }

    var body: some View {
        VStack(spacing: 0) {
                if pairs != nil {
                    HStack(spacing: 0) {
                        Text("Before").frame(maxWidth: .infinity, alignment: .leading)
                        Text("After").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    Divider()
                }
                GeometryReader { geometry in
                    let naturalWidth = pairs == nil ? textWidth + gutter * 2 + 27 : 2 * (textWidth + gutter + 12) + 1
                    let width = wrap ? geometry.size.width : max(geometry.size.width, naturalWidth)
                    ScrollView(wrap ? .vertical : [.horizontal, .vertical]) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if let pairs {
                                ForEach(pairs) { pair in
                                    SplitDiffLineView(pair: pair, gutter: gutter, width: width, wrap: wrap, invisibles: invisibles).id(pair.id)
                                }
                            } else {
                                ForEach(lines) { line in
                                    DiffLineRow(line: line, gutter: gutter, minWidth: width, wrap: wrap, invisibles: invisibles)
                                        .id(line.id)
                                }
                            }
                        }
                        .scrollTargetLayout()
                        .frame(width: width, alignment: .leading)
                        .padding(.bottom, 8)
                        .background(OverlayScrollStyle())
                    }
                    .defaultScrollAnchor(.topLeading)
                    .scrollPosition(id: $topLine, anchor: .topLeading)
                }
        }
    }
}

private struct DiffLineRow: View {
    let line: DiffLine
    let gutter: CGFloat
    let minWidth: CGFloat
    let wrap: Bool
    let invisibles: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            // Fork：行号字号更小、灰色，行号栏与内容之间有一条细分隔线；每行 17pt。
            HStack(alignment: .top, spacing: 0) {
                Text(line.oldNumber.map(String.init) ?? "")
                    .frame(width: gutter, alignment: .trailing)
                Text(line.newNumber.map(String.init) ?? "")
                    .frame(width: gutter, alignment: .trailing)
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1).padding(.leading, 6)
            }
            .font(.system(size: 10.5, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(minHeight: 17, alignment: .top)
            .background(Palette.canvas)
            // 只平移行号栏；内容、选区和原生滚动条仍共享同一个滚动视图。
            .visualEffect { gutter, geometry in
                gutter.offset(x: max(0, -geometry.frame(in: .scrollView(axis: .horizontal)).minX))
            }
            .zIndex(1)
            content
                .padding(.leading, 4)
                .padding(.trailing, 16)
                .frame(width: max(0, minWidth - gutter * 2 - 7), alignment: .leading)
                .frame(minHeight: 17, alignment: .leading)
                .background(background)
        }
        .font(.system(size: 12, design: .monospaced))
        .textSelection(.enabled)
    }

    @ViewBuilder private var content: some View {
        switch line.kind {
        case .hunk, .meta:
            Text(line.text).foregroundStyle(.secondary).fixedSize(horizontal: !wrap, vertical: true)
        default:
            Text(line.attributedText(invisibles: invisibles)).fixedSize(horizontal: !wrap, vertical: true)
        }
    }

    private var background: Color {
        switch line.kind {
        case .added: Palette.diffAddition
        case .removed: Palette.diffRemoval
        default: .clear
        }
    }
}


private extension DiffLine {
    func displayText(invisibles: Bool) -> String {
        guard invisibles, kind != .hunk, kind != .meta else { return text }
        return visibleWhitespace
    }

    func attributedText(invisibles: Bool) -> AttributedString {
        let shown = displayText(invisibles: invisibles)
        var text = AttributedString(shown.isEmpty ? " " : shown)
        if let range = highlight, range.upperBound <= text.characters.count {
            let start = text.characters.index(text.startIndex, offsetBy: range.lowerBound)
            let end = text.characters.index(text.startIndex, offsetBy: range.upperBound)
            text[start..<end].backgroundColor = (kind == .added ? Palette.added : Palette.removed).opacity(0.55)
        }
        return text
    }
}

private struct SplitDiffLineView: View {
    let pair: SplitDiffRow
    let gutter: CGFloat
    let width: CGFloat
    let wrap: Bool
    let invisibles: Bool

    var body: some View {
        Group {
            if let heading = pair.heading {
                Text(heading.text).foregroundStyle(.secondary).padding(.horizontal, 6)
                    .frame(width: width, alignment: .leading)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    side(pair.before, old: true)
                    Divider()
                    side(pair.after, old: false)
                }
            }
        }
        .textSelection(.enabled)
        .font(.system(size: 12, design: .monospaced))
    }

    private func side(_ side: SplitDiffRow.Side?, old: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 4) {
                let number = old ? side?.line.oldNumber : side?.line.newNumber
                Text(number.map(String.init) ?? "").foregroundStyle(.secondary)
                    .frame(width: gutter, alignment: .trailing)
                if let side { Text(side.line.attributedText(invisibles: invisibles)).fixedSize(horizontal: !wrap, vertical: true) }
            }
            if let note = side?.note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(width: max(0, (width - 1) / 2), alignment: .leading)
        .frame(minHeight: 17, alignment: .topLeading)
        .background(side?.line.kind == .removed ? Palette.diffRemoval :
                    side?.line.kind == .added ? Palette.diffAddition : Color.clear)
    }
}
