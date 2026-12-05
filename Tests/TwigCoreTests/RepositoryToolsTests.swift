import Foundation
import XCTest
@testable import TwigCore

final class RepositoryToolsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("twig-tools-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func repo(_ name: String) async throws -> URL {
        let dir = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try await Git.run(["init", "-q", "-b", "main"], in: dir)
        for (key, value) in [("user.name", "Test"), ("user.email", "test@example.invalid"), ("commit.gpgSign", "false"),
                             ("tag.gpgSign", "false"), ("core.hooksPath", ".git/hooks")] {
            try await Git.run(["config", "--local", key, value], in: dir)
        }
        try Data("base\n".utf8).write(to: dir.appendingPathComponent("file"))
        try await Git.run(["add", "file"], in: dir)
        try await Git.run(["commit", "-qm", "base"], in: dir)
        return dir
    }

    func testRepositoryLocalSettings() async throws {
        let dir = try await repo("repo")
        var values = RepositoryTool.Input()
        values.name = "Repository Author"
        _ = try await RepositoryTool.settings.run(.saveSetting, input: values, in: dir)
        let saved = try await Git.run(["config", "--local", "user.name"], in: dir)
        XCTAssertEqual(saved.text, values.name + "\n")
        _ = try await RepositoryTool.settings.run(.unsetSetting, input: values, in: dir)
        let state = try await RepositoryTool.settings.state(in: dir)
        XCTAssertFalse(state.actions.contains(.unsetSetting))
        XCTAssertTrue(state.detail.contains("(inherited)"))
    }

    func testBisectRejectsDirtyAndRestoresBranch() async throws {
        let dir = try await repo("repo")
        let good = try await Git.run(["rev-parse", "HEAD"], in: dir).text.trimmingCharacters(in: .newlines)
        for n in 1...4 { try await Git.run(["commit", "--allow-empty", "-qm", "commit \(n)"], in: dir) }
        let bad = try await Git.run(["rev-parse", "HEAD"], in: dir).text
        var values = RepositoryTool.Input()
        values.knownGood = good
        try Data("my changes".utf8).write(to: dir.appendingPathComponent("file"))
        do {
            _ = try await RepositoryTool.bisect.run(.bisectStart, input: values, in: dir)
            XCTFail("Expected dirty working tree to be preserved")
        } catch { XCTAssertTrue(error.localizedDescription.contains("stash")) }
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("file"), encoding: .utf8), "my changes")
        try await Git.run(["restore", "--", "file"], in: dir)
        _ = try await RepositoryTool.bisect.run(.bisectStart, input: values, in: dir)
        let active = try await RepositoryTool.bisect.state(in: dir)
        XCTAssertTrue(active.actions.contains(.good))
        XCTAssertFalse(active.actions.contains(.bisectStart))
        values.inspectedCommit = bad.trimmingCharacters(in: .newlines)
        do {
            _ = try await RepositoryTool.bisect.run(.good, input: values, in: dir)
            XCTFail("A stale UI must not classify a different commit")
        } catch { XCTAssertTrue(error.localizedDescription.contains("checked-out commit changed")) }
        values.inspectedCommit = try await Git.run(["rev-parse", "HEAD"], in: dir).text.trimmingCharacters(in: .newlines)
        _ = try await RepositoryTool.bisect.run(.good, input: values, in: dir)
        _ = try await RepositoryTool.bisect.run(.reset, input: values, in: dir)
        let head = try await Git.run(["rev-parse", "HEAD"], in: dir)
        let branch = try await Git.run(["symbolic-ref", "--short", "HEAD"], in: dir)
        XCTAssertEqual(head.text, bad)
        XCTAssertEqual(branch.text, "main\n")
    }

    func testSubmoduleRoundTrip() async throws {
        let superproject = try await repo("super")
        let child = try await repo("child")
        // A pre-existing clone lets the real Add operation register a local submodule without overriding Git transport policy.
        try await Git.run(["clone", "--quiet", "--", child.path, "libs/child"], in: superproject)
        var input = RepositoryTool.Input()
        input.name = child.path
        input.path = "libs/child"
        _ = try await RepositoryTool.submodules.run(.addSubmodule, input: input, in: superproject)
        try await Git.run(["commit", "-qam", "add submodule"], in: superproject)
        let state = try await RepositoryTool.submodules.state(in: superproject)
        XCTAssertTrue(state.detail.contains("libs/child"))
        _ = try await RepositoryTool.submodules.run(.syncSubmodule, input: input, in: superproject)
        try await Git.run(["submodule", "deinit", "--", input.path], in: superproject)
        _ = try await RepositoryTool.submodules.run(.updateSubmodule, input: input, in: superproject)
        let actual = try await Git.run(["rev-parse", "HEAD"], in: superproject.appendingPathComponent(input.path))
        let expected = try await Git.run(["rev-parse", "HEAD"], in: child)
        XCTAssertEqual(actual.text, expected.text)
    }

    func testGitFlowAndLFS() async throws {
        let dir = try await repo("repo")
        var input = RepositoryTool.Input()
        let flow = try await RepositoryTool.gitFlow.state(in: dir)
        let requireTools = ProcessInfo.processInfo.environment["TWIG_TEST_OPTIONAL_GIT_TOOLS"] == "1"
        if requireTools { XCTAssertTrue(flow.actions.contains(.flowInit), flow.detail) }
        if flow.actions.contains(.flowInit) {
            _ = try await RepositoryTool.gitFlow.run(.flowInit, input: input, in: dir)
            input.name = "change"
            _ = try await RepositoryTool.gitFlow.run(.flowStart, input: input, in: dir)
            let started = try await Git.run(["symbolic-ref", "--short", "HEAD"], in: dir)
            XCTAssertEqual(started.text, "feature/change\n")
            try await Git.run(["commit", "--allow-empty", "-qm", "feature"], in: dir)
            _ = try await RepositoryTool.gitFlow.run(.flowFinish, input: input, in: dir)
            let finished = try await Git.run(["log", "--format=%s", "develop"], in: dir)
            XCTAssertTrue(finished.text.contains("feature"))
        } else {
            XCTAssertTrue(flow.actions.isEmpty && flow.detail.contains("git-flow"))
        }
        let lfs = try await RepositoryTool.lfs.state(in: dir)
        if requireTools { XCTAssertTrue(lfs.actions.contains(.lfsInit), lfs.detail) }
        if lfs.actions.contains(.lfsInit) {
            _ = try await RepositoryTool.lfs.run(.lfsInit, input: input, in: dir)
            input.name = "*.design"
            _ = try await RepositoryTool.lfs.run(.lfsTrack, input: input, in: dir)
            let attrs = try await Git.run(["check-attr", "filter", "--", "a.design"], in: dir)
            XCTAssertTrue(attrs.text.contains(": lfs"))
            let asset = Data("large asset payload".utf8)
            try asset.write(to: dir.appendingPathComponent("asset.design"))
            try await Git.run(["add", "--", ".gitattributes", "asset.design"], in: dir)
            try await Git.run(["commit", "-qm", "track asset"], in: dir)
            let pointer = try await Git.run(["show", "HEAD:asset.design"], in: dir)
            XCTAssertTrue(pointer.text.contains("oid sha256:"))
            let bare = root.appendingPathComponent("objects.git")
            try await Git.run(["init", "--bare", bare.path], in: dir)
            try await Git.run(["remote", "add", "origin", bare.path], in: dir)
            input.remote = "origin"
            _ = try await RepositoryTool.lfs.run(.lfsPush, input: input, in: dir)
            _ = try await RepositoryTool.lfs.run(.lfsFetch, input: input, in: dir)
            _ = try await RepositoryTool.lfs.run(.lfsPull, input: input, in: dir)
            XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("asset.design")), asset)
            _ = try await RepositoryTool.lfs.run(.lfsUntrack, input: input, in: dir)
            let removed = try await Git.run(["check-attr", "filter", "--", "a.design"], in: dir)
            XCTAssertTrue(removed.text.contains(": unspecified"))
        } else {
            XCTAssertTrue(lfs.actions.isEmpty && lfs.detail.contains("git-lfs"))
        }
    }
}
