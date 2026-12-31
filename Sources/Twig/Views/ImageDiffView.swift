import SwiftUI
import TwigCore

struct ImageDiffView: View {
    enum Mode: String, CaseIterable { case side = "Side by Side", swipe = "Swipe", onion = "Onion Skin" }
    let source: FileDiffSource
    @State private var comparison: ImageComparison?
    @State private var failure: String?
    @State private var mode = Mode.side
    @State private var fraction = 0.5
    @State private var highlight = false

    var body: some View {
        Group {
            if let pair = comparison {
                if let left = pair.before, let right = pair.after {
                    comparisonView(left, right)
                } else if let left = pair.left, let right = pair.right {
                    sideBySide(left, right)
                } else if let side = pair.right ?? pair.left {
                    ImagePreviewPane(side: side, title: pair.left == nil ? "Added" : "Deleted")
                }
            } else if let failure {
                ContentUnavailableView("Binary file", systemImage: "photo", description: Text(failure))
            } else { ProgressView().controlSize(.small) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.canvas)
        .task(id: source) {
            comparison = nil
            failure = nil
            do {
                let pair = try await ImageComparison.load(source)
                try Task.checkCancellation()
                comparison = pair
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }

    private func comparisonView(_ left: ImageComparison.Frame, _ right: ImageComparison.Frame) -> some View {
        VStack(spacing: 6) {
            HStack {
                Picker("Comparison", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().disabled(highlight)
                Toggle(isOn: $highlight) { Image(systemName: "square.dashed.inset.filled") }
                    .toggleStyle(.button).accessibilityLabel("Highlight pixels")
                    .help("Highlight differences at preview resolution")
            }.controlSize(.small)
            if mode == .side && !highlight {
                sideBySide(.image(left), .image(right))
            } else {
                GeometryReader { proxy in
                    let width = proxy.size.width, height = proxy.size.height
                    let position = width * fraction
                    let scale = min(width / max(left.displaySize.width, right.displaySize.width),
                                    height / max(left.displaySize.height, right.displaySize.height))
                    let after = layer(right, scale: scale, in: proxy.size)
                    ZStack {
                        layer(left, scale: scale, in: proxy.size)
                        if highlight {
                            after.blendMode(.difference)
                        } else if mode == .onion {
                            after.opacity(fraction)
                        } else {
                            after.mask(alignment: .trailing) { Rectangle().frame(width: width - position) }
                            Rectangle().fill(Color.accentColor).frame(width: 2, height: height)
                                .position(x: position, y: height / 2)
                        }
                    }
                    .frame(width: width, height: height)
                    .compositingGroup().clipped().contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged {
                        guard !highlight, mode == .swipe, width > 0 else { return }
                        fraction = min(1, max(0, $0.location.x / width))
                    })
                }
                if highlight {
                    Text("Pixel differences at preview resolution").font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack {
                        Text("Before")
                        Slider(value: $fraction, in: 0...1).accessibilityLabel(mode.rawValue)
                        Text("After")
                    }.font(.caption)
                }
                HStack { left.metadata; Spacer(); right.metadata }
            }
        }.padding(8)
    }

    private func layer(_ frame: ImageComparison.Frame, scale: CGFloat, in size: CGSize) -> some View {
        // 每一层先与相同的棋盘格合成，避免新版已擦除的区域仍透出旧图。
        Image(decorative: frame.image, scale: 1).resizable()
            .frame(width: frame.displaySize.width * scale, height: frame.displaySize.height * scale)
            .frame(width: size.width, height: size.height)
            .background(TransparencyGrid()).compositingGroup()
    }

    private func sideBySide(_ left: ImageComparison.Side, _ right: ImageComparison.Side) -> some View {
        HStack(spacing: 0) {
            ImagePreviewPane(side: left, title: "Before")
            Divider()
            ImagePreviewPane(side: right, title: "After")
        }
    }
}

struct ImageSourceToggle: View {
    @Binding var showSource: Bool

    var body: some View {
        Button(showSource ? "Preview" : "Source") { showSource.toggle() }
            .controlSize(.mini).fixedSize()
            .help(showSource ? "Show image preview" : "Show SVG source")
    }
}

struct ImagePreviewPane: View {
    let side: ImageComparison.Side
    let title: String?

    var body: some View {
        VStack {
            if let title { Text(title).font(.caption).foregroundStyle(.secondary) }
            switch side {
            case .image(let frame):
                Image(decorative: frame.image, scale: 1).resizable().scaledToFit()
                    .background(TransparencyGrid())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                frame.metadata
            case .unavailable(let reason):
                Text(reason).font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).textSelection(.enabled)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.padding(6).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private extension ImageComparison.Frame {
    // 两版按原始尺寸对齐，同时保留 ImageIO 校正后的方向。
    var displaySize: CGSize {
        let scale = CGFloat(max(width, height)) / CGFloat(max(image.width, image.height))
        return CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
    }

    var metadata: some View {
        Text("\(width) × \(height) · \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))")
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
    }
}

private struct TransparencyGrid: View {
    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 12
            var squares = Path()
            for row in 0..<Int(ceil(size.height / step)) {
                let start = row.isMultiple(of: 2) ? 0 : step
                for x in stride(from: start, to: size.width, by: step * 2) {
                    squares.addRect(CGRect(x: x, y: CGFloat(row) * step, width: step, height: step))
                }
            }
            context.fill(squares, with: .color(Color(white: 0.72)))
        }.background(Color(white: 0.83))
    }
}
