import AppKit
import SwiftUI
import XCTest
@testable import TwigCore
@testable import Twig

@MainActor
final class DiffTextTests: OffscreenUITestCase {
    nonisolated private static let sample = """
    @@ -1,6 +1,7 @@ func demo()
     \tif ready {
    -\t\tlet old = 1
    +\t\tlet new  = 2

    +
     \t}
     let tail = true\r
    @@ -40,2 +41,3 @@
     context forty
    +added end
     context last

    """.replacingOccurrences(of: "\n\n+\n", with: "\n \n+\n")

    private func open(_ text: String = sample, split: Bool = false, wrap: Bool = false, invisibles: Bool = false, source: FileDiffSource? = nil,
                      width: CGFloat = 640, height: CGFloat = 320) async throws -> (window: NSWindow, area: DiffAreaView) {
        let suite = "twig-diff-text-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        defaults.set(split, forKey: "Twig.diff.split")
        defaults.set(wrap, forKey: "Twig.diff.wrapLines")
        defaults.set(invisibles, forKey: "Twig.diff.invisibles")
        let source = source ?? FileDiffSource(FileChange(path: "a.swift", kind: .modified, staged: false), scope: .changes,
                                              in: FileManager.default.temporaryDirectory)
        let view = DiffView(lines: DiffParser.parse(text), source: source, transferHunk: { _, _, _ in }, discardHunk: { _, _, _ in })
        let window = try await window(view.defaultAppStorage(defaults), width: width, height: height)
        return (window, try XCTUnwrap(all(DiffAreaView.self, in: window).first))
    }

    private func gutter(_ pane: CodePane) throws -> DiffGutter { try XCTUnwrap(pane.gutter as? DiffGutter) }

    private func click(_ gutter: DiffGutter, row: Int, x: CGFloat = 10, _ type: NSEvent.EventType = .leftMouseDown,
                       modifiers: NSEvent.ModifierFlags = []) throws {
        let y = gutter.convert(NSPoint(x: 0, y: CGFloat(row) * 17 + 8), from: gutter.pane?.text).y
        let event = try mouse(type, at: NSPoint(x: x, y: y), in: gutter, modifiers: modifiers)
        switch type {
        case .leftMouseDown: gutter.mouseDown(with: event)
        case .leftMouseDragged: gutter.mouseDragged(with: event)
        default: gutter.mouseUp(with: event)
        }
    }

    func testCopyKeepsSourceTextOnly() async throws {
        for invisibles in [false, true] {
            let (_, area) = try await open(invisibles: invisibles)
            let text = area.panes[0].text
            XCTAssertFalse(text.string.contains("·") || text.string.contains("→") || text.string.contains("␍"))
            text.selectAll(nil)
            text.copy(nil)
            XCTAssertEqual(copied, "\tif ready {\n\t\tlet old = 1\n\t\tlet new  = 2\n\n\n\t}\nlet tail = true\ncontext forty\nadded end\ncontext last")
            // 从第二行中间选到第三行中间。
            let string = text.string as NSString
            let from = string.range(of: "old").location, to = string.range(of: "new").upperBound
            text.setSelectedRange(NSRange(location: from, length: to - from))
            text.copy(nil)
            XCTAssertEqual(copied, "old = 1\n\t\tlet new")
            // 只选中标题时复制标题。
            text.setSelectedRange(string.range(of: "func demo()"))
            text.copy(nil)
            XCTAssertEqual(copied, "func demo()")
        }
    }

    func testSyntaxPreservesUTF16OffsetsAndHunkHeaders() async throws {
        let (_, area) = try await open("@@ -1 +1 @@\n-let a = 1\n+let a = \"中文🚢\" // next\n")
        let storage = try XCTUnwrap(area.panes.first?.text.textStorage)
        let text = storage.string as NSString
        func color(_ token: String) throws -> NSColor {
            let range = text.range(of: token)
            guard range.location != NSNotFound else { XCTFail("Missing token: \(token)"); return .clear }
            return try XCTUnwrap(storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor)
        }
        XCTAssertTrue(storage.string.contains("let a = \"中文🚢\" // next"))
        XCTAssertEqual(try color("@@"), NSColor.secondaryLabelColor)
        XCTAssertEqual(try color("// next"), NSColor.secondaryLabelColor)
        XCTAssertNotEqual(try color("let"), NSColor.labelColor)
        XCTAssertNotEqual(try color("中文"), try color("let"))
    }

