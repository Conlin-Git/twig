import XCTest
@testable import TwigCore
@testable import Twig

final class RevisionHistoryTests: XCTestCase {
    @MainActor
    func testOlderHistoryAndReflogSelectionSurviveRefresh() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await Git.run(["init", "-q", "-b", "main"], in: dir)
        let records = (1...6001).map { index in
            """
            commit refs/heads/main
            committer Test <test@example.invalid> \(1700000000 + index) +0000
            data 1
            x

            """
        }.joined()
        try await Git.run(["fast-import", "--quiet"], in: dir, input: records + "done\n")
        let info = try await RepositoryInfo.resolve(dir.path)
        let repo = RepositoryModel(info: info)
        await repo.refresh()
        XCTAssertEqual(repo.commits.count, 3000)
        XCTAssertTrue(repo.hasOlderCommits)
        let initialSelection = repo.selectedCommitSHA
        await repo.loadOlderCommits()
        XCTAssertEqual(repo.commits.count, 6000)
        XCTAssertTrue(repo.hasOlderCommits)
        XCTAssertEqual(Set(repo.commits.map(\.sha)).count, 6000)
        // Move HEAD before the last page is requested. The overlap must trigger a full reconciliation.
        try await Git.run(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false",
                           "-c", "core.hooksPath=/dev/null", "commit", "--allow-empty", "-qm", "new tip"], in: dir)
        await repo.loadOlderCommits()
        XCTAssertEqual(repo.commits.first?.subject, "new tip")
        XCTAssertEqual(repo.commits.count, 6002)
        XCTAssertEqual(Set(repo.commits.map(\.sha)).count, 6002)
        XCTAssertFalse(repo.hasOlderCommits)
        XCTAssertEqual(repo.selectedCommitSHA, initialSelection)

        let dangling = try await Git.run(["-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                                         "commit-tree", "HEAD^{tree}", "-p", "HEAD", "-m", "abandoned"], in: dir)
            .text.trimmingCharacters(in: .whitespacesAndNewlines)
        repo.revealCommit(dangling)
        for _ in 0..<100 {
            if repo.selectedCommitSHA == dangling, !repo.loadingHistory { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(repo.selectedCommitSHA, dangling)
        await repo.refresh()
        XCTAssertEqual(repo.filteredRefs, [dangling])
        XCTAssertEqual(repo.selectedCommitSHA, dangling)
    }

    func testRevisionComparisonAndReflogInRepository() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        @discardableResult func git(_ args: [String]) async throws -> String {
            try await Git.run(["-c", "user.name=History Tester", "-c", "user.email=history@example.invalid",
                               "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + args, in: dir)
                .text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        try await git(["init", "-q", "-b", "main"])
        let before = "previous [a].txt", after = "current [b].txt"
        let original = dir.appendingPathComponent(before), renamed = dir.appendingPathComponent(after)
        let body = (1...20).map { "line \($0)\n" }.joined()
        try body.write(to: original, atomically: true, encoding: .utf8)
        try await git(["add", "."])
        try await git(["commit", "-qm", "first"])
        let first = try await git(["rev-parse", "HEAD"])
        try await git(["-c", "tag.gpgsign=false", "tag", "-a", "baseline", "-m", "before change"])
        try await git(["mv", "--", before, after])
        try (body + "updated\n").write(to: renamed, atomically: true, encoding: .utf8)
        try await git(["commit", "-qam", "second"])
        let second = try await git(["rev-parse", "HEAD"])
        let comparison = try await RevisionComparison.load(from: "refs/tags/baseline", to: "refs/heads/main", in: dir)
        XCTAssertEqual(comparison.base, first)
        XCTAssertEqual(comparison.tip, second)
        XCTAssertEqual(comparison.files.count, 1)
        let file = try XCTUnwrap(comparison.files.first)
        XCTAssertEqual(file.kind, .renamed)
        XCTAssertEqual(file.oldPath, before)
        XCTAssertEqual(file.path, after)
        try "dirty worktree\n".write(to: renamed, atomically: true, encoding: .utf8)
        let source = FileDiffSource(file, scope: .revisions(base: first, tip: second), in: dir)
        let lines = try await source.preview()
        XCTAssertEqual(lines.filter { $0.kind == .added }.map(\.text), ["updated"])
        let history = try await FileHistory.entries(path: after, revision: second, limit: 3, in: dir)
        XCTAssertEqual(history.map(\.id), [second, first])
        XCTAssertEqual(history.map(\.file.path), [after, before])
        XCTAssertEqual(history.first?.file.oldPath, before)
        let oldLines = try await FileHistory.blame(path: before, revision: first, start: 1, count: 2, in: dir)
        XCTAssertEqual(oldLines.map(\.text), ["line 1", "line 2"])
        let finalLines = try await FileHistory.blame(path: after, revision: second, start: 20, count: 5, in: dir)
        XCTAssertEqual(finalLines.map(\.id), [20, 21])
        XCTAssertEqual(finalLines.map(\.sha), [first, second])
        XCTAssertEqual(finalLines.last?.author, "History Tester")
        XCTAssertEqual(finalLines.last?.text, "updated")

        let reverse = try await RevisionComparison.load(from: second, to: first, in: dir)
        XCTAssertEqual(reverse.files.first?.oldPath, after)
        let same = try await RevisionComparison.load(from: "baseline", to: "HEAD~", in: dir)
        XCTAssertTrue(same.files.isEmpty)
        do {
            _ = try await RevisionComparison.load(from: "--all", to: "HEAD", in: dir)
            XCTFail("An option is not a revision")
        } catch is GitError {}

        try await git(["checkout", "-qb", "another"])
        let recent = try await ReflogEntry.page(offset: 0, count: 2, in: dir)
        XCTAssertEqual(recent.map(\.id), [0, 1])
        XCTAssertEqual(recent.map(\.sha), [second, second])
        XCTAssertEqual(recent.map(\.author), ["History Tester", "History Tester"])
        XCTAssertTrue(recent.allSatisfy { $0.date != nil })
        XCTAssertTrue(recent.first?.action.contains("checkout") == true)
        let older = try await ReflogEntry.page(offset: 2, count: 2, in: dir)
        XCTAssertEqual(older.map(\.id), [2])
        XCTAssertEqual(older.first?.sha, first)
    }
}
