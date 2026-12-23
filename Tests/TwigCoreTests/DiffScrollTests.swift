import AppKit
import SwiftUI
import XCTest
import TwigCore
@testable import Twig

@MainActor
final class DiffScrollTests: XCTestCase {
    func testLongLineCanScrollToEndWithPersistentScroller() async throws {
        try await checkLongLine(invisibles: false)
    }

    func testLongLineWithVisibleWhitespaceCanScrollToEnd() async throws {
        try await checkLongLine(invisibles: true)
    }

    func testScrollbarFollowsViewportWidth() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 120),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: HorizontalOverflowScrollView(.horizontal) {
            Text("Repository").frame(width: 480, height: 24)
        })
        window.contentView = host
        func layout(width: CGFloat) async throws {
            window.setContentSize(NSSize(width: width, height: 120))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
        }
        try await layout(width: 360)
        let scroll = try XCTUnwrap(nativeScrollView(in: host))
        let bar = try XCTUnwrap(scroll.subviews.compactMap { $0 as? NSScroller }.first { $0 !== scroll.verticalScroller && $0 !== scroll.horizontalScroller })
        XCTAssertFalse(bar.isHidden)
        try await layout(width: 680)
        XCTAssertTrue(bar.isHidden)
        try await layout(width: 280)
        XCTAssertFalse(bar.isHidden)
        XCTAssertEqual(bar.frame.width, scroll.contentView.frame.width, accuracy: 1)
    }

    private func checkLongLine(invisibles: Bool) async throws {
        _ = NSApplication.shared
        let size = NSSize(width: 360, height: 200)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        let suite = "twig-diff-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "Twig.diff.wrapLines")
        defaults.set(false, forKey: "Twig.diff.split")
        defaults.set(invisibles, forKey: "Twig.diff.invisibles")
        let lines = DiffParser.parse("@@ -1 +972 @@\n+" + String(repeating: "\t长行 ab", count: 100) + "行尾\r\n")
        let host = NSHostingView(rootView: DiffView(lines: lines, source: nil).defaultAppStorage(defaults))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // 等 SwiftUI 挂载原生滚动视图，无需显示或激活窗口。
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        let pane = try XCTUnwrap(codePane(in: host))
        let scroll = pane.scroll, clip = scroll.contentView
        let end = max(0, clip.documentRect.width - clip.bounds.width)
        XCTAssertGreaterThan(end, size.width)
        let added = try XCTUnwrap(lines.first { $0.kind == .added })
        // 空白标记画在原有空白的位置上，不改变宽度。
        let renderedText = Text(added.text)
            .font(.system(size: 12, design: .monospaced)).fixedSize()
        let renderedWidth = NSHostingView(rootView: renderedText).fittingSize.width
        let padding: CGFloat = 20
        XCTAssertGreaterThanOrEqual(clip.documentRect.width - padding, renderedWidth)
        let layout = try XCTUnwrap(pane.text.layoutManager), container = try XCTUnwrap(pane.text.textContainer)
        layout.ensureLayout(for: container)
        XCTAssertLessThanOrEqual(layout.usedRect(for: container).width, clip.documentRect.width - padding + 1)
        let bar = pane.scrollbar.bar
        XCTAssertEqual(bar.scrollerStyle, .legacy)
        XCTAssertTrue(!scroll.hasHorizontalScroller || scroll.horizontalScroller?.isHidden == true)
        XCTAssertEqual(bar.frame.maxY, pane.bounds.maxY, accuracy: 1)
        XCTAssertFalse(bar.isHidden)
        XCTAssertTrue(bar.isEnabled)
        // 滚动条横跨行号栏和正文。
        XCTAssertEqual(bar.frame.width, pane.bounds.width, accuracy: 1)
        XCTAssertGreaterThan(bar.knobProportion, 0)
        XCTAssertLessThan(bar.knobProportion, 1)
        let knob = bar.rect(for: .knob)
        let point = bar.convert(NSPoint(x: knob.midX, y: knob.midY), to: host.superview)
        XCTAssertTrue(host.hitTest(point) === bar)
        // 比较视口内行号和正文的实际渲染，避免只测到 NSClipView 的偏移量。
        let viewport = host.convert(pane.bounds, from: pane)
        let gutter = NSRect(x: viewport.minX, y: viewport.minY, width: 58, height: viewport.height)
        let code = NSRect(x: gutter.maxX + 12, y: viewport.minY, width: 100, height: viewport.height)
        func snapshot(_ rect: NSRect) throws -> Data {
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
            host.cacheDisplay(in: rect, to: rep)
            return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        }
        let originalGutter = try snapshot(gutter)
        let originalCode = try snapshot(code)
        let start = bar.convert(NSPoint(x: knob.midX, y: knob.midY), to: nil)
        let finish = bar.convert(NSPoint(x: bar.bounds.maxX, y: knob.midY), to: nil)
        func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        // 只向离屏测试窗口投递事件，经过 NSScroller 自身的滑块拖动处理。
        NSApp.postEvent(try mouseEvent(.leftMouseUp, at: finish), atStart: true)
        NSApp.postEvent(try mouseEvent(.leftMouseDragged, at: finish), atStart: true)
        bar.mouseDown(with: try mouseEvent(.leftMouseDown, at: start))
        XCTAssertEqual(clip.bounds.minX, end, accuracy: 1)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(try snapshot(gutter), originalGutter)
        XCTAssertNotEqual(try snapshot(code), originalCode)
    }

    private func codePane(in view: NSView) -> CodePane? {
        if let pane = view as? CodePane { return pane }
        return view.subviews.lazy.compactMap { self.codePane(in: $0) }.first
    }

    private func nativeScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let scroll = nativeScrollView(in: child) { return scroll }
        }
        return nil
    }
}
