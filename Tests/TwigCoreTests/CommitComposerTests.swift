import XCTest
import TwigCore
@testable import Twig

@MainActor
final class CommitComposerTests: XCTestCase {
    func testCommitAndPushHandoffAndRecentMessages() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await Git.run(["init", "-q"], in: directory)
        for (key, value) in [("user.name", "Twig"), ("user.email", "t@example.invalid"), ("commit.gpgsign", "false"), ("core.hooksPath", "/dev/null")] {
            try await Git.run(["config", key, value], in: directory)
        }
        let file = directory.appendingPathComponent("a")
        try Data("a".utf8).write(to: file)
        try await Git.run(["add", "-A"], in: directory)
        let repo = RepositoryModel(info: try await RepositoryInfo.resolve(directory.path))
        await repo.refresh()
        repo.commitSubject = "Subject"
        repo.commitDescription = "Body\n\nMore"
        await repo.commit(openPush: true)
        let head = try XCTUnwrap(repo.headSHA)
        guard case .push = repo.sheet else { return XCTFail("Expected push confirmation after local commit") }
        let recent = try await RecentCommitMessage.load(in: directory, head: head)
        XCTAssertEqual(recent, [.init(subject: "Subject", body: "Body\n\nMore")])
        repo.sheet = nil
        try Data("b".utf8).write(to: file)
        try await Git.run(["add", "-A"], in: directory)
        await repo.refresh()
        try await Git.run(["restore", "--staged", "--", "a"], in: directory)
        repo.commitSubject = "Draft"
        await repo.commit(openPush: true)
        XCTAssertNil(repo.sheet)
        XCTAssertNotNil(repo.failure)
        XCTAssertEqual(repo.headSHA, head)
        XCTAssertEqual(repo.commitSubject, "Draft")
    }
}
