import Combine
import XCTest
import TwigCore
@testable import Twig

final class RepositoryRefreshTests: XCTestCase {
    func testWorktreeAndMetadataEventScopes() {
        let root = URL(fileURLWithPath: "/Users/project-wt", isDirectory: true)
        let common = URL(fileURLWithPath: "/Users/project/.git", isDirectory: true)
        let paths = RepositoryWatchPaths(RepositoryInfo(root: root, gitDirectory: common.appendingPathComponent("worktrees/wt"),
                                                       commonDirectory: common))
        let selected = FileChange(path: "logs/output.txt", kind: .modified, staged: false)
        XCTAssertEqual(Set(paths.roots), Set([paths.root, paths.common]))
        XCTAssertEqual(paths.refresh(for: paths.root + "/logs/other.txt", selected: selected), .status)
        XCTAssertEqual(paths.refresh(for: paths.root + "/logs/output.txt", selected: selected), [.status, .selectedDiff])
        XCTAssertEqual(paths.refresh(for: paths.root + "/logs", selected: selected), [.status, .selectedDiff])
        XCTAssertEqual(paths.refresh(for: paths.root + "/objects/output", selected: nil), .status)
        XCTAssertEqual(paths.refresh(for: paths.common + "/refs/tags/v1", selected: selected), .tags)
        XCTAssertEqual(paths.refresh(for: paths.common + "/logs/refs/stash", selected: nil), .stashes)
        XCTAssertEqual(paths.refresh(for: paths.common + "/objects/ab/cd", selected: selected), [])
        XCTAssertEqual(paths.refresh(for: paths.common + "/packed-refs", selected: nil), .all)
        XCTAssertTrue(paths.refresh(for: paths.git + "/index", selected: nil).contains(.status))
        XCTAssertEqual(paths.refresh(for: paths.common + "/worktrees/other/HEAD", selected: nil), .worktrees)
    }

    @MainActor
    private func eventually(file: StaticString = #filePath, line: UInt = #line, _ check: () -> Bool) async throws {
        for _ in 0..<100 {
            if check() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(check(), "The repository did not receive the expected filesystem update", file: file, line: line)
    }

    @MainActor
    func testCommitPanelsAndRecoverableWorkingDiff() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await Git.run(["init", "-q", "-b", "main"], in: dir)
        let tracked = dir.appendingPathComponent("tracked")
        for value in ["first", "second"] {
            try Data(value.utf8).write(to: tracked)
            try await Git.run(["add", "tracked"], in: dir)
            try await Git.run(["-c", "user.name=T", "-c", "user.email=t@example.invalid", "-c", "commit.gpgSign=false",
                               "-c", "core.hooksPath=/dev/null", "commit", "-qm", value, "-m", "body"], in: dir)
        }
        let note = dir.appendingPathComponent("note")
        try Data("working".utf8).write(to: note)
        let repo = RepositoryModel(info: try await RepositoryInfo.resolve(dir.path))
        await repo.refresh()
        let log = GitActivityLog()
        try await GitActivityLog.$current.withValue(log) {
            repo.detailsCollapsed = true
            repo.section = .commits
            for commit in repo.commits { repo.selectedCommitSHA = commit.sha }
            repo.detailMode = .tree
            repo.detailsCollapsed = false
            try await eventually { repo.commitDetail?.mode == .tree }
            XCTAssertTrue(log.text.isEmpty)
            repo.detailMode = .commit
            try await eventually { repo.commitDetail?.message.contains("body") == true }
            XCTAssertEqual(log.text, "$ git show")
            XCTAssertEqual(repo.commitDetail?.files.map(\.path), ["tracked"])
            XCTAssertTrue(repo.commitDetail?.rows.isEmpty == true)
            repo.detailMode = .changes
            try await eventually { repo.commitDetail?.mode == .changes && repo.commitDetail?.rows.first?.name == "tracked" }
            XCTAssertEqual(log.text, "$ git show\n\n$ git show")
        }
        repo.section = .changes
        let file = try XCTUnwrap(repo.status.unstaged.first { $0.path == "note" })
        try FileManager.default.removeItem(at: note)
        repo.selectedChangeIDs = [file.id]
        try await eventually { repo.changeDiffError?.isEmpty == false }
        try Data("restored".utf8).write(to: note)
        repo.reloadChangeDiff()
        try await eventually { repo.changeDiff.contains { $0.text == "restored" } }
        XCTAssertNil(repo.changeDiffError)
    }

