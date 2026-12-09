import XCTest
import TwigCore
@testable import Twig

final class HistorySearchTests: XCTestCase {
    @MainActor
    func testDiffPagesAcrossMergeAndReferenceChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("twig-search-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func git(_ args: [String], input: String? = nil) async throws {
            try await Git.run(["-c", "user.name=Test", "-c", "user.email=t@test.invalid",
                               "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + args,
                              in: root, input: input)
        }
        func commit(_ name: String, mark: Int, parent: Int?, merge: Int? = nil) -> String {
            let message = "commit \(mark)"
            let content = "match needle [\(mark)]\n"
            var record = "commit refs/heads/\(name)\nmark :\(mark)\n"
                + "committer Test <t@test.invalid> \(1_700_000_000 + mark) +0000\n"
                + "data \(message.utf8.count)\n\(message)\n"
            if let parent { record += "from :\(parent)\n" }
            if let merge { record += "merge :\(merge)\n" }
            return record + "M 100644 inline file.txt\ndata \(content.utf8.count)\n\(content)\n"
        }
        try await git(["init", "-q", "-b", "main"])
        var stream = (1...56).map { commit("main", mark: $0, parent: $0 == 1 ? nil : $0 - 1) }.joined()
        stream += commit("topic", mark: 57, parent: 49)
        stream += commit("main", mark: 58, parent: 56, merge: 57)
        try await git(["fast-import", "--quiet"], input: stream)
        try await git(["reset", "--hard", "-q", "main"])

        let model = RepositoryModel(info: try await RepositoryInfo.resolve(root.path))
        await model.refresh()
        let revision = model.historySearchRevision
        let pager = model.historySearch
        let expected = try await HistorySearch.find("needle", by: .diff, limit: 100, in: root)
        XCTAssertEqual(expected.count, 58)
        XCTAssertEqual(expected.first?.subject, "commit 58")
        XCTAssertTrue(expected.contains { $0.subject == "commit 57" })

        let log = GitActivityLog()
        try await GitActivityLog.$current.withValue(log) {
            for page in Array(0..<10) + Array((0..<9).reversed()) {
                let offset = page * 5
                let hits = try await pager.find("needle", by: .diff, limit: 6, offset: offset, revision: revision)
                XCTAssertEqual(hits, Array(expected.dropFirst(offset).prefix(6)))
            }
        }
        XCTAssertEqual(log.text.components(separatedBy: "$ git log").count - 1, 4)

        let tail = try await pager.find("needle", by: .diff, limit: 6, offset: 55, revision: revision)
        XCTAssertEqual(tail, Array(expected.suffix(3)))
        let cached = try await pager.find("needle", by: .diff, limit: 6, offset: 60, revision: revision)
        XCTAssertTrue(cached.isEmpty)
        try Data("new needle\n".utf8).write(to: root.appendingPathComponent("file.txt"))
        try await git(["add", "--", "file.txt"])
        try await git(["commit", "-qm", "new tip"])
        await model.refresh([.branches, .head])
        XCTAssertNotEqual(model.historySearchRevision, revision)
        let refreshed = try await pager.find("needle", by: .diff, limit: 6, offset: 0, revision: model.historySearchRevision)
        XCTAssertEqual(refreshed.first?.subject, "new tip")

        let differentQuery = try await pager.find("[58]", by: .diff, limit: 6, offset: 0, revision: model.historySearchRevision)
        XCTAssertEqual(differentQuery.map(\.subject), ["new tip", "commit 58"])
        let differentField = try await pager.find("needle", by: .message, limit: 6, offset: 0, revision: model.historySearchRevision)
        XCTAssertTrue(differentField.isEmpty)
    }
}
