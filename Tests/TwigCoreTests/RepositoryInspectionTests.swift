import CoreGraphics
import XCTest
@testable import Twig
@testable import TwigCore

final class RepositoryInspectionTests: XCTestCase {
    private func makeRepo() async throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("twig-inspector-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        try await Git.run(["init", "-q", "-b", "main"], in: directory)
        for (key, value) in [("user.name","Kai [QA]"), ("user.email","kai@example.invalid"),
                             ("commit.gpgsign","false"), ("core.hooksPath","/dev/null")] {
            try await Git.run(["config", key, value], in: directory)
        }
        return directory
    }

    private func awaitHead(_ dir: URL) throws -> String? {
        try Git.runSync(["rev-parse", "--verify", "HEAD"], in: dir, readOnly: true).text.trimmingCharacters(in: .newlines)
    }

    func testStatisticsAndSnapshotTreemapRemainReadOnly() async throws {
        let dir = try await makeRepo()
        let docs = dir.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try Data(repeating: 65, count: 12).write(to: docs.appendingPathComponent("a\tb"))
        try Data(repeating: 66, count: 8).write(to: docs.appendingPathComponent("c\nd"))
        try Data(repeating: 67, count: 10).write(to: dir.appendingPathComponent("root"))
        try await Git.run(["add", "."], in: dir)
        try await Git.run(["commit", "-qm", "adding files"], in: dir)
        try await Git.run(["tag", "v1"], in: dir)
        let sha = try XCTUnwrap(try awaitHead(dir))
        try Data(repeating: 67, count: 100).write(to: dir.appendingPathComponent("root"))
        let before = try await Git.run(["status", "--porcelain=v1", "-z"], in: dir, readOnly: true).data
        let stats = try await RepositoryInspection.statistics(in: dir)
        XCTAssertEqual(stats.commits, 1)
        XCTAssertEqual(stats.contributors.first?.count, 1)
        XCTAssertEqual(stats.tags, 1)
        XCTAssertEqual(stats.branches, 1)
        XCTAssertGreaterThan(stats.looseObjects + stats.packedObjects, 0)
        let top = try await RepositoryInspection.tree(revision: sha, in: dir)
        XCTAssertEqual(top.map(\.name), ["docs", "root"])
        XCTAssertEqual(top.map(\.bytes), [20, 10])
        XCTAssertEqual(top.map(\.files), [2, 1])
        let nested = try await RepositoryInspection.tree(revision: sha, path: ["docs"], in: dir)
        XCTAssertEqual(nested.map(\.name), ["a\tb", "c\nd"])
        let results = try await RepositoryInspection.measure(in: dir)
        XCTAssertEqual(results.count, 4)
        XCTAssertTrue(results.allSatisfy { $0.milliseconds.count == 3 && $0.milliseconds.allSatisfy { $0 >= 0 } })
        let after = try await Git.run(["status", "--porcelain=v1", "-z"], in: dir, readOnly: true).data
        XCTAssertEqual(after, before)
    }

    func testEmptyRepositoryAndTreemapGeometry() async throws {
        let dir = try await makeRepo()
        let head = try await RepositoryInspection.head(in: dir)
        let stats = try await RepositoryInspection.statistics(in: dir)
        XCTAssertNil(head)
        XCTAssertEqual(stats.commits, 0)
        let weights: [Int64] = [50, 30, 20, 0]
        let boxes = RepositoryInspection.rectangles(weights: weights, in: CGRect(x: 0, y: 0, width: 100, height: 100))
        for i in boxes.indices {
            XCTAssertEqual(boxes[i].width * boxes[i].height, CGFloat(weights[i]) * 100, accuracy: 0.01)
            for j in boxes.indices where i < j {
                let overlap = boxes[i].intersection(boxes[j])
                XCTAssertTrue(overlap.isNull || overlap.isEmpty)
            }
        }
    }

}
