import SwiftUI
import TwigCore
import UniformTypeIdentifiers

enum Palette {
    static let lanes: [Color] = [
        Color(red: 0.95, green: 0.62, blue: 0.10), Color(red: 0.93, green: 0.30, blue: 0.30),
        Color(red: 0.30, green: 0.68, blue: 0.95), Color(red: 0.40, green: 0.80, blue: 0.40),
        Color(red: 0.70, green: 0.50, blue: 0.95), Color(red: 0.95, green: 0.45, blue: 0.75),
        Color(red: 0.25, green: 0.80, blue: 0.75), Color(red: 0.85, green: 0.75, blue: 0.25),
    ]

    static func lane(_ index: Int) -> Color { lanes[index % lanes.count] }

    // Opaque workspace surfaces keep navigation, file lists and code distinct in either appearance.
    static let canvasColor = dynamic(light: 0xFFFFFF, dark: 0x282828)
    static let canvas = Color(nsColor: canvasColor)
    static let history = surface(light: 0xFFFFFF, dark: 0x24292C)
    static let files = surface(light: 0xF5F8FA, dark: 0x24292C)
    static let localChangesList = surface(light: 0xF5F8FA, dark: 0x24292C)
    static let sidebar = surface(light: 0xEAF1F3, dark: 0x1D2022)
    static let inactiveSidebar = surface(light: 0xEAF1F3, dark: 0x272C2D)
    static let chrome = surface(light: 0xEFF4F5, dark: 0x282828)
    static let detailTabBar = surface(light: 0xEFF4F5, dark: 0x343434)
    static let repositoryCard = surface(light: 0xF5F8FA, dark: 0x3C3C3C)
    static let selection = surface(light: 0xCCE5E9, dark: 0x3D3D3D)
    static let activeTab = surface(light: 0xCCE5E9, dark: 0x4D4D4D)
    static let diffAddition = dynamic(light: 0xDDF3E7, dark: 0x3C5C41)
    static let diffRemoval = dynamic(light: 0xFCE6E6, dark: 0x633E3D)

    private static func surface(light: UInt32, dark: UInt32) -> Color { Color(nsColor: dynamic(light: light, dark: dark)) }

    private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }

    static let tag = Color(red: 0.42, green: 0.45, blue: 0.86)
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

/// Fork 风格的作者头像：按邮箱生成的 5×5 对称像素图（identicon）。
struct Avatar: View {
    let name: String
    var email = ""
    var size: CGFloat = 16

    var body: some View {
        let hash = Self.hash(email.isEmpty ? name : email.lowercased())
        let hue = Double(hash % 360) / 360
        let foreground = Color(hue: hue, saturation: 0.45, brightness: 0.78)
        Canvas { context, canvasSize in
            context.fill(Path(CGRect(origin: .zero, size: canvasSize)), with: .color(Color(white: 0.94)))
            let cell = canvasSize.width / 5
            for row in 0..<5 {
                for column in 0..<3 where (hash >> UInt64(8 + row * 3 + column)) & 1 == 1 {
                    for x in Set([column, 4 - column]) {
                        context.fill(Path(CGRect(x: CGFloat(x) * cell, y: CGFloat(row) * cell, width: cell, height: cell)),
                                     with: .color(foreground))
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size / 8))
    }

    /// FNV-1a 加 splitmix64 收尾，让每一位都充分混合（否则相近的名字会得到相同图案）。
    private static func hash(_ seed: String) -> UInt64 {
        var hash = seed.unicodeScalars.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1.value)) &* 1099511628211 }
        hash = (hash ^ (hash >> 30)) &* 0xbf58476d1ce4e5b9
        hash = (hash ^ (hash >> 27)) &* 0x94d049bb133111eb
        return hash ^ (hash >> 31)
    }
}

/// 空状态里的单色 Twig 标志（对应 Fork 的圆圈餐叉）：圆圈里一根主干、一条分叉和一片叶子。
struct TwigLogo: View {
    var size: CGFloat = 112

    var body: some View {
        Canvas { context, canvas in
            let s = canvas.width
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
            let color = GraphicsContext.Shading.color(.primary.opacity(0.28))
            let line = StrokeStyle(lineWidth: s * 0.055, lineCap: .round)
            context.stroke(Path(ellipseIn: CGRect(x: s * 0.04, y: s * 0.04, width: s * 0.92, height: s * 0.92)),
                           with: color, style: line)
            var trunk = Path()
            trunk.move(to: p(0.42, 0.27)); trunk.addLine(to: p(0.42, 0.75))
            trunk.move(to: p(0.42, 0.63))
            trunk.addCurve(to: p(0.62, 0.42), control1: p(0.42, 0.50), control2: p(0.62, 0.56))
            context.stroke(trunk, with: color, style: StrokeStyle(lineWidth: s * 0.07, lineCap: .round))
            for center in [p(0.42, 0.27), p(0.42, 0.75), p(0.62, 0.42)] {
                context.fill(Path(ellipseIn: CGRect(x: center.x - s * 0.07, y: center.y - s * 0.07, width: s * 0.14, height: s * 0.14)),
                             with: color)
            }
            var leaf = Path()
            leaf.move(to: p(0.66, 0.36))
            leaf.addCurve(to: p(0.77, 0.22), control1: p(0.65, 0.27), control2: p(0.71, 0.22))
            leaf.addCurve(to: p(0.66, 0.36), control1: p(0.78, 0.30), control2: p(0.74, 0.36))
            context.fill(leaf, with: color)
        }
        .frame(width: size, height: size)
    }
}

