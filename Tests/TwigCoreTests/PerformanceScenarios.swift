import XCTest
@testable import Twig
@testable import TwigCore

/// TWIG_BENCH=1 swift test -c release --filter PerformanceScenarios
@MainActor
final class PerformanceScenarios: XCTestCase {
    private func sample(_ name: String, _ operation: () async throws -> Void) async rethrows {
        var times = [Double]()
        for _ in 0..<5 {
            let start = ContinuousClock.now
            try await operation()
            let duration = start.duration(to: .now).components
            times.append(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15)
        }
        print(String(format: "TWIG_BENCH %@ median_ms=%.3f", name, times.sorted()[2]))
    }

    func testLargeWorkspacePaths() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TWIG_BENCH"] == "1")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await Git.run(["init", "-q", "-b", "main"], in: dir)
        try await Git.run(["-c", "user.name=Bench", "-c", "user.email=b@example.invalid", "-c", "commit.gpgsign=false",
                           "-c", "core.hooksPath=/dev/null", "commit", "--allow-empty", "-qm", "base"], in: dir)
        let head = try await Git.run(["rev-parse", "HEAD"], in: dir).text.trimmingCharacters(in: .newlines)
        let refs = (0..<1000).map { "create refs/heads/topic/feature-\($0) " + head }.joined(separator: "\n")
        try await Git.run(["update-ref", "--stdin"], in: dir, input: refs + "\n")
        try await Git.run(["pack-refs", "--all"], in: dir)
        for number in 0..<800 { try Data().write(to: dir.appendingPathComponent("file-\(number)")) }
        let info = try await RepositoryInfo.resolve(dir.path)
        let model = RepositoryModel(info: info)
        try await sample("open_repo") {
            let resolved = try await RepositoryInfo.resolve(dir.path)
            let fresh = RepositoryModel(info: resolved)
            await fresh.refresh()
            XCTAssertEqual(fresh.status.unstaged.count, 800)
            XCTAssertEqual(fresh.localBranchTree.count + fresh.remoteBranchTree.count, 2)
        }
        await model.refresh()
        await sample("unchanged_full_refresh") { await model.refresh() }
        await sample("sidebar_tree_20_reads") {
            var count = 0
            for _ in 0..<20 { count += model.localBranchTree.count + model.remoteBranchTree.count }
            XCTAssertEqual(count, 40)
        }
        let paths = try (0..<8).map { index -> String in
            let subdirectory = dir.appendingPathComponent("sub-\(index)")
            try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: false)
            return subdirectory.path
        }
        await sample("resolve_8_paths") {
            let results = await RepositoryInfo.resolvePaths(paths)
            XCTAssertEqual(results.compactMap { try? $0.get().root }.count, paths.count)
        }
        let commits = (0..<500).reversed().flatMap { i -> [Commit] in
            func node(_ sha: String, _ parents: [String]) -> Commit {
                Commit(sha: sha, parents: parents, author: "A", email: "", date: .distantPast, refs: [], subject: sha)
            }
            let previous = i == 0 ? [] : ["m\(i - 1)"]
            return [node("m\(i)", ["a\(i)", "b\(i)"]), node("a\(i)", previous), node("b\(i)", previous)]
        }
        let merges = Set(commits.filter { $0.parents.count > 1 }.map(\.sha))
        await sample("collapse_500_merges") {
            XCTAssertEqual(MergeCollapse.hiddenCommits(in: commits, collapsed: merges).count, 500)
        }
        let record = ["abc", "def", "Alice", "test@example.invalid", "1700000000", "", "Subject", "Body"].joined(separator: "\u{1f}") + "\0"
        let history = Data(String(repeating: record, count: 12000).utf8)
        await sample("parse_12000_commits") {
            XCTAssertEqual(LogParser.parse(history, remotes: []).count, 12000)
        }
        let patch = "@@ -1,4000 +1,4000 @@\n" + String(repeating: "-let original = compute(oldValue)\n+let original = compute(newValue)\n", count: 4000)
        await sample("parse_diff_8000_lines") {
            XCTAssertEqual(DiffParser.parse(patch).count, 8001)
        }
    }
}
