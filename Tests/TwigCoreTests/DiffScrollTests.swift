import AppKit
import SwiftUI
import XCTest
import TwigCore
@testable import Twig

@MainActor
final class DiffScrollTests: XCTestCase {
    func testLongLineCanScrollToEndWithOverlayScroller() async throws {
        try await checkLongLine(invisibles: false)
    }

    func testLongLineWithVisibleWhitespaceCanScrollToEnd() async throws {
        try await checkLongLine(invisibles: true)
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
        let scroll = try XCTUnwrap(nativeScrollView(in: host))
        let clip = scroll.contentView
        let end = max(0, clip.documentRect.width - clip.bounds.width)
        XCTAssertGreaterThan(end, size.width)
        let added = try XCTUnwrap(lines.first { $0.kind == .added })
        let renderedText = Text(invisibles ? added.visibleWhitespace : added.text)
            .font(.system(size: 12, design: .monospaced)).fixedSize()
        let renderedWidth = NSHostingView(rootView: renderedText).fittingSize.width
        let lineNumbersAndPadding: CGFloat = 2 * (3 * 6.5 + 8) + 27
        XCTAssertGreaterThanOrEqual(clip.documentRect.width - lineNumbersAndPadding, renderedWidth)
        XCTAssertTrue(scroll.hasHorizontalScroller)
        XCTAssertEqual(scroll.scrollerStyle, .overlay)
        XCTAssertTrue(scroll.autohidesScrollers)
        // 比较视口内行号和正文的实际渲染，避免只测到 NSClipView 的偏移量。
        let viewport = host.convert(clip.bounds, from: clip)
        let gutter = NSRect(x: viewport.minX, y: viewport.minY, width: 58, height: viewport.height)
        let code = NSRect(x: gutter.maxX + 12, y: viewport.minY, width: 100, height: viewport.height)
        func snapshot(_ rect: NSRect) throws -> Data {
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
            host.cacheDisplay(in: rect, to: rep)
            return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        }
        let originalGutter = try snapshot(gutter)
        let originalCode = try snapshot(code)
        clip.scroll(to: NSPoint(x: end, y: clip.bounds.minY))
        scroll.reflectScrolledClipView(clip)
        XCTAssertEqual(clip.bounds.minX, end, accuracy: 1)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(try snapshot(gutter), originalGutter)
        XCTAssertNotEqual(try snapshot(code), originalCode)
    }

    private func nativeScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let scroll = nativeScrollView(in: child) { return scroll }
        }
        return nil
    }
}
