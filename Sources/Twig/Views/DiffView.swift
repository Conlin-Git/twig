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
    var placeholder = "No file selected"

    var body: some View {
        if lines.isEmpty {
            Text(placeholder)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
        } else {
            let maxNumber = lines.reduce(0) { max($0, $1.oldNumber ?? 0, $1.newNumber ?? 0) }
            let gutter = CGFloat(max(3, String(maxNumber).count)) * 7.5 + 10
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
            Text(line.oldNumber.map(String.init) ?? "")
                .frame(width: gutter, alignment: .trailing)
                .foregroundStyle(.secondary)
            Text(line.newNumber.map(String.init) ?? "")
                .frame(width: gutter, alignment: .trailing)
                .foregroundStyle(.secondary)
            content
                .padding(.leading, 10)
                .padding(.trailing, 16)
                .frame(minWidth: max(0, minWidth - gutter * 2), minHeight: 20, alignment: .leading)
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
