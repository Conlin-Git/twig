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
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
    }
}

struct DiffView: View {
    let lines: [DiffLine]
    let source: FileDiffSource?
    var placeholder = "No file selected"
    /// 超过这个行数的 diff 先不渲染，避免大文件（如锁文件、生成文件）卡住界面。
    static let largeDiffLines = 15_000
    @State private var showLarge = false
    @State private var saving = false

    var body: some View {
        VStack(spacing: 0) {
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
            content
        }
    }

    private func save(_ source: FileDiffSource) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = source.file.fileName + ".diff"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                try await source.save(to: destination)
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
            .background(Color(nsColor: .textBackgroundColor))
        } else if lines.isEmpty {
            // Fork 在没有可显示的 diff 时只显示一个灰色的应用标志。
            TwigLogo(size: 112)
                .help(placeholder)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
        } else {
            let maxNumber = lines.reduce(0) { max($0, $1.oldNumber ?? 0, $1.newNumber ?? 0) }
            let gutter = CGFloat(max(3, String(maxNumber).count)) * 6.5 + 8
            GeometryReader { geometry in
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(lines) { line in
                            DiffLineRow(line: line, gutter: gutter, minWidth: geometry.size.width)
                        }
                    }
                    .padding(.bottom, 8)
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }
}

private struct DiffLineRow: View {
    let line: DiffLine
    let gutter: CGFloat
    let minWidth: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            // Fork：行号字号更小、灰色，行号栏与内容之间有一条细分隔线；每行 17pt。
            Group {
                Text(line.oldNumber.map(String.init) ?? "")
                    .frame(width: gutter, alignment: .trailing)
                Text(line.newNumber.map(String.init) ?? "")
                    .frame(width: gutter, alignment: .trailing)
            }
            .font(.system(size: 10.5, design: .monospaced))
            .foregroundStyle(.secondary)
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1, height: 17).padding(.leading, 6)
            content
                .padding(.leading, 4)
                .padding(.trailing, 16)
                .frame(minWidth: max(0, minWidth - gutter * 2 - 7), minHeight: 17, alignment: .leading)
                .background(background)
        }
        .font(.system(size: 12, design: .monospaced))
        .textSelection(.enabled)
    }

    @ViewBuilder private var content: some View {
        switch line.kind {
        case .hunk, .meta:
            Text(line.text).foregroundStyle(.secondary).fixedSize()
        default:
            Text(attributed).fixedSize()
        }
    }

    private var attributed: AttributedString {
        var text = AttributedString(line.text.isEmpty ? " " : line.text)
        if let range = line.highlight, range.upperBound <= text.characters.count {
            let start = text.characters.index(text.startIndex, offsetBy: range.lowerBound)
            let end = text.characters.index(text.startIndex, offsetBy: range.upperBound)
            text[start..<end].backgroundColor = (line.kind == .added ? Palette.added : Palette.removed).opacity(0.55)
        }
        return text
    }

    private var background: Color {
        switch line.kind {
        case .added: Palette.added.opacity(0.28)
        case .removed: Palette.removed.opacity(0.28)
        default: .clear
        }
    }
}