    func testLineBreakingCharactersStayInTheirRow() async throws {
        let (_, area) = try await open("@@ -1 +1,3 @@\n+a\u{0C}b\r c\u{2028}d\n+next\n+last\n")
        let text = area.panes[0].text
        let layout = try XCTUnwrap(text.layoutManager), container = try XCTUnwrap(text.textContainer)
        layout.ensureLayout(for: container)
        XCTAssertEqual(layout.usedRect(for: container).height, 4 * 17)
        XCTAssertEqual(text.source(in: NSRange(location: 0, length: (text.string as NSString).length)), "a\u{0C}b\r c\u{2028}d\nnext\nlast")
    }

    func testCheckedLinesCopyShiftRangeAndDrag() async throws {
        let (window, area) = try await open()
        let pane = area.panes[0], gutter = try gutter(pane)
        XCTAssertFalse(pane.text.validateUserInterfaceItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "")))
        try click(gutter, row: 2)
        try click(gutter, row: 2, .leftMouseUp)
        try await settle(window)
        XCTAssertEqual(gutter.selection, [2])
        XCTAssertTrue(window.firstResponder === pane.text)
        pane.text.copy(nil)
        XCTAssertEqual(copied, "\t\tlet old = 1")
        // Shift+单击勾选到最后一处新增；上下文和标题行不参与。
        try click(gutter, row: 10, modifiers: .shift)
        try await settle(window)
        XCTAssertEqual(gutter.selection, [2, 3, 5, 10])
        pane.text.copy(nil)
        XCTAssertEqual(copied, "\t\tlet old = 1\n\t\tlet new  = 2\n\nadded end")
        // 从已勾选的行开始拖动是取消勾选，拖回来恢复。
        try click(gutter, row: 3)
        try click(gutter, row: 5, x: 30, .leftMouseDragged)
        try await settle(window)
        XCTAssertEqual(gutter.selection, [2, 10])
        try click(gutter, row: 3, x: 30, .leftMouseDragged)
        try click(gutter, row: 3, .leftMouseUp)
        try await settle(window)
        XCTAssertEqual(gutter.selection, [2, 5, 10])
    }

    func testGutterStaysPutAndClicksHitTheRightRowAfterHorizontalScroll() async throws {
        let long = String(repeating: "long ", count: 200)
        let body = (1...60).map { "+line \($0) \(long)" }.joined(separator: "\n")
        let (window, area) = try await open("@@ -0,0 +1,60 @@\n" + body + "\n")
        let pane = area.panes[0], gutter = try gutter(pane), clip = pane.scroll.contentView
        clip.scroll(to: NSPoint(x: 900, y: 17 * 20))
        pane.scroll.reflectScrolledClipView(clip)
        try await settle(window)
        XCTAssertEqual(clip.bounds.minX, 900)
        XCTAssertEqual(gutter.frame.minX, 0)
        XCTAssertEqual(gutter.visibleRows().first?.row, 20)
        XCTAssertEqual(gutter.visibleRows().first?.rect.minY, 0)
        try click(gutter, row: 25)
        try await settle(window)
        XCTAssertEqual(gutter.selection, [25])
        // Stage Hunk 按钮随行移动，横向滚动时留在原位。
        pane.scroll(toY: 0)
        try await settle(window)
        let button = try XCTUnwrap(descendants(area).first { String(describing: Swift.type(of: $0)).contains("NSHostingView<HunkButton>") })
        XCTAssertEqual(button.convert(NSPoint.zero, to: area).x, gutter.width + 4, accuracy: 0.5)
    }

    func testSideBySidePanesSyncVerticallyAndScrollHorizontallyApart() async throws {
        let long = String(repeating: "wide ", count: 120)
        var body = ""
        for i in 1...50 { body += "-before \(i) \(long)\n+after \(i) \(long)\n" }
        let (window, area) = try await open("@@ -1,50 +1,50 @@\n" + body, split: true)
        XCTAssertEqual(area.panes.count, 2)
        let before = area.panes[0], after = area.panes[1]
        XCTAssertEqual(before.text.rows.count, after.text.rows.count)
        XCTAssertEqual(before.frame.width, after.frame.width)
        after.scroll(toY: 300)
        XCTAssertEqual(before.scroll.contentView.bounds.minY, 300)
        before.scroll(toY: 120)
        XCTAssertEqual(after.scroll.contentView.bounds.minY, 120)
        let clip = after.scroll.contentView
        clip.scroll(to: NSPoint(x: 400, y: clip.bounds.minY))
        try await settle(window)
        XCTAssertEqual(clip.bounds.minX, 400)
        XCTAssertEqual(before.scroll.contentView.bounds.minX, 0)
        XCTAssertFalse(before.scrollbar.bar.isHidden)
        XCTAssertFalse(after.scrollbar.bar.isHidden)
        before.text.selectAll(nil)
        before.text.copy(nil)
        XCTAssertTrue(try XCTUnwrap(copied).hasPrefix("before 1 "))
        XCTAssertFalse(try XCTUnwrap(copied).contains("after"))
        // 一侧打开查找栏，另一侧让出同样的高度，行仍然对齐。
        func top(_ pane: CodePane) -> CGFloat { area.convert(pane.text.rect(ofRow: 20), from: pane.text).minY }
        window.makeFirstResponder(after.text)
        let find = NSMenuItem()
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        after.text.performTextFinderAction(find)
        try await settle(window)
        XCTAssertTrue(after.scroll.isFindBarVisible)
        XCTAssertGreaterThan(after.visibleFrame.minY, 10)
        XCTAssertEqual(top(before), top(after), accuracy: 0.5)
        after.scroll(toY: -100)
        XCTAssertEqual(top(before), top(after), accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(area.convert(after.text.rect(ofRow: 0), from: after.text).minY, after.visibleFrame.minY - 0.5)
        before.scroll(toY: 200)
        XCTAssertEqual(top(before), top(after), accuracy: 0.5)
        find.tag = NSTextFinder.Action.hideFindInterface.rawValue
        after.text.performTextFinderAction(find)
        try await settle(window)
        XCTAssertEqual(after.visibleFrame.minY, 0)
        before.scroll(toY: -100)
        XCTAssertEqual(before.scroll.contentView.bounds.minY, 0)
        XCTAssertEqual(top(before), top(after), accuracy: 0.5)
    }

    func testWrappedSideBySideRowsStayAligned() async throws {
        let long = String(repeating: "several words ", count: 20)
        let (_, area) = try await open("@@ -1,4 +1,4 @@\n one\n-short\n+\(long)\n two\n-\(long)\n+short\n three\n", split: true, wrap: true)
        let before = area.panes[0].text, after = area.panes[1].text
        XCTAssertGreaterThan(before.rect(ofRow: 2).height, 40)
        for row in before.rows.indices {
            XCTAssertEqual(before.rect(ofRow: row).minY, after.rect(ofRow: row).minY, accuracy: 0.01, "row \(row)")
        }
        XCTAssertEqual(before.row(atY: before.rect(ofRow: 4).midY), 4)
        XCTAssertEqual(area.panes[0].scroll.contentView.bounds.minY, 0)
    }

    func testFindUsesTheVisibleDiffAndFollowsMatches() async throws {
        let body = (1...80).map { " row \($0)" + ($0 == 70 ? " needle" : "") }.joined(separator: "\n")
        let (window, area) = try await open("@@ -1,80 +1,80 @@\n" + body + "\n")
        let text = area.panes[0].text
        XCTAssertTrue(CodeFinder.target(in: window) === text)
        XCTAssertTrue(text.usesFindBar)
        let item = NSMenuItem(title: "", action: #selector(NSTextView.performTextFinderAction(_:)), keyEquivalent: "")
        text.setSelectedRange((text.string as NSString).range(of: "needle"))
        item.tag = NSTextFinder.Action.setSearchString.rawValue
        XCTAssertTrue(text.validateUserInterfaceItem(item))
        text.setSelectedRange(NSRange(location: 0, length: 0))
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        text.performTextFinderAction(item)
        try await settle(window)
        XCTAssertTrue(area.panes[0].scroll.isFindBarVisible)
        // 查找栏打开后，第一行仍完整显示在它下方，行号栏与正文对齐。
        XCTAssertEqual(area.panes[0].gutter.frame.minY, area.panes[0].visibleFrame.minY)
        XCTAssertEqual(area.convert(text.rect(ofRow: 0), from: text).minY, area.panes[0].visibleFrame.minY, accuracy: 0.5)
        item.tag = NSTextFinder.Action.showReplaceInterface.rawValue
        XCTAssertFalse(text.validateUserInterfaceItem(item))
    }

    func testNavigatorPublishesOnlyWhenCrossingHunks() async throws {
        var body = ""
        for hunk in 0..<3 { body += "@@ -\(hunk * 100 + 1),40 +\(hunk * 100 + 1),40 @@\n" + (1...40).map { " c\($0)\n" }.joined() }
        let navigator = DiffNavigator()
        let area = DiffTextArea(lines: DiffParser.parse(body), split: false, wrap: false, invisibles: false, navigator: navigator, staging: nil,
                                limitation: nil, actions: nil, onSpace: nil)
        let window = try await window(area, width: 500, height: 300)
        let pane = try XCTUnwrap(all(CodePane.self, in: window).first)
        XCTAssertEqual(navigator.targets, .init(previous: nil, next: 41))
        var updates = 0
        let observation = navigator.objectWillChange.sink { updates += 1 }
        defer { observation.cancel() }
        for y in stride(from: 0, to: 600, by: 10) { pane.scroll(toY: CGFloat(y)) }
        XCTAssertEqual(updates, 1, "First row leaves the top once")
        XCTAssertEqual(navigator.targets, .init(previous: 0, next: 41))
        navigator.go(to: 41)
        XCTAssertEqual(pane.topRow, 41)
        XCTAssertEqual(navigator.targets, .init(previous: 0, next: 82))
        // 最后一块贴不到顶部，但仍以它为当前位置。
        navigator.go(to: 82)
        XCTAssertEqual(navigator.targets, .init(previous: 41, next: nil))
        pane.scroll(toY: 0)
        XCTAssertEqual(navigator.targets, .init(previous: nil, next: 41))
    }

    func testContextMenuScopesAndLimitation() async throws {
        let (window, area) = try await open()
        let pane = area.panes[0]
        func titles(_ row: Int) -> [String] { pane.text.menu(atRow: row)?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? [] }
        XCTAssertEqual(titles(2), ["Copy", "History for Selected Lines…", "Copy as Patch", "Discard Changes…"])
        XCTAssertEqual(titles(1), ["Copy", "History for Selected Lines…"])
        XCTAssertEqual(titles(0), ["Copy", "History for Selected Lines…", "Copy as Patch", "Discard Changes…"])
        XCTAssertNil(pane.text.menu(atRow: nil))
        (pane.text.menu(atRow: 1)?.items.first as? MenuAction)?.run()
        XCTAssertEqual(copied, "\tif ready {")
        let string = pane.text.string as NSString
        pane.text.setSelectedRange(NSRange(location: string.range(of: "\tif").location, length: string.range(of: "new").upperBound - string.range(of: "\tif").location))
        // 选区里含有改动时，上下文行上的菜单也能对选中的改动操作。
        XCTAssertEqual(titles(1), ["Copy", "History for Selected Lines…", "Copy as Patch", "Discard Changes…"])
        XCTAssertNil(pane.text.textStorage?.attribute(.toolTip, at: 0, effectiveRange: nil))
        _ = window
        let renamed = FileDiffSource(FileChange(path: "b", oldPath: "a", kind: .renamed, staged: false), scope: .changes, in: FileManager.default.temporaryDirectory)
        let limited = try await open(source: renamed).area.panes[0]
        XCTAssertNotNil(limited.text.textStorage?.attribute(.toolTip, at: 0, effectiveRange: nil))
        // 短文件的双行号栏与 Fork 一样为 48 pt，可操作的文件另留 20 pt 勾选区。
        XCTAssertEqual(limited.gutter.width, 48)
        XCTAssertEqual(pane.gutter.width - limited.gutter.width, 20)
        let long = try await open("@@ -10001 +10001 @@\n-old\n+new\n")
        XCTAssertEqual(long.area.panes[0].gutter.width, 68 + 3 * 6.5 * 2)
    }

    func testCopyAsPatchFromTextSelection() async throws {
        let directory = try await repository()
        try write((1...12).map { "line \($0)\n" }.joined(), to: "a.txt", in: directory)
        try await commit("base", in: directory)
        try write((1...12).map { [3, 5, 9].contains($0) ? "changed \($0)\n" : "line \($0)\n" }.joined(), to: "a.txt", in: directory)
        let source = FileDiffSource(FileChange(path: "a.txt", kind: .modified, staged: false), scope: .changes, in: directory)
        let lines = try await source.preview()
        let window = try await window(DiffView(lines: lines, source: source, discardHunk: { _, _, _ in }), width: 600, height: 400)
        let pane = try XCTUnwrap(all(CodePane.self, in: window).first)
        let string = pane.text.string as NSString
        let from = string.range(of: "line 3").location, to = string.range(of: "changed 5").upperBound
        pane.text.setSelectedRange(NSRange(location: from, length: to - from))
        let row = try XCTUnwrap(pane.text.selectedRows.first)
        let item = pane.text.menu(atRow: row)?.items.first { $0.title == "Copy as Patch" } as? MenuAction
        try XCTUnwrap(item).run()
        try await waitUntil { copied?.contains("+changed 5") == true }
        let patch = try XCTUnwrap(copied)
        XCTAssertTrue(patch.contains("+changed 3"))
        XCTAssertFalse(patch.contains("+changed 9"))
        try await Git.run(["apply", "--cached", "--check", "-"], in: directory, input: patch)
    }

    func testSpaceClosesQuickLookFromTheCodeArea() async throws {
        var closed = 0
        let source = FileDiffSource(FileChange(path: "a", kind: .modified, staged: false), scope: .changes, in: FileManager.default.temporaryDirectory)
        let window = try await window(DiffView(lines: DiffParser.parse(Self.sample), source: source, forceSplit: true, onSpace: { closed += 1 }))
        let text = try XCTUnwrap(all(CodeTextView.self, in: window).first)
        window.makeFirstResponder(text)
        text.keyDown(with: try key(" ", code: 49, in: window))
        XCTAssertEqual(closed, 1)
    }

    func testStageHunkButtonAndPaneLifetime() async throws {
        var staged: [WorkingPatch] = []
        let source = FileDiffSource(FileChange(path: "a", kind: .modified, staged: false), scope: .changes, in: FileManager.default.temporaryDirectory)
        weak var pane: CodePane?, area: DiffAreaView?
        do {
            let window = try await window(DiffView(lines: DiffParser.parse(Self.sample), source: source, transferHunk: { _, patch, _ in staged.append(patch) }))
            area = all(DiffAreaView.self, in: window).first
            pane = area?.panes.first
            let button = try XCTUnwrap(descendants(area).first { String(describing: Swift.type(of: $0)).contains("NSHostingView<HunkButton>") })
            let center = NSPoint(x: button.bounds.midX, y: button.bounds.midY)
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try mouse(type, at: center, in: button))
                try await Task.sleep(for: .milliseconds(60))
            }
            try await waitUntil("The button stages its hunk") { staged.count == 1 }
            window.contentView = nil
        }
        try await waitUntil("Text stack and gutter are released with the diff") { pane == nil && area == nil }
    }

    func testPathHeadersOfferCopyPath() async throws {
        let file = FileChange(path: "Sources/App/File.swift", kind: .modified, staged: false)
        let window = try await window(DiffHeader(file: file, directory: URL(fileURLWithPath: "/tmp/repo")), width: 500, height: 30)
        let target = try XCTUnwrap(all(PathMenuTarget.Target.self, in: window).first)
        XCTAssertGreaterThan(target.bounds.width, 480, "The whole header answers a right click")
        XCTAssertNil(target.hitTest(NSPoint(x: 10, y: 10)), "Other events still reach the selectable text")
        let menu = try XCTUnwrap(target.menu(for: try mouse(.rightMouseDown, at: .zero, in: target)))
        for (title, expected) in [("Copy Path", "Sources/App/File.swift"), ("Copy Full Path", "/tmp/repo/Sources/App/File.swift")] {
            (menu.item(withTitle: title) as? MenuAction)?.run()
            XCTAssertEqual(copied, expected)
        }
    }

    func testHighlightMapsBackToTabs() {
        let lines = DiffParser.parse("@@ -1 +1 @@\n-\tlet 名字 = 1\n+\tlet 名称 = 1\n")
        let removed = lines[1]
        XCTAssertEqual(removed.text, "    let 名字 = 1")
        XCTAssertEqual(removed.sourceText, "\tlet 名字 = 1")
        let range = removed.sourceHighlight
        XCTAssertEqual(range.map { (removed.sourceText as NSString).substring(with: $0) }, "字")
    }
}
