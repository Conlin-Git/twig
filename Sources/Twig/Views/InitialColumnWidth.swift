import SwiftUI

/// 只设置分栏的初次布局，之后交给用户拖动。
struct InitialColumnWidth: NSViewRepresentable {
    enum Pane { case changes, history, graph }
    let pane: Pane
    init(_ pane: Pane) { self.pane = pane }

    final class Marker: NSView {
        var pane = Pane.changes
        private weak var configured: NSSplitView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in self?.configure() }
        }

        private func configure() {
            var ancestor = superview
            while let view = ancestor {
                if let split = view as? NSSplitView, split.isVertical == (pane != .graph) {
                    guard split !== configured, split.arrangedSubviews.count == 2,
                          split.autosaveName == nil, !split.bounds.isEmpty else { return }
                    configured = split
                    let position: CGFloat = switch pane {
                    case .history: 320
                    case .changes: min(310, max(220, split.bounds.width * 0.288))
                    case .graph: split.bounds.height * 0.457
                    }
                    split.setPosition(position.rounded(), ofDividerAt: 0)
                    return
                }
                ancestor = view.superview
            }
        }
    }
    func makeNSView(context: Context) -> Marker {
        let marker = Marker()
        marker.pane = pane
        return marker
    }
    func updateNSView(_ nsView: Marker, context: Context) {}
}
