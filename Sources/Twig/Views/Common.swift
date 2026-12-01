import SwiftUI
import TwigCore

enum Palette {
    static let lanes: [Color] = [
        Color(red: 0.95, green: 0.62, blue: 0.10), Color(red: 0.93, green: 0.30, blue: 0.30),
        Color(red: 0.30, green: 0.68, blue: 0.95), Color(red: 0.40, green: 0.80, blue: 0.40),
        Color(red: 0.70, green: 0.50, blue: 0.95), Color(red: 0.95, green: 0.45, blue: 0.75),
        Color(red: 0.25, green: 0.80, blue: 0.75), Color(red: 0.85, green: 0.75, blue: 0.25),
    ]

    static func lane(_ index: Int) -> Color { lanes[index % lanes.count] }

    static let added = Color(red: 0.20, green: 0.62, blue: 0.30)
    static let removed = Color(red: 0.80, green: 0.25, blue: 0.25)
}

struct StatusBadge: View {
    let kind: ChangeKind

    var body: some View {
        Text(symbol)
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: 14, height: 14)
            .background(RoundedRectangle(cornerRadius: 3).fill(color))
    }

    private var symbol: String {
        switch kind {
        case .added, .untracked: "+"
        case .deleted: "−"
        case .renamed: "R"
        case .copied: "C"
        case .conflicted: "!"
        case .typeChanged: "T"
        case .modified: "M"
        }
    }

    private var color: Color {
        switch kind {
        case .added, .untracked: Palette.added
        case .deleted, .conflicted: Palette.removed
        case .renamed, .copied: Color(red: 0.30, green: 0.55, blue: 0.90)
        default: Color(red: 0.92, green: 0.66, blue: 0.10)
        }
    }
}

struct Avatar: View {
    let name: String
    var size: CGFloat = 16

    var body: some View {
        let hash = name.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
        Text(String(name.first.map { String($0) }?.uppercased() ?? "?"))
            .font(.system(size: size * 0.6, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: 3).fill(Palette.lane(Int(hash % 8)).opacity(0.85)))
    }
}

struct RefBadge: View {
    let label: RefLabel
    let color: Color

    var body: some View {
        HStack(spacing: 3) {
            switch label.kind {
            case .head: Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
            case .remote: Image(systemName: "cloud").font(.system(size: 9))
            case .tag: Image(systemName: "tag").font(.system(size: 9))
            case .local: EmptyView()
            }
            Text(label.name).lineLimit(1)
        }
        .font(.system(size: 11, weight: label.kind == .head ? .semibold : .regular))
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(label.kind == .head ? 0.35 : 0.18)))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(color.opacity(0.9), lineWidth: 1))
    }
}

struct PaneHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack {
            Text(title).font(.system(size: 13, weight: .semibold))
            Spacer()
            trailing
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
    }
}

/// 目录 + 文件名的路径，目录部分弱化显示（Fork 的文件头样式）。
struct PathText: View {
    let path: String

    var body: some View {
        let directory = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        (Text(directory.isEmpty ? "" : directory + "/").foregroundColor(.secondary) + Text(name))
            .lineLimit(1)
            .truncationMode(.head)
    }
}

enum Formatters {
    static let relativeDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()
}
