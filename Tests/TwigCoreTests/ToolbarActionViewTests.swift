import AppKit
import XCTest
@testable import Twig

@MainActor
final class ToolbarActionViewTests: XCTestCase {
    private final class Actions: NSObject, NSToolbarItemValidation, NSMenuDelegate {
        var enabled = true
        var presses = 0
        var lastSender: NSToolbarItem?
        var menuOpens = 0

        @objc func receiveAction(_ sender: Any) { presses += 1; lastSender = sender as? NSToolbarItem }
        func validateToolbarItem(_ item: NSToolbarItem) -> Bool { enabled }
        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            menu.addItem(withTitle: "Live command", action: #selector(receiveAction(_:)), keyEquivalent: "").target = self
        }
        func menuWillOpen(_ menu: NSMenu) {
            menuOpens += 1
            DispatchQueue.main.async { menu.cancelTrackingWithoutAnimation() }
        }
    }

    func testRegularControlsForwardValidationAndOriginalSender() throws {
        _ = NSApplication.shared
        let actions = Actions()
        let source = NSToolbarItem(itemIdentifier: .init("fetch"))
        source.label = "Fetch"
        source.target = actions
        source.action = #selector(Actions.receiveAction(_:))
        let item = ToolbarActionView.toolbarItem(for: source)
        let view = try XCTUnwrap(item.view)
        let button = try XCTUnwrap(view.subviews.compactMap { $0 as? NSButton }.first)
        button.performClick(nil)
        XCTAssertEqual(actions.presses, 1)
        XCTAssertTrue(actions.lastSender === source)

        actions.enabled = false
        item.validate()
        XCTAssertFalse(button.isEnabled)
        XCTAssertFalse(item.isEnabled)
        XCTAssertFalse(try XCTUnwrap(item.menuFormRepresentation).isEnabled)
        button.performClick(nil)
        XCTAssertEqual(actions.presses, 1)
        actions.enabled = true
        item.validate()
        let overflow = try XCTUnwrap(item.menuFormRepresentation)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(overflow.action), to: overflow.target, from: overflow))
        XCTAssertEqual(actions.presses, 2)
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: 0, windowNumber: 0, context: nil, characters: "\r",
                                                   charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        button.keyDown(with: enter)
        XCTAssertEqual(actions.presses, 3)
    }

    func testDisabledFetchIconStaysLegibleAfterAppearanceAndAvailabilityChanges() async throws {
        _ = NSApplication.shared
        let actions = Actions()
        let source = NSToolbarItem(itemIdentifier: .fetch)
        source.label = "Fetch"
        source.image = ToolbarIcons.fetch
        source.target = actions
        source.action = #selector(Actions.receiveAction(_:))
        let item = ToolbarActionView.toolbarItem(for: source)
        let view = try XCTUnwrap(item.view)
        let window = NSWindow(contentRect: NSRect(x: -11000, y: -10000, width: 48, height: 42),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        window.placeQuietly()
        window.orderBack(nil)
        view.layoutSubtreeIfNeeded()
        let button = try XCTUnwrap(view.subviews.compactMap { $0 as? NSButton }.first)
        for name in [NSAppearance.Name.darkAqua, .aqua] {
            window.appearance = NSAppearance(named: name)
            actions.enabled = false
            item.validate()
            await Task.yield()
            window.displayIfNeeded()
            let glyph = try XCTUnwrap(view.subviews.first { !($0 is NSControl) })
            let rep = try XCTUnwrap(glyph.bitmapImageRepForCachingDisplay(in: glyph.bounds))
            glyph.effectiveAppearance.performAsCurrentDrawingAppearance {
                glyph.cacheDisplay(in: glyph.bounds, to: rep)
            }
            // Read the rendered bitmap in sRGB so the test is independent of the display profile.
            let bitmap = try XCTUnwrap(rep.cgImage)
            let width = bitmap.width, height = bitmap.height
            var rgba = [UInt8](repeating: 0, count: width * height * 4)
            let ink = try rgba.withUnsafeMutableBytes { bytes -> Int in
                let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: width, height: height,
                                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(bitmap, in: CGRect(x: 0, y: 0, width: width, height: height))
                return stride(from: 0, to: bytes.count, by: 4).filter { i in
                    bytes[i + 3] == 255 && (name == .darkAqua ? bytes[i] > 140 : bytes[i] < 123)
                }.count
            }
            XCTAssertGreaterThan(ink, 5, "Disabled Fetch icon is too faint in \(name)")
            XCTAssertFalse(button.isEnabled)
            actions.enabled = true
            item.validate()
            XCTAssertTrue(button.isEnabled)
        }
    }

    func testMenuOnlyAndSplitControlsOpenOriginalMenusAndTrackLabel() throws {
        _ = NSApplication.shared
        let actions = Actions()
        let window = NSWindow(contentRect: NSRect(x: -11000, y: -10000, width: 180, height: 60),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        for split in [false, true] {
            let source = NSMenuToolbarItem(itemIdentifier: .init(split ? "stash" : "home"))
            source.label = split ? "Stash" : "Home"
            if split { source.target = actions; source.action = #selector(Actions.receiveAction(_:)) }
            source.menu = NSMenu()
            source.menu.autoenablesItems = false
            source.menu.delegate = actions
            let item = ToolbarActionView.toolbarItem(for: source)
            let view = try XCTUnwrap(item.view)
            window.contentView = view
            window.placeQuietly()
            window.orderBack(nil)
            let buttons = view.subviews.compactMap { $0 as? NSButton }
            XCTAssertEqual(buttons.count, split ? 2 : 1)
            if split {
                buttons[0].performClick(nil)
                XCTAssertTrue(actions.lastSender === source)
            } else {
                source.label = "Studio"
                XCTAssertEqual(item.label, "Studio")
                XCTAssertEqual(buttons[0].accessibilityLabel(), "Studio")
            }
            let count = actions.menuOpens
            buttons.last?.performClick(nil)
            XCTAssertEqual(actions.menuOpens, count + 1)
            let menu = try XCTUnwrap(item.menuFormRepresentation?.submenu)
            menu.delegate?.menuNeedsUpdate?(menu)
            let live = try XCTUnwrap(menu.items.last)
            XCTAssertEqual(live.title, "Live command")
            let previous = actions.presses
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(live.action), to: live.target, from: live))
            XCTAssertEqual(actions.presses, previous + 1)
            if split {
                let first = try XCTUnwrap(menu.items.first)
                XCTAssertEqual(first.title, source.label)
                let previous = actions.presses
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(first.action), to: first.target, from: first))
                XCTAssertEqual(actions.presses, previous + 1)
            }
        }
    }

    func testBranchDisclosureStaysVisibleWhenSwitchingAppearance() throws {
        _ = NSApplication.shared
        let actions = Actions()
        let source = NSMenuToolbarItem(itemIdentifier: .branch)
        source.label = "Branch"
        source.target = actions
        source.action = #selector(Actions.receiveAction(_:))
        source.menu = NSMenu()
        source.menu.delegate = actions
        let item = ToolbarActionView.toolbarItem(for: source)
        let view = try XCTUnwrap(item.view)
        let window = NSWindow(contentRect: NSRect(x: -11000, y: -10000, width: 48, height: 42),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        window.placeQuietly()
        window.orderBack(nil)
        view.layoutSubtreeIfNeeded()
        let arrow = try XCTUnwrap(view.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "Branch menu" })
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: name)
            let bounds = arrow.bounds
            let rep = try XCTUnwrap(arrow.bitmapImageRepForCachingDisplay(in: bounds))
            arrow.cacheDisplay(in: bounds, to: rep)
            // Exclude the separator. Count opaque strokes that contrast with the toolbar background.
            var visiblePixels = 0
            for x in (rep.pixelsWide / 3)..<rep.pixelsWide {
                for y in 0..<rep.pixelsHigh {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          color.alphaComponent > 0.7 else { continue }
                    if name == .darkAqua ? color.greenComponent > 0.65 : color.greenComponent < 0.4 {
                        visiblePixels += 1
                    }
                }
            }
            XCTAssertGreaterThan(visiblePixels, 5, "Disclosure has no legible stroke in \(name)")
        }
        let center = NSPoint(x: arrow.bounds.midX, y: arrow.bounds.midY)
        let target = view.hitTest(arrow.convert(center, to: view.superview))
        XCTAssertTrue(target === arrow)
        arrow.performClick(nil)
        XCTAssertEqual(actions.menuOpens, 1)
        XCTAssertEqual(actions.presses, 0)
    }
}