    @MainActor
    func testReferenceLabelsAndVisibilityUseFullNames() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("twig-refs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let prefs = "twig-refs-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: prefs))
        defer {
            defaults.removePersistentDomain(forName: prefs)
            try? FileManager.default.removeItem(at: root)
        }
        func git(_ args: [String]) async throws {
            try await Git.run(["-c", "user.name=Test", "-c", "user.email=t@test.invalid",
                               "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + args, in: root)
        }
        try await git(["init", "-q", "-b", "main"])
        try await git(["commit", "-qm", "base", "--allow-empty"])
        try await git(["remote", "add", "origin", "."])
        try await git(["branch", "origin/local-only"])
        try await git(["update-ref", "refs/remotes/origin/local-only", "HEAD"])
        try await git(["update-ref", "refs/remotes/origin/topic/HEAD", "HEAD"])
        try await git(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/topic/HEAD"])

        let model = RepositoryModel(info: try await RepositoryInfo.resolve(root.path), referenceDefaults: defaults)
        await model.refresh()
        let local = RefLabel(name: "origin/local-only", kind: .local)
        let remote = RefLabel(name: "origin/local-only", kind: .remote)
        let nestedHead = RefLabel(name: "origin/topic/HEAD", kind: .remote)
        let head = RefLabel(name: "main", kind: .head)
        XCTAssertEqual(Set(try XCTUnwrap(model.commits.first).refs), [head, local, remote, nestedHead])
        XCTAssertEqual(Set(model.branches.map(\.fullName)),
                       ["refs/heads/main", "refs/heads/origin/local-only",
                        "refs/remotes/origin/local-only", "refs/remotes/origin/topic/HEAD"])
        XCTAssertEqual(model.remoteBranchTree.first?.children?.first { $0.name == "topic" }?.children?.first?.ref?.name,
                       nestedHead.name)
        model.toggleHistoryVisibility("refs/remotes/origin/topic/HEAD")
        model.toggleHistoryVisibility("refs/remotes/origin/local-only")
        try await eventually { Set(model.commits.first?.refs ?? []) == [head, local] }
        model.toggleHistoryVisibility("refs/remotes/origin/local-only")
        model.toggleHistoryVisibility("refs/heads/origin/local-only")
        try await eventually { Set(model.commits.first?.refs ?? []) == [head, remote] }
    }

    @MainActor
    func testBackgroundTabSummaryAndLiveSharedRefs() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("twig-watch-" + UUID().uuidString)
        let root = base.appendingPathComponent("repo"), linked = base.appendingPathComponent("linked")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try await Git.run(["init", "-q", "-b", "main"], in: root)
        try await Git.run(["-c", "user.name=T", "-c", "user.email=t@t", "-c", "commit.gpgSign=false",
                           "-c", "core.hooksPath=/dev/null", "commit", "-qm", "initial", "--allow-empty"], in: root)
        try await Git.run(["worktree", "add", "-qb", "linked", linked.path], in: root)
        try Data("one".utf8).write(to: linked.appendingPathComponent("changes.txt"))
        let workspace = WorkspaceModel()
        let infos = try await [RepositoryInfo.resolve(root.path), RepositoryInfo.resolve(linked.path)]
        workspace.add(infos)
        let model = workspace.repositories[1]
        try await eventually { model.status.unstaged.count == 1 && workspace.selected?.loaded == true }
        XCTAssertEqual(model.headBranch, "linked")
        XCTAssertTrue(model.unstagedRows.isEmpty)
        XCTAssertFalse(model.loaded)
        XCTAssertTrue(model.commits.isEmpty)
        workspace.select(model.id)
        try await eventually { model.loaded && model.commits.count == 1 }
        XCTAssertEqual(model.unstagedRows.count, 1)
        try await Git.run(["-c", "tag.gpgSign=false", "tag", "shared-tag"], in: root)
        try await eventually { model.tags.contains { $0.name == "shared-tag" } }
        let file = try XCTUnwrap(model.status.unstaged.first)
        model.selectedChangeIDs = [file.id]
        try await eventually { model.changeDiff.contains { $0.text == "one" } }
        try Data("two".utf8).write(to: linked.appendingPathComponent("changes.txt"))
        try await eventually { model.changeDiff.contains { $0.text == "two" } }
        var diffUpdates = 0
        // 选中文件与 diff 改由 changeSelectionSignal 通知；无关文件变化时不应发出。
        let observation = model.changeSelectionSignal.objectWillChange.sink { _ in diffUpdates += 1 }
        defer { observation.cancel() }
        try Data().write(to: linked.appendingPathComponent("other.txt"))
        try await eventually { model.status.unstaged.count == 2 }
        XCTAssertEqual(diffUpdates, 0)
        XCTAssertEqual(model.headBranch, "linked")
        XCTAssertEqual(model.commits.count, 1)
        XCTAssertEqual(model.worktrees.count, 2)
    }
}
