import AppKit
import SwiftUI
import XCTest
import TwigCore
@testable import Twig

/// 离屏窗口和合成事件：不激活应用、不移动鼠标、不改用户的剪贴板。
@MainActor
class OffscreenUITestCase: XCTestCase {
    private(set) var windows: [NSWindow] = []
    private var quiet = false

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        quiet = AppDelegate.shared.quiet
        AppDelegate.shared.quiet = true
        Clipboard.board = NSPasteboard(name: .init("twig-tests-" + UUID().uuidString))
    }

    override func tearDown() async throws {
        for window in windows { window.orderOut(nil) }
        windows = []
        Clipboard.board.releaseGlobally()
        Clipboard.board = .general
        AppDelegate.shared.quiet = quiet
        try await super.tearDown()
    }

    var copied: String? { Clipboard.board.string(forType: .string) }

    func window(_ view: some View, width: CGFloat = 800, height: CGFloat = 500) async throws -> NSWindow {
        let window = NSPanel(contentRect: NSRect(x: -12000, y: -9000, width: width, height: height),
                             styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.placeQuietly()
        window.orderBack(nil)
        windows.append(window)
        try await settle(window)
        return window
    }

    func settle(_ window: NSWindow, _ milliseconds: Int = 60) async throws {
        for _ in 0..<2 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(milliseconds))
        }
    }

    func waitUntil(_ message: String = "", file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<250 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), message, file: file, line: line)
    }

    func descendants(_ view: NSView?) -> [NSView] { view.map { [$0] + $0.subviews.flatMap(descendants) } ?? [] }
    func all<T: NSView>(_ type: T.Type, in window: NSWindow) -> [T] { descendants(window.contentView?.superview).compactMap { $0 as? T } }

    func mouse(_ type: NSEvent.EventType, at point: NSPoint, in view: NSView, clicks: Int = 1, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: modifiers,
                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window?.windowNumber ?? 0,
                                         context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
    }

    func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow? = nil) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0, context: nil,
                                       characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    func arrow(_ key: Int, code: UInt16, in window: NSWindow) throws -> NSEvent {
        try self.key(String(UnicodeScalar(UInt16(key))!), code: code, modifiers: [.function, .numericPad], in: window)
    }

    /// SwiftUI 的默认按钮没有对应的 NSView，用回车的键盘等价来判断。
    func answersReturn(_ window: NSWindow) throws -> Bool {
        try XCTUnwrap(window.contentView).performKeyEquivalent(with: key("\r", code: 36, in: window))
    }

    // MARK: - 临时仓库

    private var folders: [URL] = []

    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("twig-ui-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    @discardableResult
    func git(_ arguments: [String], in directory: URL, allowed: Set<Int32> = [0]) async throws -> String {
        try await Git.run(arguments, in: directory, allowedStatus: allowed).text.trimmingCharacters(in: .newlines)
    }

    func repository(_ name: String? = nil) async throws -> URL {
        var url = try folder()
        if let name {
            url.appendPathComponent(name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try await git(["init", "-q", "-b", "main"], in: url)
        for (key, value) in [("user.name", "Twig"), ("user.email", "t@example.invalid"), ("commit.gpgsign", "false"),
                             ("tag.gpgsign", "false"), ("core.hooksPath", "/dev/null")] {
            try await git(["config", key, value], in: url)
        }
        return url
    }

    func write(_ text: String, to path: String, in directory: URL) throws {
        let url = directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func commit(_ message: String, in directory: URL) async throws {
        try await git(["add", "-A"], in: directory)
        try await git(["commit", "-qm", message, "--allow-empty"], in: directory)
    }

    func model(_ directory: URL) async throws -> RepositoryModel {
        let repo = RepositoryModel(info: try await RepositoryInfo.resolve(directory.path))
        await repo.refresh()
        return repo
    }
}
