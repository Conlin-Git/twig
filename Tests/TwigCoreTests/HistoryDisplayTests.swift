import XCTest
@testable import Twig
@testable import TwigCore

final class HistoryDisplayTests: XCTestCase {
    @MainActor
    func testGraphCanIncludeLostTipsAndFollowFirstParents() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        @discardableResult func git(_ args: [String]) async throws -> String {
            try await Git.run(["-c", "user.name=Twig", "-c", "user.email=twig@example.invalid",
                               "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + args, in: dir)
                .text.trimmingCharacters(in: .newlines)
        }
        try await git(["init", "-qb", "main"])
        try await git(["commit", "--allow-empty", "-qm", "base"])
        try await git(["switch", "-qc", "topic"])
        try await git(["commit", "--allow-empty", "-qm", "topic"])
        let topic = try await git(["rev-parse", "HEAD"])
        try await git(["switch", "-q", "main"])
        try await git(["merge", "--no-ff", "topic", "-m", "merge"])
        try await git(["branch", "-d", "topic"])
        try await git(["commit", "--allow-empty", "-qm", "lost"])
        let lost = try await git(["rev-parse", "HEAD"])
        try await git(["reset", "--hard", "HEAD^"])

        let model = RepositoryModel(info: try await RepositoryInfo.resolve(dir.path))
        await model.refresh()
        func contains(_ sha: String) -> Bool { model.commits.contains { $0.sha == sha } }
        func waitFor(_ condition: () -> Bool) async throws {
            for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(condition())
        }
        XCTAssertTrue(contains(topic))
        XCTAssertFalse(contains(lost))
        model.firstParentOnly = true
        try await waitFor { !contains(topic) }
        model.firstParentOnly = false
        model.includeReflogHistory = true
        try await waitFor { contains(topic) && contains(lost) }
        model.includeReflogHistory = false
        try await waitFor { !contains(lost) }
    }
}

final class HostingAccountConfigurationTests: XCTestCase {
    func testCredentialConfigurationIsScopedToTheChosenHost() throws {
        XCTAssertNil(HostingAccount(host: "git.example/path", username: "qa", service: .gitlabServer))
        XCTAssertNil(HostingAccount(host: "git.example", username: "qa\nhelper", service: .gitlabServer))
        let account = try XCTUnwrap(HostingAccount(host: "Git.Example:8443", username: "alice", service: .gitlabServer))
        XCTAssertEqual(HostingAccount.gitConfiguration(for: [account]), [
            "-c", "credential.https://git.example:8443.username=alice",
            "-c", "credential.https://git.example:8443.helper=",
            "-c", "credential.https://git.example:8443.helper=osxkeychain"
        ])
    }
}