/// Fork 的分支图标（git-branch 字形）。
struct BranchGlyph: View {
    var size: CGFloat = 13
    var lineWidth: CGFloat = 1.1

    var body: some View {
        BranchGlyphShape()
            .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
    }
}

struct BranchGlyphShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width, h = rect.height
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * w, y: rect.minY + y * h) }
        let r = w * 0.13
        for center in [point(0.3, 0.16), point(0.3, 0.84), point(0.74, 0.22)] {
            path.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        }
        path.move(to: point(0.3, 0.16 + 0.13 * w / h))
        path.addLine(to: point(0.3, 0.84 - 0.13 * w / h))
        path.move(to: point(0.74, 0.22 + 0.13 * w / h))
        path.addCurve(to: point(0.3, 0.68), control1: point(0.74, 0.52), control2: point(0.3, 0.46))
        return path
    }
}

/// Fork 的远程图标：云朵里一个分支图标。
struct RemoteGlyph: View {
    var size: CGFloat = 15

    var body: some View {
        ZStack {
            Image(systemName: "cloud").font(.system(size: size, weight: .light))
            BranchGlyph(size: size * 0.42, lineWidth: 0.9).offset(y: size * 0.1)
        }
        .frame(width: size + 2, height: size)
    }
}

/// 提交列表中的引用标签。与 Fork 一致：远程分支与标签带一个图标小框；
/// 本地分支和远程分支分别显示完整名称。
struct RefBadge: View {
    let label: RefLabel
    let color: Color

    var body: some View {
        let tint = label.kind == .tag ? Palette.tag : color
        HStack(spacing: 4) {
            switch label.kind {
            case .remote: iconBox(tint)
            case .tag: iconBox(tint)
            case .head: Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy))
            case .local: EmptyView()
            }
            Text(label.name).lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: 12, weight: label.kind == .head ? .bold : .regular))
        .padding(.leading, label.kind == .remote || label.kind == .tag ? 1 : 5)
        .padding(.trailing, 5)
        .frame(height: 18)
        .background(RoundedRectangle(cornerRadius: 4).fill(tint.opacity(0.28)))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(tint, lineWidth: 1))
        .fixedSize(horizontal: false, vertical: true)
    }

    private func iconBox(_ tint: Color) -> some View {
        Group {
            if label.kind == .tag {
                Image(systemName: "tag").font(.system(size: 10)).rotationEffect(.degrees(90))
            } else {
                RemoteGlyph(size: 11)
            }
        }
        .frame(width: 18, height: 14)
        .background(RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.25)))
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(tint.opacity(0.9), lineWidth: 0.8))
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
        .background(Palette.detailTabBar)
    }
}

struct CommitFileIcon: View {
    let name: String
    @MainActor private static let cache = NSCache<NSString, NSImage>()

    @MainActor static func image(for name: String) -> NSImage {
        let suffix = (name as NSString).pathExtension.lowercased()
        if let hit = cache.object(forKey: suffix as NSString) { return hit }
        let image = NSWorkspace.shared.icon(for: UTType(filenameExtension: suffix) ?? .data)
        cache.countLimit = 128
        cache.setObject(image, forKey: suffix as NSString)
        return image
    }

    var body: some View {
        Image(nsImage: Self.image(for: name))
            .resizable().frame(width: 14, height: 14)
            .accessibilityHidden(true)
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

/// Fork 的日期格式：今天 / 昨天用相对说法，其他为 “Nov 17, 2026 at 20:49”；界面文案固定英文。
enum Formatters {
    private static let english = Locale(identifier: "en_US_POSIX")

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = english
        formatter.dateFormat = format
        return formatter
    }

    private static let time = formatter("HH:mm")
    private static let day = formatter("MMM d, yyyy 'at' HH:mm")
    private static let long = formatter("MMMM d, yyyy 'at' HH:mm:ss 'GMT'xxxxx")

    static func commitDate(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "Today at " + time.string(from: date) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday at " + time.string(from: date)
        }
        return day.string(from: date)
    }

    /// 提交详情：November 17, 2026 at 20:49:30 GMT+8
    static func longDate(_ date: Date) -> String {
        long.string(from: date).replacingOccurrences(of: #"GMT([+-])0?(\d+):00"#, with: "GMT$1$2", options: .regularExpression)
    }
}
