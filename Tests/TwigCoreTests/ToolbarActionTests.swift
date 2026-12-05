import AppKit
import XCTest
import TwigCore
@testable import Twig

@MainActor
final class ToolbarActionTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("twig-toolbar-" + UUID().uuidString)
    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    @discardableResult private func git(_ args: [String]) async throws -> String {
        try await Git.run(args, in: root).text.trimmingCharacters(in: .newlines)
    }
    private func setupRepo() async throws {
        try await git(["init", "-q", "-b", "main"])
        for (key, value) in [("user.name", "Test"), ("user.email", "test@example.invalid"), ("core.hooksPath", "/dev/null"), ("commit.gpgSign", "false")] {
            try await git(["config", "--local", key, value])
        }
        try Data("base".utf8).write(to: root.appendingPathComponent("file"))
        try await git(["add", "file"])
        try await git(["commit", "-qm", "base"])
    }
    private func plan() async throws -> ToolbarLeanPlan {
        let rows = RefParser.parse(try await git(["for-each-ref", "--format=" + RefParser.format, "refs/heads"]))
        let target = rows.first { $0.name == "main" }
        return try XCTUnwrap(ToolbarLeanPlan(source: rows.first(where: \.isHead), target: target, start: target))
    }

    func testNativeButtonsAndMenus() async throws {
        _ = NSApplication.shared
        let quiet = AppDelegate.shared.quiet
        AppDelegate.shared.quiet = true
        defer { AppDelegate.shared.quiet = quiet }
        try await setupRepo()
        try await git(["remote", "add", "origin", root.path])
        try await git(["fetch", "origin"])
        try await git(["branch", "--set-upstream-to=origin/main", "main"])
        let repo = RepositoryModel(info: try await RepositoryInfo.resolve(root.path))
        await repo.refresh()
        let controller = WorkspaceWindowController.make()
        defer { controller.workspace.close(repo.id); controller.close() }
        controller.workspace.attach(repo)
        let stash = RepositoryActionToolbarItem(.stash, identifier: .init("test.stash"), controller: controller)
        let branch = RepositoryActionToolbarItem(.branch, identifier: .init("test.branch"), controller: controller)
        func click(_ item: NSMenuItem) throws {
            XCTAssertTrue(item.isEnabled)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        }
        let menus = MainMenu.make()
        let view = try XCTUnwrap(menus.item(withTitle: "View")?.submenu)
        let insights = try XCTUnwrap(view.item(withTitle: "Repository Insights")?.submenu)
        let stats = try XCTUnwrap(insights.item(withTitle: "Repository Statistics…"))
        XCTAssertTrue(controller.validateMenuItem(stats))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(stats.action), to: controller, from: stats))
        let inspector = try XCTUnwrap(NSApp.windows.first { $0.title == "Repository Statistics — " + repo.info.title })
        XCTAssertNotNil(inspector.contentViewController)
        inspector.close()
        let maintenance = try XCTUnwrap(menus.item(withTitle: "Repository")?.submenu)
        for tool in RepositoryTool.allCases {
            let item = try XCTUnwrap(maintenance.item(withTitle: tool.title + "…"))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: controller, from: item))
            guard case .repositoryTool(let selected) = repo.sheet else { return XCTFail("Missing tool sheet") }
            XCTAssertEqual(selected, tool)
        }
        repo.sheet = nil
        for item in [stash, branch] { item.validate(); XCTAssertTrue(item.showsIndicator); XCTAssertTrue(item.isEnabled) }
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(stash.action), to: stash.target, from: stash))
        XCTAssertEqual(repo.sheet?.id, "stash:")
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(branch.action), to: branch.target, from: branch))
        XCTAssertTrue(repo.sheet?.id.hasPrefix("newbranch:") == true)
        branch.menuNeedsUpdate(branch.menu)
        XCTAssertNotNil(branch.image)
        let leanHeader = try XCTUnwrap(branch.menu.item(withTitle: "Lean Branching"))
        let settings = try XCTUnwrap(leanHeader.view?.subviews.compactMap { $0 as? NSButton }.first)
        XCTAssertTrue(settings.isEnabled)
        settings.performClick(nil)
        XCTAssertEqual(repo.sheet?.id, "leanSettings")
        try click(XCTUnwrap(branch.menu.item(withTitle: "New Worktree…")))
        XCTAssertEqual(repo.sheet?.id, "worktree:")
        XCTAssertTrue(try XCTUnwrap(branch.menu.item(withTitle: "Start Branch on 'origin/main'…")).isEnabled)
        XCTAssertTrue(try XCTUnwrap(branch.menu.item(withTitle: "Sync 'main' (Rebase on 'origin/main')")).isEnabled)
        XCTAssertFalse(try XCTUnwrap(branch.menu.item(withTitle: "Finish 'main' (Merge into 'main')…")).isEnabled)

        let file = root.appendingPathComponent("file")
        try Data("local".utf8).write(to: file)
        await repo.refresh()
        stash.menuNeedsUpdate(stash.menu)
        try click(XCTUnwrap(stash.menu.item(withTitle: "Save Snapshot…")))
        XCTAssertEqual(repo.sheet?.id, "snapshot")
        let quick = try XCTUnwrap(stash.menu.item(withTitle: "Save Snapshot"))
        XCTAssertTrue(quick.isAlternate)
        XCTAssertTrue(quick.keyEquivalentModifierMask.contains(.option))
        try click(quick)
        for _ in 0..<150 where repo.stashes.isEmpty || repo.isBusy { try await Task.sleep(for: .milliseconds(20)) }
        let saved = try XCTUnwrap(repo.stashes.first)
        XCTAssertEqual(try Data(contentsOf: file), Data("local".utf8))
        stash.menuNeedsUpdate(stash.menu)
        try click(XCTUnwrap(stash.menu.item(withTitle: saved.title)))
        XCTAssertEqual(repo.sheet?.id, "applystash:" + saved.sha)
        try await git(["branch", "integration"])
        await repo.refresh()
        let defaultsKey = "Twig.leanBase." + repo.info.commonDirectory.path
        defer { UserDefaults.standard.removeObject(forKey: defaultsKey) }
        repo.setLeanMainBranch("integration")
        branch.menuNeedsUpdate(branch.menu)
        XCTAssertTrue(try XCTUnwrap(branch.menu.item(withTitle: "Start Branch on 'integration'…")).isEnabled)
        XCTAssertTrue(try XCTUnwrap(branch.menu.item(withTitle: "Finish 'main' (Merge into 'integration')…")).isEnabled)
    }

    func testSnapshotCanStageSelectedNewFilesWithoutDroppingWorkingChanges() async throws {
        try await setupRepo()
        let file = root.appendingPathComponent("[new] file")
        try Data("new contents".utf8).write(to: file)
        let repo = RepositoryModel(info: try await RepositoryInfo.resolve(root.path))
        await repo.refresh()
        await repo.saveSnapshot(message: "checkpoint", stageNewFiles: true)
        let message = try await git(["stash", "list", "--format=%gs"])
        let stored = try await git(["show", "stash@{0}:[new] file"])
        let staged = try await git(["show", ":[new] file"])
        XCTAssertEqual(message, "checkpoint")
        XCTAssertEqual(stored, "new contents")
        XCTAssertEqual(staged, stored)
        XCTAssertEqual(try Data(contentsOf: file), Data("new contents".utf8))
    }

    func testLeanStartSyncAndFinishGuards() async throws {
        try await setupRepo()
        let working = root.appendingPathComponent("file")
        try await plan().run(.start("topic"), in: root)
        try await git(["commit", "--allow-empty", "-qm", "topic"])
        let stale = try await plan()
        try await git(["switch", "main"])
        try Data("target".utf8).write(to: root.appendingPathComponent("upstream"))
        try await git(["add", "upstream"])
        try await git(["commit", "-qm", "target"])
        try await git(["switch", "topic"])
        do { try await stale.run(.sync, in: root); XCTFail("Expected stale target rejection") } catch {}
        let sync = try await plan()
        do { try await sync.run(.finish(fastForwardOnly: true), in: root); XCTFail("Expected FF rejection") } catch {}
        try Data("local".utf8).write(to: working)
        do { try await sync.run(.finish(fastForwardOnly: false), in: root); XCTFail("Expected dirty rejection") } catch {}
        try await sync.run(.sync, in: root)
        XCTAssertEqual(try Data(contentsOf: working), Data("local".utf8))
        try await git(["commit", "-qam", "work"])
        let done = try await plan()
        try await done.run(.finish(fastForwardOnly: true), in: root)
        let main = try await git(["rev-parse", "main"])
        XCTAssertEqual(main, done.source.sha)
        try await git(["switch", "topic"])
        try await git(["commit", "--allow-empty", "-qm", "extra"])
        try await plan().run(.finish(fastForwardOnly: false), in: root)
        let parents = try await git(["show", "-s", "--format=%P", "HEAD"])
        XCTAssertEqual(parents.split(separator: " ").count, 2)
    }
}
