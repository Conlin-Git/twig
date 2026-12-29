import AppKit
import SwiftUI
import XCTest
import TwigCore
@testable import Twig

@MainActor
final class WorkspaceInteractionTests: XCTestCase {
    private func window(for view: some View, width: CGFloat) -> NSPanel {
        _ = NSApplication.shared
        let window = NSPanel(contentRect: NSRect(x: -10000, y: -10000, width: width, height: 420),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view)
        window.placeQuietly()
        window.orderBack(nil)
        return window
    }

    private func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private func git(_ args: [String], in directory: URL) async throws -> String {
        try await Git.run(["-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                           "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + args, in: directory)
            .text.trimmingCharacters(in: .newlines)
    }

    func testBranchRowsUseTheClickedBranchForDoubleClick() async throws {
        _ = NSApplication.shared
        let quiet = AppDelegate.shared.quiet
        AppDelegate.shared.quiet = true
        defer { AppDelegate.shared.quiet = quiet }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let linked = directory.appendingPathExtension("linked")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: linked)
        }
        _ = try await git(["init", "-q", "-b", "main"], in: directory)
        _ = try await git(["commit", "-qm", "base", "--allow-empty"], in: directory)
        _ = try await git(["branch", "topic"], in: directory)
        _ = try await git(["remote", "add", "origin", "."], in: directory)
        _ = try await git(["update-ref", "refs/remotes/origin/topic", "HEAD"], in: directory)
        _ = try await git(["branch", "--track", "tracked", "refs/remotes/origin/topic"], in: directory)
        _ = try await git(["update-ref", "refs/remotes/origin/new", "HEAD"], in: directory)
        _ = try await git(["branch", "origin/new"], in: directory)
        _ = try await git(["worktree", "add", "-qb", "linked", linked.path], in: directory)

        let repo = RepositoryModel(info: try await RepositoryInfo.resolve(directory.path))
        await repo.refresh()
        let controller = WorkspaceWindowController.make()
        defer { controller.close() }
        controller.workspace.attach(repo)
        let window = try XCTUnwrap(controller.window)
        window.placeQuietly()
        window.orderBack(nil)
        let host = try XCTUnwrap(window.contentView)
        func click(_ ref: String, count: Int) throws {
            host.layoutSubtreeIfNeeded()
            let target = try XCTUnwrap(descendants(of: host).first { $0.identifier?.rawValue == ref })
            let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
            let hit = host.hitTest(host.superview?.convert(point, from: nil) ?? point)
            XCTAssertTrue(hit === target)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: window.windowNumber, context: nil,
                                                       eventNumber: 0, clickCount: count, pressure: 1))
            hit?.mouseDown(with: event)
        }
        func waitForCheckout(_ branch: String) async throws {
            for _ in 0..<100 where repo.headBranch != branch || repo.isBusy {
                try await Task.sleep(for: .milliseconds(20))
            }
            let current = try await git(["symbolic-ref", "--short", "HEAD"], in: directory)
            XCTAssertEqual(current, branch)
            XCTAssertEqual(repo.headBranch, branch)
        }

        try await Task.sleep(for: .milliseconds(100))
        try click("refs/heads/topic", count: 1)
        XCTAssertEqual(repo.sidebarSelection, "refs/heads/topic")
        XCTAssertEqual(repo.section, .commits)
        XCTAssertEqual(repo.headBranch, "main")

        // The selected local branch is topic. A double-click on the remote branch
        // of the same short name must switch to its actual tracking branch.
        XCTAssertFalse(repo.expandedNodes.contains("R:origin"))
        repo.expandedNodes.insert("R:origin")
        try await Task.sleep(for: .milliseconds(100))
        try click("refs/remotes/origin/topic", count: 2)
        try await waitForCheckout("tracked")
        try click("refs/heads/topic", count: 2)
        try await waitForCheckout("topic")

        repo.branchFilter = "origin/new"
        try await Task.sleep(for: .milliseconds(100))
        try click("refs/remotes/origin/new", count: 2)
        for _ in 0..<100 where repo.sheet == nil { try await Task.sleep(for: .milliseconds(20)) }
        guard case .checkoutRemote(let ref) = repo.sheet else { return XCTFail("Expected the remote checkout dialog") }
        XCTAssertEqual(ref.fullName, "refs/remotes/origin/new")
        repo.sheet = nil
        await repo.checkoutRemote(ref, as: "from-remote")
        try await waitForCheckout("from-remote")
        let upstream = try await git(["rev-parse", "--symbolic-full-name", "@{upstream}"], in: directory)
        XCTAssertEqual(upstream, "refs/remotes/origin/new")

        repo.branchFilter = ""
        try await Task.sleep(for: .milliseconds(100))
        try click("refs/heads/linked", count: 2)
        for _ in 0..<100 where controller.workspace.selected === repo {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(controller.workspace.selected?.directory.resolvingSymlinksInPath(), linked.resolvingSymlinksInPath())
        XCTAssertEqual(repo.headBranch, "from-remote")
    }

    func testNewTabButtonIsFullyInsideTheTabBarWithOverflow() async throws {
        let workspace = WorkspaceModel()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var infos = [RepositoryInfo]()
        for number in 0..<5 {
            let folder = root.appendingPathComponent("long-repository-name-\(number)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            _ = try await git(["init", "-q"], in: folder)
            infos.append(try await RepositoryInfo.resolve(folder.path))
        }
        workspace.add(infos)
        var opened = 0
        let window = window(for: TabBarView(workspace: workspace) { opened += 1 }, width: 320)
        defer { window.orderOut(nil) }
        let host = try XCTUnwrap(window.contentView)
        for width: CGFloat in [320, 1100] {
            window.setContentSize(NSSize(width: width, height: 420))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            let scroll = try XCTUnwrap(descendants(of: host).compactMap { $0 as? NSScrollView }.first)
            let document = try XCTUnwrap(scroll.documentView)
            XCTAssertEqual(scroll.documentVisibleRect.width < document.bounds.width - 1, width == 320)
            let viewport = scroll.convert(scroll.bounds, to: nil)
            let right = host.convert(host.bounds, to: nil).maxX
            let center = NSPoint(x: right - 20, y: viewport.midY)
            XCTAssertGreaterThan(center.x - 12, viewport.maxX)
            for point in [NSPoint(x: center.x + 9, y: center.y), NSPoint(x: center.x, y: center.y + 9)] {
                for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                    let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                                               windowNumber: window.windowNumber, context: nil,
                                                               eventNumber: 0, clickCount: 1, pressure: 1))
                    window.sendEvent(event)
                }
            }
        }
        XCTAssertEqual(opened, 4)
    }
}
