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
                } else if let frame = pair.after ?? pair.before {
                    image(frame, title: pair.before == nil ? "Added" : "Deleted")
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
                HStack(spacing: 0) {
                    image(left, title: "Before")
                    Divider()
                    image(right, title: "After")
                }
            } else {
                GeometryReader { proxy in
                    let width = proxy.size.width, height = proxy.size.height
                    let position = width * fraction
                    let scale = min(width / CGFloat(max(left.image.width, right.image.width)),
                                    height / CGFloat(max(left.image.height, right.image.height)))
                    ZStack {
                        layer(left, scale: scale)
                        if highlight {
                            layer(right, scale: scale).blendMode(.difference)
                        } else if mode == .onion {
                            layer(right, scale: scale).opacity(fraction)
                        } else {
                            layer(right, scale: scale)
                                .frame(width: width, height: height)
                                .mask(alignment: .trailing) { Rectangle().frame(width: width - position) }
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
                HStack { metadata(left); Spacer(); metadata(right) }
            }
        }.padding(8)
    }

    private func layer(_ frame: ImageComparison.Frame, scale: CGFloat) -> some View {
        Image(decorative: frame.image, scale: 1).resizable()
            .frame(width: CGFloat(frame.image.width) * scale, height: CGFloat(frame.image.height) * scale)
    }

    private func image(_ frame: ImageComparison.Frame, title: String) -> some View {
        VStack {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Image(decorative: frame.image, scale: 1).resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            metadata(frame)
        }.padding(6).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func metadata(_ frame: ImageComparison.Frame) -> some View {
        Text("\(frame.width) × \(frame.height) · \(ByteCountFormatter.string(fromByteCount: Int64(frame.bytes), countStyle: .file))")
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
    }
}
