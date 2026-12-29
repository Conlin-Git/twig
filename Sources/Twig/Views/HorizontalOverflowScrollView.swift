import SwiftUI

/// 横向溢出时，在视口底部悬浮一个常驻的原生滚动条。
struct HorizontalOverflowScrollView<Content: View>: View {
    let axes: Axis.Set
    let showsOverflow: Bool
    let content: () -> Content

    init(_ axes: Axis.Set, showsOverflow: Bool = true, @ViewBuilder content: @escaping () -> Content) {
        self.axes = axes
        self.showsOverflow = showsOverflow
        self.content = content
    }

    var body: some View {
        ScrollView(axes) {
            content()
                // 可以纵向滚动时在末尾留出滚动条的高度，最后一行滚到底也不会被挡住。
                .padding(.bottom, axes == [.horizontal, .vertical] ? OverflowScrollbar.height : 0)
                .background {
                    if showsOverflow && axes.contains(.horizontal) { HorizontalScrollbarAnchor() }
                }
        }
        .scrollIndicators(.never, axes: .horizontal)
    }
}

/// 常驻的横向滚动条：内容放得下时隐藏，溢出时贴在视口底部。
@MainActor
final class OverflowScrollbar: NSObject {
    let bar = NSScroller(frame: NSRect(x: 0, y: 0, width: 100, height: 10))
    static let height = NSScroller.scrollerWidth(for: .mini, scrollerStyle: .legacy)
    /// 视口左侧不随内容滚动的宽度（行号栏）。滚动条从那里开始，长度比例也计入它。
    var leading: CGFloat = 0
    private weak var scroll: NSScrollView?
    private weak var document: NSView?

    override init() {
        super.init()
        bar.scrollerStyle = .legacy
        bar.controlSize = .mini
        bar.target = self
        bar.action = #selector(scrollHorizontally)
    }

    /// host 默认为滚动视图自身。文档视图换新后再次调用会重新订阅它的尺寸变化。
    func attach(to next: NSScrollView?, in host: NSView? = nil) {
        if let next, next.scrollerStyle != .overlay { next.scrollerStyle = .overlay }
        guard scroll !== next || document !== next?.documentView else { refresh(); return }
        NotificationCenter.default.removeObserver(self)
        bar.removeFromSuperview()
        scroll = next
        document = next?.documentView
        guard let next else { return }
        let clip = next.contentView
        if let host { host.addSubview(bar) } else { next.addSubview(bar, positioned: .above, relativeTo: clip) }
        let center = NotificationCenter.default
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        center.addObserver(self, selector: #selector(refresh), name: NSView.boundsDidChangeNotification, object: clip)
        center.addObserver(self, selector: #selector(refresh), name: NSView.frameDidChangeNotification, object: clip)
        if let document {
            document.postsFrameChangedNotifications = true
            center.addObserver(self, selector: #selector(refresh), name: NSView.frameDidChangeNotification, object: document)
        }
        refresh()
    }

    @objc func refresh() {
        guard let scroll, let host = bar.superview else { return }
        let clip = scroll.contentView
        let frame = host.convert(clip.frame, from: scroll)
        let y = host.isFlipped ? frame.maxY - Self.height : frame.minY
        bar.frame = NSRect(x: frame.minX - leading, y: y, width: frame.width + leading, height: Self.height)
        let document = clip.documentRect
        let travel = document.width - clip.bounds.width
        bar.isHidden = travel < 1
        guard !bar.isHidden else { return }
        bar.isEnabled = true
        bar.knobProportion = (clip.bounds.width + leading) / (document.width + leading)
        bar.doubleValue = (clip.bounds.minX - document.minX) / travel
    }

    @objc private func scrollHorizontally() {
        guard let scroll else { return }
        let clip = scroll.contentView
        let document = clip.documentRect
        let maximum = document.maxX - clip.bounds.width
        var origin = clip.bounds.origin
        switch bar.hitPart {
        case .decrementPage: origin.x -= clip.bounds.width
        case .incrementPage: origin.x += clip.bounds.width
        case .decrementLine: origin.x -= scroll.horizontalLineScroll
        case .incrementLine: origin.x += scroll.horizontalLineScroll
        default: origin.x = document.minX + bar.doubleValue * (maximum - document.minX)
        }
        origin.x = min(maximum, max(document.minX, origin.x))
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
    }
}

private struct HorizontalScrollbarAnchor: NSViewRepresentable {
    final class Anchor: NSView {
        let scrollbar = OverflowScrollbar()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scrollbar.attach(to: window == nil ? nil : enclosingScrollView)
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        if view.window != nil { view.scrollbar.attach(to: view.enclosingScrollView) }
    }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.scrollbar.attach(to: nil) }
}
