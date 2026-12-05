import XCTest
@testable import Twig
@testable import TwigCore

final class ReferencePreferencesTests: XCTestCase {
    @MainActor
    func testHiddenRootsRetainSharedHistoryAndPreferencesReachOtherWindows() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        @discardableResult func git(_ args: [String]) async throws -> String {
            try await Git.run(["-c", "user.name=Tester", "-c", "user.email=test@example.invalid", "-c", "tag.gpgsign=false",
                               "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + args, in: folder)
                .text.trimmingCharacters(in: .newlines)
        }
        try await git(["init", "-q", "-b", "main"])
        try await git(["commit", "--allow-empty", "-qm", "shared"])
        try await git(["branch", "feature"])
        try await git(["tag", "base"])
        try await git(["commit", "--allow-empty", "-qm", "main only"])
        try await git(["switch", "-q", "feature"])
        try await git(["commit", "--allow-empty", "-qm", "feature only"])
        try await git(["tag", "-a", "checkpoint", "-m", "Title", "-m", "Body"])
        let featureTip = try await git(["rev-parse", "HEAD"])
        let info = try await RepositoryInfo.resolve(folder.path)
        let repo = RepositoryModel(info: info, referenceDefaults: defaults)
        await repo.refresh()
        let branch = "refs/heads/feature", tag = "refs/tags/checkpoint"
        repo.togglePin(branch)
        repo.togglePin(tag)
        let other = RepositoryModel(info: info, referenceDefaults: defaults)
        XCTAssertEqual(other.referencePreferences.pinned, [branch, tag])
        other.togglePin(tag)
        XCTAssertEqual(repo.referencePreferences.pinned, [branch])

        let lightweight = try await TagDetails.load(XCTUnwrap(repo.tags.first { $0.name == "base" }), in: folder)
        XCTAssertFalse(lightweight.annotated)
        XCTAssertEqual(lightweight.targetType, "commit")
        XCTAssertTrue(lightweight.message.isEmpty)
        let annotation = try await TagDetails.load(XCTUnwrap(repo.tags.first { $0.name == "checkpoint" }), in: folder)
        XCTAssertTrue(annotation.annotated)
        XCTAssertEqual(annotation.target, featureTip)
        XCTAssertEqual(annotation.email, "test@example.invalid")
        XCTAssertEqual(annotation.message, "Title\n\nBody")

        repo.toggleHistoryVisibility(branch)
        await repo.refresh()
        XCTAssertEqual(Set(repo.commits.map(\.subject)), ["feature only", "main only", "shared"])
        let tip = try XCTUnwrap(repo.commits.first { $0.sha == featureTip })
        XCTAssertFalse(tip.refs.contains { $0.name == "feature" })
        XCTAssertTrue(tip.refs.contains { $0.name == "checkpoint" })
        repo.toggleHistoryVisibility(tag)
        await repo.refresh()
        XCTAssertEqual(Set(repo.commits.map(\.subject)), ["main only", "shared"])
        repo.toggleHistoryVisibility("refs/heads/main")
        repo.toggleHistoryVisibility("refs/tags/base")
        await repo.refresh()
        XCTAssertTrue(repo.commits.isEmpty)
        repo.clearFilter()
        await repo.refresh()
        XCTAssertEqual(repo.commits.count, 3)
        XCTAssertEqual(other.referencePreferences.hidden, [])
    }
}
