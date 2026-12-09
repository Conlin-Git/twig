import XCTest
@testable import Twig
@testable import TwigCore

final class PerformanceRegressionTests: XCTestCase {
    func testGitCanRunAgainAfterLaunchFailure() async throws {
        let parent = FileManager.default.temporaryDirectory
        let missing = parent.appendingPathComponent(UUID().uuidString)
        do {
            try await Git.run(["--version"], in: missing)
            XCTFail("Expected an error when launching with a missing working directory")
        } catch {
            let version = try await Git.run(["--version"], in: parent)
            XCTAssertTrue(version.text.hasPrefix("git version"))
        }
    }

    @MainActor
    func testCombinedStatusAndHeadMatchGitAcrossTransitions() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func git(_ arguments: [String], allowed: Set<Int32> = [0]) async throws -> GitOutput {
            try await Git.run(["-c", "user.name=Test", "-c", "user.email=t@test.invalid",
                               "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + arguments, in: dir, allowedStatus: allowed)
        }
        _ = try await git(["init", "-q", "-b", "main"])
        let info = try await RepositoryInfo.resolve(dir.path)
        let model = RepositoryModel(info: info)
        await model.refresh()
        func compare() async throws {
            let legacy = try await git(["status", "--porcelain=v1", "-z", "--untracked-files=all"])
            let expected = StatusParser.parse(legacy.data)
            await model.refresh([.status, .head])
            XCTAssertEqual(model.status, expected)
            XCTAssertEqual(model.stagedRows, FileTree.rows(for: expected.staged))
            XCTAssertEqual(model.unstagedRows, FileTree.rows(for: expected.unstaged))
            let symbolic = try await git(["symbolic-ref", "--short", "-q", "HEAD"], allowed: [0, 1]).text.trimmingCharacters(in: .newlines)
            XCTAssertEqual(model.headBranch, symbolic.isEmpty ? nil : symbolic)
            let revision = try await git(["rev-parse", "--verify", "-q", "HEAD"], allowed: [0, 1]).text.trimmingCharacters(in: .newlines)
            XCTAssertEqual(model.headSHA, revision.isEmpty ? nil : revision)
        }
        func write(_ name: String, _ value: String) throws {
            try Data(value.utf8).write(to: dir.appendingPathComponent(name))
        }
        try await compare()
        let old = "旧\tfile", new = " 新\nfile "
        try write(old, "old")
        try write("conflict", "base\n")
        _ = try await git(["add", "."])
        _ = try await git(["commit", "-qm", "base"])
        _ = try await git(["switch", "-qc", "(detached)"])
        try await compare()
        try write("conflict", "side\n")
        _ = try await git(["commit", "-qam", "side"])
        _ = try await git(["switch", "-q", "main"])
        try write("conflict", "main\n")
        _ = try await git(["commit", "-qam", "main"])
        _ = try await git(["switch", "--detach", "-q"])
        try await compare()
        _ = try await git(["switch", "-q", "main"])
        _ = try await git(["merge", "(detached)"], allowed: [1])
        _ = try await git(["mv", "--", old, new])
        try write(new, "modified after move")
        try write("新\tpath", "untracked")
        try await compare()
        XCTAssertEqual(model.status.staged.first { $0.path == new }?.oldPath, old)
        XCTAssertEqual(model.status.unstaged.first { $0.path == "conflict" }?.kind, .conflicted)

        for name in ["file100", "file1", "file10", "file2"] { try write(name, "") }
        try await compare()
        XCTAssertEqual(model.status.unstaged.map(\.path).filter { $0.hasPrefix("file") },
                       ["file1", "file2", "file10", "file100"])
        _ = try await git(["add", "--", "file2"])
        try write("file2", "changed again")
        try FileManager.default.removeItem(at: dir.appendingPathComponent("file10"))
        try await compare()
        XCTAssertEqual(model.status.selected(["S:file2"], staged: true).map(\.kind), [.added])
        XCTAssertEqual(model.status.selected(["U:file2"], staged: false).map(\.kind), [.modified])
        XCTAssertEqual(model.status.firstSelected(["S:file2", "U:file2"])?.id, "U:file2")
        XCTAssertFalse(model.status.contains(id: "U:file10"))

        let results = await RepositoryInfo.resolvePaths([dir.path, dir.appendingPathComponent("missing").path, dir.path])
        XCTAssertEqual(results.count, 3)
        XCTAssertEqual(try results.first?.get(), info)
        XCTAssertThrowsError(try results[1].get())
        XCTAssertEqual(try results.last?.get(), info)
    }

    func testCollapseSharedAndProtectedSideHistories() {
        func commit(_ id: String, _ parents: [String]) -> Commit {
            Commit(sha: id, parents: parents, author: "A", email: "", date: .distantPast, refs: [], subject: id)
        }
        let graph = [commit("M", ["A", "B", "C"]), commit("N", ["A", "C"]),
                     commit("A", ["root"]), commit("B", ["left", "right"]),
                     commit("C", ["shared"]), commit("left", ["shared"]), commit("right", ["beyond-page"]),
                     commit("shared", ["root"]), commit("root", [])]
        let merges: Set<String> = ["M", "B", "N"]
        XCTAssertEqual(MergeCollapse.hiddenCommits(in: graph, collapsed: merges), ["B", "left", "right"])
        XCTAssertEqual(MergeCollapse.hiddenCommits(in: graph, collapsed: merges, protected: ["B"]), ["right"])
        XCTAssertEqual(MergeCollapse.hiddenCommits(in: graph, collapsed: ["M"], protected: ["left"]), ["B", "right"])
    }
}
