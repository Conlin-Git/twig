import XCTest
@testable import TwigCore

final class RepositorySetupTests: XCTestCase {
    func testCreateAndCloneIntoNamedFolder() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let source = try await RepositorySetup.create(initialBranch: "preview").run(in: parent, folderName: "Source Repo")
        let file = source.appendingPathComponent("sample.txt")
        try "twig".write(to: file, atomically: true, encoding: .utf8)
        try await Git.run(["add", "--", "sample.txt"], in: source)
        try await Git.run(["-c", "user.name=Twig Tests", "-c", "user.email=twig@example.invalid",
                           "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null",
                           "commit", "-m", "sample"], in: source)
        let clone = try await RepositorySetup.clone(source: source.path, includeSubmodules: false)
            .run(in: parent, folderName: "Cloned Repo")
        let branch = try await Git.run(["symbolic-ref", "--short", "HEAD"], in: clone).text
        XCTAssertEqual(branch.trimmingCharacters(in: .newlines), "preview")
        XCTAssertEqual(try String(contentsOf: clone.appendingPathComponent("sample.txt")), "twig")
        let info = try await RepositoryInfo.resolve(clone.path)
        XCTAssertEqual(info.root.resolvingSymlinksInPath().path, clone.resolvingSymlinksInPath().path)
    }

    func testFailedCloneCanBeRetriedAndExistingFolderIsPreserved() async throws {
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: parent) }
        do {
            _ = try await RepositorySetup.clone(source: parent.appendingPathComponent("missing").path, includeSubmodules: false)
                .run(in: parent, folderName: "repo")
            XCTFail("Missing source should fail")
        } catch {}
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: parent.path), [])
        let existing = try await RepositorySetup.create(initialBranch: "first").run(in: parent, folderName: "repo")
        do {
            _ = try await RepositorySetup.create(initialBranch: "other").run(in: parent, folderName: "repo")
            XCTFail("An existing destination must be preserved")
        } catch {}
        let branch = try await Git.run(["symbolic-ref", "--short", "HEAD"], in: existing).text
        XCTAssertEqual(branch.trimmingCharacters(in: .newlines), "first")
    }

    func testFolderSuggestionsAndValidation() {
        for source in ["ssh://git@example.com/team/example.git", "git@example.com:example.git",
                       "/tmp/example/", "https://example.com/team/example.git?download=1"] {
            XCTAssertEqual(RepositorySetup.suggestedName(for: source), "example")
        }
        for invalid in ["", "  ", "..", "a/b", ".Git", "\0"] {
            XCTAssertFalse(RepositorySetup.validFolderName(invalid))
        }
        XCTAssertTrue(RepositorySetup.validFolderName("My project"))
    }
}
