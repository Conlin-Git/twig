import XCTest
@testable import TwigCore
@testable import Twig

/// 每个 GitCommand 都在临时仓库里真实执行，核对 git 的结果。
final class OperationsTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories = []
    }

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("twig-op-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return url
    }

    private func makeRepo() async throws -> URL {
        let url = try makeDirectory()
        try await git(["init", "-q", "-b", "main"], url)
        for (key, value) in [("user.name", "T"), ("user.email", "t@t"), ("commit.gpgsign", "false"),
                             ("tag.gpgsign", "false"), ("core.hooksPath", "/dev/null")] {
            try await git(["config", key, value], url)
        }
        return url
    }

    @discardableResult
    private func git(_ arguments: [String], _ directory: URL, input: String? = nil, allowed: Set<Int32> = [0],
                     environment: [String: String] = [:]) async throws -> String {
        try await Git.run(arguments, in: directory, input: input, allowedStatus: allowed, environment: environment).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func write(_ text: String, _ name: String, _ directory: URL) throws {
        let url = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ name: String, _ directory: URL) -> String? {
        try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
    }

    @discardableResult
    private func commit(_ file: String, _ text: String, _ message: String, _ directory: URL) async throws -> String {
        try write(text, file, directory)
        try await git(["add", "-A"], directory)
        try await git(["commit", "-q", "-m", message], directory)
        return try await git(["rev-parse", "HEAD"], directory)
    }

    private func status(_ directory: URL) async throws -> WorkingStatus {
        StatusParser.parse(try await Git.run(["status", "--porcelain=v1", "-z", "--untracked-files=all"], in: directory).data)
    }

    private func subjects(_ directory: URL, _ range: String = "HEAD") async throws -> [String] {
        try await git(["log", "--format=%s", range], directory).split(separator: "\n").map(String.init)
    }

    // MARK: - 分支

    func testBranchLifecycle() async throws {
        let repo = try await makeRepo()
        let first = try await commit("a.txt", "1\n", "one", repo)
        try await commit("a.txt", "2\n", "two", repo)

        try await git(GitCommand.createBranch("feature/x", at: first, checkout: false), repo)
        let v1 = try await git(["rev-parse", "feature/x"], repo)
        XCTAssertEqual(v1, first)
        let v2 = try await git(["branch", "--show-current"], repo)
        XCTAssertEqual(v2, "main")

        try await git(GitCommand.createBranch("feature/y", at: first, checkout: true), repo)
        let v3 = try await git(["branch", "--show-current"], repo)
        XCTAssertEqual(v3, "feature/y")

        try await git(GitCommand.renameBranch("feature/x", to: "feature/z"), repo)
        let v4 = try await git(["rev-parse", "feature/z"], repo)
        XCTAssertEqual(v4, first)

        try await git(["switch", "-q", "main"], repo)
        // feature/y 已并入 main（指向祖先），-d 可以删除。
        try await git(GitCommand.deleteBranch("feature/y", force: false), repo)
        // 未合并的分支 -d 失败，-D 才能删。
        try await git(["switch", "-q", "-c", "lost", first], repo)
        try await commit("b.txt", "x\n", "lost work", repo)
        try await git(["switch", "-q", "main"], repo)
        do {
            try await git(GitCommand.deleteBranch("lost", force: false), repo)
            XCTFail("unmerged branch must not be deleted with -d")
        } catch let error as GitError {
            XCTAssertTrue(error.output.contains("not fully merged"), error.output)
        }
        try await git(GitCommand.deleteBranch("lost", force: true), repo)
        let v5 = try await git(["branch", "--list", "lost"], repo)
        XCTAssertEqual(v5, "")
    }

    func testCheckoutDetached() async throws {
        let repo = try await makeRepo()
        let first = try await commit("a.txt", "1\n", "one", repo)
        try await commit("a.txt", "2\n", "two", repo)
        try await git(GitCommand.checkoutDetached(first), repo)
        let v6 = try await git(["rev-parse", "HEAD"], repo)
        XCTAssertEqual(v6, first)
        let v7 = try await git(["symbolic-ref", "-q", "HEAD"], repo, allowed: [0, 1])
        XCTAssertEqual(v7, "")
    }

    // MARK: - 远程、推送、上游、快进、标签

    func testRemoteOperations() async throws {
        let bare = try makeDirectory()
        try await git(["init", "-q", "--bare", "-b", "main"], bare)
        let repo = try await makeRepo()
        try await commit("a.txt", "1\n", "one", repo)

        try await git(GitCommand.addRemote("up", url: bare.path), repo)
        try await git(GitCommand.renameRemote("up", to: "origin"), repo)
        let v8 = try await git(["remote"], repo)
        XCTAssertEqual(v8, "origin")
        try await git(GitCommand.setRemoteURL("origin", url: bare.path + "/"), repo)
        let v9 = try await git(["remote", "get-url", "origin"], repo)
        XCTAssertEqual(v9, bare.path + "/")

        try await git(GitCommand.push(local: "main", remote: "origin", remoteBranch: "main", setUpstream: true,
                                      force: false, tags: false), repo)
        let v10 = try await git(["rev-parse", "--abbrev-ref", "main@{upstream}"], repo)
        XCTAssertEqual(v10, "origin/main")

        // Tracking：移除与设置上游。
        try await git(GitCommand.unsetUpstream("main"), repo)
        let v11 = try await git(["for-each-ref", "--format=%(upstream:short)", "refs/heads/main"], repo)
        XCTAssertEqual(v11, "")
        try await git(GitCommand.setUpstream("main", to: "origin/main"), repo)
        let v12 = try await git(["for-each-ref", "--format=%(upstream:short)", "refs/heads/main"], repo)
        XCTAssertEqual(v12, "origin/main")

        // 第二个克隆推进远程，之后在 repo 中 fetch + fast-forward。
        let other = try makeDirectory()
        try await git(["clone", "-q", bare.path, other.path], other.deletingLastPathComponent())
        try await git(["config", "user.name", "O"], other)
        try await git(["config", "user.email", "o@o"], other)
        let remoteTip = try await commit("a.txt", "2\n", "two", other)
        try await git(["push", "-q", "origin", "main"], other)

        try await git(GitCommand.fetch(remote: "origin"), repo)
        try await git(GitCommand.fastForwardHead(to: "origin/main"), repo)
        let v13 = try await git(["rev-parse", "main"], repo)
        XCTAssertEqual(v13, remoteTip)

        // 非当前分支快进。
        try await git(["branch", "side", "main~1"], repo)
        try await git(GitCommand.fastForward("side", toRemoteRef: "refs/remotes/origin/main"), repo)
        let v14 = try await git(["rev-parse", "side"], repo)
        XCTAssertEqual(v14, remoteTip)
        // 分叉时拒绝。
        try await git(["switch", "-q", "-c", "diverged", "main~1"], repo)
        try await commit("c.txt", "c\n", "diverge", repo)
        try await git(["switch", "-q", "main"], repo)
        do {
            try await git(GitCommand.fastForward("diverged", toRemoteRef: "refs/remotes/origin/main"), repo)
            XCTFail("non fast-forward must be rejected")
        } catch is GitError {}

        // 推送新分支、删除远程分支。
        try await git(GitCommand.push(local: "side", remote: "origin", remoteBranch: "feature/side", setUpstream: false,
                                      force: false, tags: false), repo)
        let v15 = try await git(["rev-parse", "refs/heads/feature/side"], bare)
        XCTAssertEqual(v15, remoteTip)
        try await git(GitCommand.deleteRemoteBranch(remote: "origin", branch: "feature/side"), repo)
        let v16 = try await git(["for-each-ref", "refs/heads/feature"], bare)
        XCTAssertEqual(v16, "")

        // Force push（--force-with-lease）：本地改写后强推成功。
        try await git(["reset", "-q", "--hard", "main~1"], repo)
        let rewritten = try await commit("d.txt", "d\n", "rewritten", repo)
        do {
            try await git(GitCommand.push(local: "main", remote: "origin", remoteBranch: "main", setUpstream: false,
                                          force: false, tags: false), repo)
            XCTFail("non fast-forward push must be rejected without force")
        } catch is GitError {}
        try await git(GitCommand.push(local: "main", remote: "origin", remoteBranch: "main", setUpstream: false,
                                      force: true, tags: false), repo)
        let v17 = try await git(["rev-parse", "main"], bare)
        XCTAssertEqual(v17, rewritten)

        // 标签：轻量 / 附注、Push all tags、推送单个、删除远程标签。
        try await git(GitCommand.createTag("v1", at: "HEAD", annotated: false), repo)
        try await git(GitCommand.createTag("v2", at: "HEAD~1", annotated: true), repo, input: "Release 2\n\nnotes")
        let tags = TagParser.parse(try await git(["for-each-ref", "--format=" + TagParser.format, "refs/tags"], repo))
        XCTAssertEqual(tags.map(\.name), ["v1", "v2"])
        XCTAssertEqual(tags[0].sha, rewritten)
        XCTAssertFalse(tags[0].annotated)
        XCTAssertTrue(tags[1].annotated)
        XCTAssertEqual(tags[1].subject, "Release 2")
        let parentSHA = try await git(["rev-parse", "HEAD~1"], repo)
        XCTAssertEqual(tags[1].sha, parentSHA)

        try await git(GitCommand.pushTag("v1", remote: "origin"), repo)
        let v18 = try await git(["tag"], bare)
        XCTAssertEqual(v18, "v1")
        try await git(GitCommand.push(local: "main", remote: "origin", remoteBranch: "main", setUpstream: false,
                                      force: false, tags: true), repo)
        let v19 = try await git(["tag"], bare)
        XCTAssertEqual(v19, "v1\nv2")
        try await git(GitCommand.deleteRemoteTag("v2", remote: "origin"), repo)
        try await git(GitCommand.deleteTag("v2"), repo)
        let v20 = try await git(["tag"], bare)
        XCTAssertEqual(v20, "v1")
        let v21 = try await git(["tag"], repo)
        XCTAssertEqual(v21, "v1")

        try await git(GitCommand.removeRemote("origin"), repo)
        let v22 = try await git(["remote"], repo)
        XCTAssertEqual(v22, "")
    }

    func testPullOptions() async throws {
        let bare = try makeDirectory()
        try await git(["init", "-q", "--bare", "-b", "main"], bare)
        let repo = try await makeRepo()
        try await commit("a.txt", "1\n", "one", repo)
        try await git(["remote", "add", "origin", bare.path], repo)
        try await git(["push", "-q", "-u", "origin", "main"], repo)
        let other = try makeDirectory()
        try await git(["clone", "-q", bare.path, other.path], other.deletingLastPathComponent())
        try await git(["config", "user.name", "O"], other)
        try await git(["config", "user.email", "o@o"], other)
        try await commit("b.txt", "b\n", "remote change", other)
        try await git(["push", "-q", "origin", "main"], other)

        // 本地有提交 + 未提交改动：Rebase instead of merge + Stash and reapply local changes。
        try await commit("c.txt", "c\n", "local change", repo)
        try write("1\ndirty\n", "a.txt", repo)
        try await git(GitCommand.pull(remote: "origin", branch: "main", rebase: true, autostash: true), repo)
        let v23 = try await subjects(repo)
        XCTAssertEqual(v23, ["local change", "remote change", "one"])
        XCTAssertEqual(read("a.txt", repo), "1\ndirty\n")
        let v24 = try await git(["rev-list", "--merges", "--count", "HEAD"], repo)
        XCTAssertEqual(v24, "0")
    }

    // MARK: - 提交操作

    func testResetModes() async throws {
        let repo = try await makeRepo()
        let first = try await commit("a.txt", "1\n", "one", repo)
        try await commit("a.txt", "2\n", "two", repo)
        let third = try await commit("a.txt", "3\n", "three", repo)

        try await git(GitCommand.reset(.soft, to: first), repo)
        var current = try await status(repo)
        XCTAssertEqual(current.staged.map(\.path), ["a.txt"])
        XCTAssertTrue(current.unstaged.isEmpty)

        try await git(["reset", "-q", "--hard", third], repo)
        try await git(GitCommand.reset(.mixed, to: first), repo)
        current = try await status(repo)
        XCTAssertTrue(current.staged.isEmpty)
        XCTAssertEqual(current.unstaged.map(\.path), ["a.txt"])
        XCTAssertEqual(read("a.txt", repo), "3\n")

        try await git(GitCommand.reset(.hard, to: first), repo)
        let v25 = try await status(repo)
        XCTAssertEqual(v25, WorkingStatus())
        XCTAssertEqual(read("a.txt", repo), "1\n")
    }

    func testCherryPickAndRevert() async throws {
        let repo = try await makeRepo()
        let baseSHA = try await commit("a.txt", "base\n", "base", repo)
        try await git(["switch", "-q", "-c", "feature"], repo)
        let pick = try await commit("f.txt", "feature\n", "feature work", repo)
        try await git(["switch", "-q", "main"], repo)

        let v26 = try await Git.run(GitCommand.mergeTreeCheck(base: pick + "^", theirs: pick), in: repo,
                                         allowedStatus: [0, 1]).status
        XCTAssertEqual(v26, 0)
        try await git(GitCommand.cherryPick(pick, mainline: nil, commit: true, appendOrigin: true), repo)
        XCTAssertEqual(read("f.txt", repo), "feature\n")
        let message = try await git(["log", "-1", "--format=%B"], repo)
        XCTAssertTrue(message.contains("(cherry picked from commit \(pick))"), message)

        // Commit the changes 取消：只改工作区和暂存区。
        try await git(["reset", "-q", "--hard", "HEAD~1"], repo)
        try await git(GitCommand.cherryPick(pick, mainline: nil, commit: false, appendOrigin: true), repo)
        let v27 = try await status(repo).staged.map(\.path)
        XCTAssertEqual(v27, ["f.txt"])
        let v28 = try await subjects(repo)
        XCTAssertEqual(v28, ["base"])
        try await git(["commit", "-q", "-m", "picked"], repo)

        try await git(GitCommand.revert(try await git(["rev-parse", "HEAD"], repo), mainline: nil, commit: true), repo)
        XCTAssertNil(read("f.txt", repo))
        let v29 = try await subjects(repo).first
        XCTAssertEqual(v29, "Revert \"picked\"")

        // 合并提交：-m 1 以第一父提交为主线。
        try await git(["merge", "-q", "--no-ff", "--no-edit", "feature"], repo)
        let merge = try await git(["rev-parse", "HEAD"], repo)
        try await git(GitCommand.revert(merge, mainline: 1, commit: true), repo)
        XCTAssertNil(read("f.txt", repo))
        try await git(["switch", "-q", "-c", "other", baseSHA], repo)
        try await git(GitCommand.cherryPick(merge, mainline: 1, commit: true, appendOrigin: false), repo)
        XCTAssertEqual(read("f.txt", repo), "feature\n")
    }

    func testConflictStatesAndContinueSkipAbort() async throws {
        let repo = try await makeRepo()
        try await commit("a.txt", "base\n", "base", repo)
        try await git(["switch", "-q", "-c", "feature"], repo)
        let theirs = try await commit("a.txt", "feature\n", "feature edit", repo)
        try await git(["switch", "-q", "main"], repo)
        let ours = try await commit("a.txt", "main\n", "main edit", repo)
        let gitDir = repo.appendingPathComponent(".git")

        // cherry-pick 冲突：预判为冲突，状态为 cherryPick，可 Abort。
        let v30 = try await Git.run(GitCommand.mergeTreeCheck(base: theirs + "^", theirs: theirs), in: repo,
                                         allowedStatus: [0, 1]).status
        XCTAssertEqual(v30, 1)
        _ = try? await git(GitCommand.cherryPick(theirs, mainline: nil, commit: true, appendOrigin: false), repo)
        XCTAssertEqual(OperationState.detect(gitDirectory: gitDir), OperationState(kind: .cherryPick, head: theirs))
        try await git(GitCommand.abortOperation(.cherryPick), repo)
        XCTAssertNil(OperationState.detect(gitDirectory: gitDir))
        let v31 = try await git(["rev-parse", "HEAD"], repo)
        XCTAssertEqual(v31, ours)

        // cherry-pick 冲突后解决并 Continue。
        _ = try? await git(GitCommand.cherryPick(theirs, mainline: nil, commit: true, appendOrigin: false), repo)
        try write("resolved\n", "a.txt", repo)
        try await git(["add", "a.txt"], repo)
        try await git(GitCommand.continueOperation(.cherryPick)!, repo)
        XCTAssertNil(OperationState.detect(gitDirectory: gitDir))
        let v32 = try await subjects(repo).first
        XCTAssertEqual(v32, "feature edit")

        // revert 冲突：状态为 revert，Skip 放弃这一步。
        try await commit("a.txt", "later\n", "later", repo)
        _ = try? await git(GitCommand.revert(ours, mainline: nil, commit: true), repo)
        XCTAssertEqual(OperationState.detect(gitDirectory: gitDir)?.kind, .revert)
        try await git(GitCommand.skipOperation(.revert)!, repo)
        XCTAssertNil(OperationState.detect(gitDirectory: gitDir))

        // merge 冲突。
        _ = try? await git(["merge", "--no-edit", "feature"], repo)
        XCTAssertEqual(OperationState.detect(gitDirectory: gitDir)?.kind, .merge)
        XCTAssertNil(GitCommand.continueOperation(.merge))
        try await git(GitCommand.abortOperation(.merge), repo)
        XCTAssertNil(OperationState.detect(gitDirectory: gitDir))

        // rebase 冲突：状态带分支、onto 与进度；Abort 恢复原样。
        let before = try await git(["rev-parse", "HEAD"], repo)
        _ = try? await git(GitCommand.rebase(onto: "feature", updateRefs: false, autostash: false), repo)
        let state = try XCTUnwrap(OperationState.detect(gitDirectory: gitDir))
        XCTAssertEqual(state.kind, .rebase)
        XCTAssertEqual(state.branch, "main")
        XCTAssertEqual(state.onto, theirs)
        XCTAssertNotNil(state.head)
        XCTAssertNotNil(state.total)
        try await git(GitCommand.abortOperation(.rebase), repo)
        XCTAssertNil(OperationState.detect(gitDirectory: gitDir))
        let v33 = try await git(["rev-parse", "HEAD"], repo)
        XCTAssertEqual(v33, before)

        // rebase 冲突后 Skip 掉冲突的提交直到完成。
        _ = try? await git(GitCommand.rebase(onto: "feature", updateRefs: false, autostash: false), repo)
        while OperationState.detect(gitDirectory: gitDir) != nil {
            _ = try? await git(GitCommand.skipOperation(.rebase)!, repo)
        }
        let v34 = try await git(["merge-base", "--is-ancestor", "feature", "HEAD"], repo, allowed: [0, 1])
        XCTAssertEqual(v34, "")
    }

    @MainActor
    func testLargeMergeTargetsAndRefresh() async throws {
        let repo = try await makeRepo()
        let literal = "src/[one]*.txt", neighbor = "src/other.txt"
        let paths = [literal, neighbor] + (0..<1000).map { "src/file\($0).txt" }
        func writeAll(_ version: String) throws {
            for path in paths { try write(version + "\n", path, repo) }
        }
        try writeAll("base")
        let base = try await commit("keep", "unchanged", "base", repo)
        try await git(["switch", "-c", "topic"], repo)
        try writeAll("theirs")
        let topic = try await commit("topic-only", "topic", "topic", repo)
        try await git(["switch", "main"], repo)
        try writeAll("ours")
        let main = try await commit("main-only", "main", "main", repo)
        try await git(["tag", "topic", base], repo)

        let model = RepositoryModel(info: try await RepositoryInfo.resolve(repo.path))
        await model.refresh()
        let ref = try XCTUnwrap(model.branches.first { $0.name == "topic" })
        await model.merge(model.target(ref), type: .default)
        XCTAssertEqual(model.conflictedFiles.count, paths.count)
        XCTAssertNil(model.failure)
        XCTAssertFalse(model.commitDescription.contains(paths.last!))
        XCTAssertEqual(model.mergeState?.kind, .merge)
        let mergeHead = try await git(["rev-parse", "MERGE_HEAD"], repo)
        XCTAssertEqual(mergeHead, topic)
        let file = try XCTUnwrap(model.conflictedFiles.first { $0.path == literal })
        model.selectedChangeIDs = [file.id]
        XCTAssertEqual(model.selectedChange?.path, literal)
        model.collapsedFolders.insert("U|src")
        XCTAssertEqual(model.unstagedRows.count, 1)
        model.collapsedFolders.remove("U|src")
        XCTAssertEqual(model.unstagedRows.count, paths.count + 1)

        async let watcherRefresh: Void = model.refresh()
        await model.resolve(file, using: .theirs)
        await watcherRefresh
        XCTAssertEqual(model.conflictedFiles.count, paths.count - 1)
        XCTAssertEqual(read(literal, repo), "theirs\n")
        XCTAssertEqual(model.status.staged.filter { $0.path == literal }.count, 1)
        XCTAssertTrue(model.conflictedFiles.contains { $0.path == neighbor })
        await model.resolve(file, using: .ours)
        XCTAssertNotNil(model.failure)
        XCTAssertEqual(read(literal, repo), "theirs\n")
        try await git(GitCommand.abortOperation(.merge), repo)
        await model.refresh()
        XCTAssertTrue(model.status.isEmpty)
        let restored = try await git(["rev-parse", "HEAD"], repo)
        XCTAssertEqual(restored, main)
    }

    @MainActor
    func testSelectedStageAndSameStatusDiffRefresh() async throws {
        let repo = try await makeRepo()
        try await commit("tracked", "original\n", "base", repo)
        try write("one\n", "tracked", repo)
        let model = RepositoryModel(info: try await RepositoryInfo.resolve(repo.path))
        await model.refresh()
        let file = try XCTUnwrap(model.status.unstaged.first)
        model.selectedChangeIDs = [file.id]
        try write("two\n", "tracked", repo)
        await model.refresh()
        for _ in 0..<200 {
            if model.changeDiff.contains(where: { $0.text == "two" }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(model.changeDiff.contains { $0.text == "two" })
        // 用户选中了当时唯一的文件；刷新前新出现的文件不属于这次操作。
        try write("leave unstaged", "new.txt", repo)
        await model.stage([file])
        XCTAssertEqual(model.status.staged.map(\.path), ["tracked"])
        XCTAssertEqual(model.status.unstaged.map(\.path), ["new.txt"])
        XCTAssertEqual(model.selectedChange?.id, "S:tracked")
    }

    func testConflictDocumentPreservesBytesAndRejectsStaleWrites() async throws {
        let repo = try await makeRepo()
        let path = "[x]*.sh", peer = "x.sh", url = repo.appendingPathComponent(path)
        try await git(["config", "core.autocrlf", "false"], repo)
        try await git(["config", "core.filemode", "true"], repo)
        try write("*.sh conflict-marker-size=10\n", ".gitattributes", repo)
        try write("base\r\n", path, repo)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        try await commit(peer, "base\n", "base", repo)
        try await git(["switch", "-c", "feature"], repo)
        try Data("theirs\r\n".utf8).write(to: url)
        try await commit(peer, "feature\n", "theirs", repo)
        try await git(["switch", "main"], repo)
        try Data("ours\r\n".utf8).write(to: url)
        try await commit(peer, "main\n", "ours", repo)
        try await git(MergeType.noCommit.arguments + ["feature"], repo, allowed: [1])
        let doc = try await ConflictDocument.load(path: path, in: repo)
        let original = try Data(contentsOf: url)
        try Data("external edit\r\n".utf8).write(to: url)
        do {
            try await doc.save(choices: [0: [.theirs]], in: repo)
            XCTFail("Overwrote an external edit")
        } catch { XCTAssertEqual(try Data(contentsOf: url), Data("external edit\r\n".utf8)) }
        try original.write(to: url)
        try await doc.save(choices: [0: [.theirs, .ours]], in: repo)
        let staged = try await Git.run(["show", ":" + path], in: repo).data
        XCTAssertEqual(staged, Data("theirs\r\nours\r\n".utf8))
        let mode = try await git(["--literal-pathspecs", "ls-files", "-s", "--", path], repo)
        XCTAssertTrue(mode.hasPrefix("100755 "), mode)
        let remaining = try await status(repo)
        XCTAssertEqual(remaining.conflicts.map(\.path), [peer])
        // 即便原始文本又出现，已解决的索引也不能被旧弹窗重新写入。
        try original.write(to: url)
        do {
            try await doc.save(choices: [0: [.ours]], in: repo)
            XCTFail("Reused a resolved index")
        } catch { XCTAssertEqual(try Data(contentsOf: url), original) }
    }

    @MainActor
    func testRevertMergeSecondParentAndContinue() async throws {
        let repo = try await makeRepo()
        try await commit("file", "base\n", "base", repo)
        try await git(["switch", "-c", "side"], repo)
        let side = try await commit("side", "preserve\n", "side", repo)
        try await git(["switch", "main"], repo)
        try await commit("file", "main\n", "main edit", repo)
        try await git(MergeType.noFastForward.arguments + ["side"], repo)
        let merge = try await git(["rev-parse", "HEAD"], repo)
        let before = try await commit("file", "later\n", "later", repo)
        let model = RepositoryModel(info: try await RepositoryInfo.resolve(repo.path))
        await model.refresh()
        let target = try XCTUnwrap(model.commits.first { $0.sha == merge })
        XCTAssertEqual(target.parents[1], side)
        await model.revert(target, mainline: 2, commitChanges: true)
        XCTAssertNil(model.failure)
        XCTAssertEqual(model.mergeState?.kind, .revert)
        let file = try XCTUnwrap(model.conflictedFiles.first)
        XCTAssertEqual(file.path, "file")
        let stage3 = try await git(["show", ":3:file"], repo)
        XCTAssertEqual(stage3, "base")
        await model.resolve(file, using: .theirs)
        XCTAssertNil(model.failure)
        // hook 阻止继续时保留报错，解决后可直接重试。
        let hooks = try makeDirectory()
        try write("#!/bin/sh\necho hook-blocked >&2\nexit 1\n", "pre-commit", hooks)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hooks.appendingPathComponent("pre-commit").path)
        try await git(["config", "core.hooksPath", hooks.path], repo)
        await model.continueOperation()
        XCTAssertTrue(model.failure?.message.contains("hook-blocked") == true)
        XCTAssertEqual(model.headSHA, before)
        model.failure = nil
        try await git(["config", "core.hooksPath", "/dev/null"], repo)
        await model.continueOperation()
        XCTAssertNil(model.failure)
        XCTAssertNil(model.mergeState)
        XCTAssertTrue(model.status.isEmpty)
        let result = try await git(["rev-parse", "HEAD^{tree}", "HEAD^"], repo)
        let expected = try await git(["rev-parse", side + "^{tree}", before], repo)
        XCTAssertEqual(result, expected)
    }

    func testModifyDeleteChoosesMissingIndexStage() async throws {
        let repo = try await makeRepo()
        try await commit("file", "base", "base", repo)
        try await git(["switch", "-c", "delete"], repo)
        try await git(["rm", "file"], repo)
        try await git(["commit", "-m", "delete"], repo)
        try await git(["switch", "main"], repo)
        try await commit("file", "modified", "edit", repo)
        try await git(MergeType.default.arguments + ["delete"], repo, allowed: [1])
        try await ConflictDocument.resolve(path: "file", using: .theirs, in: repo)
        let removed = try await status(repo)
        XCTAssertTrue(removed.conflicts.isEmpty)
        XCTAssertEqual(removed.staged.first?.kind, .deleted)
        XCTAssertNil(read("file", repo))
        try await git(GitCommand.abortOperation(.merge), repo)
        try await git(MergeType.default.arguments + ["delete"], repo, allowed: [1])
        try await ConflictDocument.resolve(path: "file", using: .ours, in: repo)
        let kept = try await status(repo)
        XCTAssertTrue(kept.isEmpty)
        XCTAssertEqual(read("file", repo), "modified")
    }

    func testRebaseOptions() async throws {
        let repo = try await makeRepo()
        try await commit("a.txt", "base\n", "base", repo)
        try await git(["switch", "-q", "-c", "upstream"], repo)
        let upstream = try await commit("u.txt", "u\n", "upstream", repo)
        try await git(["switch", "-q", "main"], repo)
        try await commit("m.txt", "m\n", "m1", repo)
        try await git(["branch", "dependent"], repo)
        try await commit("m.txt", "m2\n", "m2", repo)
        try write("dirty\n", "a.txt", repo)

        try await git(GitCommand.rebase(onto: "upstream", updateRefs: true, autostash: true), repo)
        let v35 = try await subjects(repo)
        XCTAssertEqual(v35, ["m2", "m1", "upstream", "base"])
        XCTAssertEqual(read("a.txt", repo), "dirty\n")
        // Update dependent branches：dependent 跟着移到新的 m1 上。
        let v36 = try await git(["log", "-1", "--format=%s", "dependent"], repo)
        XCTAssertEqual(v36, "m1")
        let v37 = try await git(["merge-base", "--is-ancestor", upstream, "dependent"], repo, allowed: [0, 1])
        XCTAssertEqual(v37, "")
    }

    func testInteractiveRebase() async throws {
        let repo = try await makeRepo()
        let base = try await commit("a.txt", "0\n", "base", repo)
        try await commit("1.txt", "1\n", "one", repo)
        try await commit("2.txt", "2\n", "two", repo)
        try await commit("3.txt", "3\n", "three", repo)
        try await commit("4.txt", "4\n", "four", repo)
        try await commit("5.txt", "5\n", "five", repo)

        let plan = try await InteractiveRebase.load(base: base, in: repo)
        var items = plan.items
        XCTAssertEqual(items.map(\.subject), ["one", "two", "three", "four", "five"])

        // 校验：第一条不能 squash，reword 不能为空。
        var invalid = items
        invalid[0].action = .squash
        XCTAssertNotNil(InteractiveRebase.validate(invalid))
        invalid = items
        invalid[1].action = .reword
        invalid[1].newMessage = "  "
        XCTAssertNotNil(InteractiveRebase.validate(invalid))

        // one: reword（多行说明、带单引号）；two: fixup 进 one；three: drop；five 移到 four 前面并 squash 进 four。
        items[0].action = .reword
        items[0].newMessage = "one renamed's\n\nbody line"
        items[1].action = .fixup
        items[2].action = .drop
        let five = items[4]
        items.remove(at: 4)
        items.insert(five, at: 3)
        items[4].action = .squash
        XCTAssertNil(InteractiveRebase.validate(items))

        try await InteractiveRebase.run(items, plan: plan, updateRefs: false, in: repo)
        XCTAssertNil(OperationState.detect(gitDirectory: repo.appendingPathComponent(".git")))
        // 结果：base、one（reword 并吸收 two）、five（吸收 four）。
        let reworded = try await git(["log", "--format=%B", "-1", "HEAD~1"], repo)
        XCTAssertEqual(reworded, "one renamed's\n\nbody line")
        let count = try await git(["rev-list", "--count", "HEAD"], repo)
        XCTAssertEqual(count, "3")
        let firstFiles = try await git(["show", "--name-only", "--format=", "HEAD~1"], repo)
        XCTAssertEqual(firstFiles, "1.txt\n2.txt")
        XCTAssertNil(read("3.txt", repo))
        let squashed = try await git(["log", "-1", "--format=%B"], repo)
        XCTAssertTrue(squashed.hasPrefix("five") && squashed.contains("four"), squashed)
        XCTAssertFalse(squashed.contains("#"), squashed)
        let lastFiles = try await git(["show", "--name-only", "--format=", "HEAD"], repo)
        XCTAssertEqual(lastFiles, "4.txt\n5.txt")

        // edit 停下：处于 rebase 状态，Continue 后完成。
        let nextPlan = try await InteractiveRebase.load(base: base, in: repo)
        var again = nextPlan.items
        again[0].action = .edit
        try? await InteractiveRebase.run(again, plan: nextPlan, updateRefs: false, in: repo)
        let gitDir = repo.appendingPathComponent(".git")
        XCTAssertEqual(OperationState.detect(gitDirectory: gitDir)?.kind, .rebase)
        try await git(GitCommand.continueOperation(.rebase)!, repo)
        XCTAssertNil(OperationState.detect(gitDirectory: gitDir))
    }

    func testInteractiveRebaseRejectsStalePlan() async throws {
        let repo = try await makeRepo()
        try await commit("a", "0", "base", repo)
        try await git(["tag", "base"], repo)
        try await commit("a", "1", "first", repo)
        try await commit("a", "2", "second", repo)
        func mustReject(_ plan: InteractiveRebase.Plan, _ items: [RebaseItem]) async throws {
            let head = try await git(["rev-parse", "HEAD"], repo)
            do {
                try await InteractiveRebase.run(items, plan: plan, updateRefs: true, in: repo)
                XCTFail("Expected a stale or incomplete plan to be rejected")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("Reopen Interactive Rebase"), error.localizedDescription)
            }
            let after = try await git(["rev-parse", "HEAD"], repo)
            XCTAssertEqual(after, head)
            XCTAssertNil(OperationState.detect(gitDirectory: repo.appendingPathComponent(".git")))
        }

        let original = try await InteractiveRebase.load(base: "base", in: repo)
        try await commit("outside.txt", "external change", "outside", repo)
        try await mustReject(original, original.items)
        XCTAssertEqual(read("outside.txt", repo), "external change")

        let current = try await InteractiveRebase.load(base: "base", in: repo)
        try await mustReject(current, Array(current.items.dropLast()))
        try await git(["switch", "-qc", "same-tip"], repo)
        try await mustReject(current, current.items)
        try await git(["switch", "-q", "main"], repo)
        try await git(["tag", "-f", "base", "HEAD^"], repo)
        try await mustReject(current, current.items)
    }

    func testInteractiveRebasePreservesDependentRefsAfterReordering() async throws {
        let repo = try await makeRepo()
        let base = try await commit("base", "0", "base", repo)
        let first = try await commit("first", "1", "first", repo)
        try await git(["branch", "dependent", first], repo)
        try await git(["branch", "other-dependent", first], repo)
        try await git(["branch", "held", first], repo)
        let linked = try makeDirectory()
        try await git(["worktree", "add", linked.path, "held"], repo)
        try await commit("second", "2", "second", repo)
        try await git(["config", "rebase.abbreviateCommands", "true"], repo)
        let plan = try await InteractiveRebase.load(base: base, in: repo)
        var items = Array(plan.items.reversed())
        items[1].action = .reword
        items[1].newMessage = "new first"
        try await InteractiveRebase.run(items, plan: plan, updateRefs: true, in: repo)
        let shas = try await git(["rev-parse", "HEAD", "dependent", "other-dependent", "held"], repo)
            .split(separator: "\n").map(String.init)
        XCTAssertEqual(shas, [shas[0], shas[0], shas[0], first])
        XCTAssertNotEqual(shas[0], first)
        let history = try await subjects(repo, base + "..HEAD")
        XCTAssertEqual(history, ["new first", "second"])
    }

    func testFormatPatchAndApply() async throws {
        let repo = try await makeRepo()
        try await commit("a.txt", "1\n", "one", repo)
        let sha = try await commit("a.txt", "1\n2\n", "two", repo)
        let patch = try await git(GitCommand.formatPatch(sha), repo) + "\n"
        XCTAssertTrue(patch.contains("Subject: [PATCH] two"))
        try await git(["reset", "-q", "--hard", "HEAD~1"], repo)
        try await git(GitCommand.applyPatch, repo, input: patch)
        XCTAssertEqual(read("a.txt", repo), "1\n2\n")
    }

    // MARK: - 储藏

    func testInspectStashSeparatesIndexWorktreeAndUntrackedFiles() async throws {
        let repo = try await makeRepo()
        try await commit("sample", "base\n", "base", repo)
        try await git(["mv", "sample", "renamed"], repo)
        try write("worktree\n", "renamed", repo)
        let binary = repo.appendingPathComponent("file[1].bin")
        try Data([0, 159, 2]).write(to: binary)
        try await git(["stash", "push", "-u", "-m", "Inspect"], repo)
        let out = try await git(["stash", "list", "--format=" + StashParser.format], repo)
        let entry = try XCTUnwrap(StashParser.parse(out).first)
        // Newer entries may change the reflog index while the original inspector stays open.
        try write("later\n", "sample", repo)
        try await git(["stash", "push", "-m", "Later"], repo)
        let files = try await StashFile.load(entry, in: repo)
        XCTAssertEqual(files.map(\.group), [.staged, .unstaged, .untracked])
        XCTAssertEqual(files[0].file.oldPath, "sample")
        XCTAssertEqual(files[0].file.path, "renamed")
        let tracked = try await files[1].source(in: repo).preview()
        XCTAssertTrue(tracked.contains { $0.kind == .added && $0.text.contains("worktree") })
        let untracked = try await files[2].source(in: repo).preview()
        XCTAssertTrue(untracked.contains { $0.text.contains("Binary") })
    }

    func testStash() async throws {
        let repo = try await makeRepo()
        try await commit("a.txt", "1\n", "one", repo)
        try await commit("b.txt", "1\n", "one b", repo)
        try write("2\n", "a.txt", repo)
        try write("2\n", "b.txt", repo)
        try write("new\n", "new.txt", repo)

        // Stash 选中文件：只储藏 a.txt。
        try await git(GitCommand.stash(message: "only a", withPaths: true), repo, input: ":(literal)a.txt")
        XCTAssertEqual(read("a.txt", repo), "1\n")
        XCTAssertEqual(read("b.txt", repo), "2\n")

        // Stage new files：先暂存新文件，储藏时一并带走。
        try await git(["add", "--", "new.txt"], repo)
        try await git(GitCommand.stash(message: "rest", withPaths: false), repo)
        let v43 = try await status(repo)
        XCTAssertEqual(v43, WorkingStatus())

        var stashes = StashParser.parse(try await git(["stash", "list", "--format=" + StashParser.format], repo))
        XCTAssertEqual(stashes.map(\.title), ["rest", "only a"])
        XCTAssertEqual(stashes.map(\.index), [0, 1])

        // 原地改名后，条目保留原 SHA 和顺序。
        let shas = stashes.map(\.sha)
        try await StashRename.run(stashes[1], message: "renamed", in: repo)
        stashes = StashParser.parse(try await git(["stash", "list", "--format=" + StashParser.format], repo))
        XCTAssertEqual(stashes.map(\.sha), shas)
        XCTAssertEqual(stashes.map(\.message), ["On main: rest", "renamed"])

        // Apply（保留） / Apply + Delete stash after applying（pop）/ Delete。
        try await git(GitCommand.stashApply("stash@{1}"), repo)
        XCTAssertEqual(read("a.txt", repo), "2\n")
        let listed = try await git(["stash", "list", "--format=" + StashParser.format], repo)
        XCTAssertEqual(StashParser.parse(listed).count, 2)
        try await git(["checkout", "--", "a.txt"], repo)
        try await git(GitCommand.stashPop("stash@{0}"), repo)
        XCTAssertEqual(read("new.txt", repo), "new\n")
        XCTAssertEqual(read("b.txt", repo), "2\n")
        try await git(GitCommand.stashDrop("stash@{0}"), repo)
        let v44 = try await git(["stash", "list"], repo)
        XCTAssertEqual(v44, "")
    }

    func testRenameStashThroughLinkedWorktreeAndRejectChangedStack() async throws {
        let repo = try await makeRepo()
        try await commit("a", "base", "base", repo)
        let linked = try makeDirectory()
        try await git(["worktree", "add", "-b", "linked", linked.path], repo)
        let log = repo.appendingPathComponent(".git/logs/refs/stash")
        func entries() async throws -> [StashEntry] {
            StashParser.parse(try await git(["stash", "list", "--format=" + StashParser.format], linked))
        }
        try write("one", "a", repo)
        try await git(["stash", "push", "-m", "one"], repo)
        let only = try await entries()[0]
        try FileManager.default.setAttributes([.posixPermissions: 0o660], ofItemAtPath: log.path)
        let previous = try String(contentsOf: log, encoding: .utf8)
        try await StashRename.run(only, message: "first label", in: linked)
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8),
                       previous.replacingOccurrences(of: "\tOn main: one\n", with: "\tfirst label\n"))
        let attributes = try FileManager.default.attributesOfItem(atPath: log.path)
        XCTAssertEqual(attributes[.posixPermissions] as? NSNumber, 0o660)
        let selected = try await entries()[0]
        try write("two", "a", repo)
        try await git(["stash", "push", "-m", "two"], repo)
        let original = try Data(contentsOf: log)
        do {
            try await StashRename.run(selected, message: "stale", in: linked)
            XCTFail("Renaming an entry whose index changed should fail")
        } catch { XCTAssertTrue(error.localizedDescription.contains("stash list changed")) }
        XCTAssertEqual(try Data(contentsOf: log), original)
        let top = try await entries()[0]
        for path in [".git/refs/stash.lock", ".git/logs/refs/stash.lock"] {
            let lock = repo.appendingPathComponent(path)
            let marker = Data("other process".utf8)
            try marker.write(to: lock)
            do {
                try await StashRename.run(top, message: "locked", in: linked)
                XCTFail("Existing lock should prevent a rename")
            } catch { }
            XCTAssertEqual(try Data(contentsOf: lock), marker)
            XCTAssertEqual(try Data(contentsOf: log), original)
            try FileManager.default.removeItem(at: lock)
        }
        try await StashRename.run(top, message: "second label", in: linked)
        let renamed = try await entries()
        XCTAssertEqual(renamed.map(\.sha), [top.sha, only.sha])
        XCTAssertEqual(renamed.map(\.message), ["second label", "first label"])
    }

    // MARK: - 本地改动

    func testDiscardAndCompare() async throws {
        let repo = try await makeRepo()
        let first = try await commit("a.txt", "1\n", "one", repo)
        try await commit("b.txt", "b\n", "two", repo)
        // a.txt 有暂存和未暂存两层改动：Discard 只丢弃未暂存的部分。
        try write("staged\n", "a.txt", repo)
        try await git(["add", "a.txt"], repo)
        try write("unstaged\n", "a.txt", repo)
        try FileManager.default.removeItem(at: repo.appendingPathComponent("b.txt"))
        try await git(GitCommand.discardUnstaged, repo, input: ":(literal)a.txt\0:(literal)b.txt")
        XCTAssertEqual(read("a.txt", repo), "staged\n")
        XCTAssertEqual(read("b.txt", repo), "b\n")
        let v45 = try await status(repo).staged.map(\.path)
        XCTAssertEqual(v45, ["a.txt"])
        let v46 = try await status(repo).unstaged.isEmpty
        XCTAssertTrue(v46)

        // Compare to Local Changes：first 与工作区的差异包含 a.txt（工作区改动）和 b.txt（之后的提交）。
        let files = NameStatusParser.parse(try await Git.run(GitCommand.diffNameStatus(base: first), in: repo).data)
        XCTAssertEqual(files.map(\.path), ["a.txt", "b.txt"])
        XCTAssertEqual(files.map(\.kind), [.modified, .added])
        let diff = try await git(GitCommand.diffFile(base: first, paths: ["a.txt"]), repo)
        XCTAssertTrue(diff.contains("+staged"))
    }

    // MARK: - Worktree

    func testWorktrees() async throws {
        let repo = try await makeRepo()
        let first = try await commit("a.txt", "1\n", "one", repo)
        try await git(["branch", "feature"], repo)
        let parent = try makeDirectory()

        // 检出已有分支。
        let featurePath = parent.appendingPathComponent("repo-feature").path
        try await git(GitCommand.addWorktree(path: featurePath, branch: "feature"), repo)
        // 新建分支（从提交开始）。
        // 默认位置在 “仓库名-worktrees/” 下，git 会创建中间目录。
        let newPath = WorktreeParser.defaultPath(mainWorktree: repo.path, branch: "topic/new")
        directories.append(URL(fileURLWithPath: newPath).deletingLastPathComponent())
        try await git(GitCommand.addWorktree(path: newPath, newBranch: "topic/new", start: first, track: false), repo)
        let newBranch = try await git(["-C", newPath, "branch", "--show-current"], repo)
        XCTAssertEqual(newBranch, "topic/new")

        var list = WorktreeParser.parse(try await Git.run(WorktreeParser.arguments, in: repo).data)
        XCTAssertEqual(list.count, 3)
        XCTAssertTrue(list[0].isMain)
        XCTAssertEqual(list[0].branch, "main")
        let feature = try XCTUnwrap(list.first { $0.branch == "feature" })
        XCTAssertEqual(feature.head, first)
        XCTAssertTrue(list.contains { $0.branch == "topic/new" })
        XCTAssertEqual(URL(fileURLWithPath: feature.path).resolvingSymlinksInPath().path,
                       URL(fileURLWithPath: featurePath).resolvingSymlinksInPath().path)
        XCTAssertEqual(feature.name, "repo-feature")

        // 已在别处检出的分支不能再检出。
        do {
            try await git(GitCommand.addWorktree(path: parent.appendingPathComponent("dup").path, branch: "feature"), repo)
            XCTFail("a branch checked out in another worktree must be refused")
        } catch is GitError {}

        // 有改动时 remove 失败，--force 才能删除。
        try write("dirty\n", "a.txt", URL(fileURLWithPath: featurePath))
        do {
            try await git(GitCommand.removeWorktree(path: featurePath, force: false), repo)
            XCTFail("dirty worktree must not be removed without force")
        } catch is GitError {}
        try await git(GitCommand.removeWorktree(path: featurePath, force: true), repo)
        XCTAssertFalse(FileManager.default.fileExists(atPath: featurePath))
        try await git(GitCommand.removeWorktree(path: newPath, force: false), repo)

        // 目录被手动删掉的工作树标为 prunable，prune 后从列表消失。
        let gonePath = parent.appendingPathComponent("repo-gone").path
        try await git(GitCommand.addWorktree(path: gonePath, branch: "feature"), repo)
        try FileManager.default.removeItem(atPath: gonePath)
        list = WorktreeParser.parse(try await Git.run(WorktreeParser.arguments, in: repo).data)
        XCTAssertEqual(list.last?.isPrunable, true)
        try await git(GitCommand.pruneWorktrees, repo)
        list = WorktreeParser.parse(try await Git.run(WorktreeParser.arguments, in: repo).data)
        XCTAssertEqual(list.map(\.branch), ["main"])
        // 分支本身保留。
        let branches = try await git(["branch", "--format=%(refname:short)"], repo)
        XCTAssertEqual(branches, "feature\nmain\ntopic/new")
    }

    func testWorktreeFromRemoteBranchTracks() async throws {
        let bare = try makeDirectory()
        try await git(["init", "-q", "--bare", "-b", "main"], bare)
        let repo = try await makeRepo()
        try await commit("a.txt", "1\n", "one", repo)
        try await git(["remote", "add", "origin", bare.path], repo)
        try await git(["push", "-q", "origin", "main:refs/heads/feature/remote"], repo)
        try await git(["fetch", "-q", "origin"], repo)
        let path = try makeDirectory().appendingPathComponent("wt").path
        try await git(GitCommand.addWorktree(path: path, newBranch: "feature/remote", start: "origin/feature/remote", track: true), repo)
        let upstream = try await git(["for-each-ref", "--format=%(upstream:short)", "refs/heads/feature/remote"], repo)
        XCTAssertEqual(upstream, "origin/feature/remote")
    }

    func testWorktreeParserAndDefaultPath() {
        let raw = "worktree /r/app\0HEAD aaa\0branch refs/heads/main\0\0worktree /r/app-x\0HEAD bbb\0detached\0locked\0\0"
            + "worktree /r/gone\0HEAD ccc\0branch refs/heads/f/y\0prunable gitdir file points to non-existent location\0\0"
        let list = WorktreeParser.parse(Data(raw.utf8))
        XCTAssertEqual(list.map(\.path), ["/r/app", "/r/app-x", "/r/gone"])
        XCTAssertEqual(list.map(\.isMain), [true, false, false])
        XCTAssertNil(list[1].branch)
        XCTAssertTrue(list[1].isLocked)
        XCTAssertTrue(list[2].isPrunable)
        XCTAssertEqual(list[2].branch, "f/y")
        XCTAssertEqual(WorktreeParser.defaultPath(mainWorktree: "/r/app", branch: "feature/x"), "/r/app-worktrees/feature-x")
    }

    // MARK: - 纯函数

    func testRefNameValidation() {
        for valid in ["feature/x", "fix-1", "中文分支", "a.b", "v1.0"] { XCTAssertNil(RefName.validationError(valid), valid) }
        for invalid in ["", "-x", "a b", "a..b", "a/", "/a", "a//b", "a.lock", "a/.b", "a@{1}", "a~1", "a^", "a:b", "a?", "a*",
                        "a[", "a\\b", "@", "a."] {
            XCTAssertNotNil(RefName.validationError(invalid), invalid)
        }
    }

    func testRefNameMatchesGit() async throws {
        let repo = try await makeRepo()
        for name in ["feature/x", "a..b", "a b", "a.lock", "x/.y", "ok-1", "a@{b"] {
            let output = try await Git.run(["check-ref-format", "--branch", name], in: repo, allowedStatus: [0, 1, 128])
            XCTAssertEqual(RefName.validationError(name) == nil, output.status == 0, name)
        }
    }

    func testIgnoreRules() {
        XCTAssertEqual(IgnoreRule.file("dir/a.txt"), "/dir/a.txt")
        XCTAssertEqual(IgnoreRule.file("#weird[1].txt"), "/\\#weird\\[1\\].txt")
        XCTAssertEqual(IgnoreRule.fileExtension("dir/a.txt"), "*.txt")
        XCTAssertNil(IgnoreRule.fileExtension("Makefile"))
    }

    func testAppendIgnorePreservesBytesAndReportsReadErrors() async throws {
        let repo = try await makeRepo()
        let url = repo.appendingPathComponent(".gitignore")
        try IgnoreRule.append("/new", toFile: url)
        XCTAssertEqual(try Data(contentsOf: url), Data("/new\n".utf8))
        let old = Data([35, 32, 0xe9, 13, 10]) + Data("/dist/\r\n*.generated".utf8)
        try old.write(to: url)
        try IgnoreRule.append("/new", toFile: url)
        try IgnoreRule.append("*.generated", toFile: url)
        try IgnoreRule.append("/new", toFile: url)
        XCTAssertEqual(try Data(contentsOf: url), old + Data("\r\n/new\r\n".utf8))
        let ignored = try await git(["check-ignore", "dist/a", "a.generated", "new"], repo)
        XCTAssertEqual(ignored, "dist/a\na.generated\nnew")
        try FileManager.default.removeItem(at: url)
        let target = repo.appendingPathComponent("other")
        try old.write(to: target)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        XCTAssertThrowsError(try IgnoreRule.append("/new", toFile: url))
        XCTAssertEqual(try Data(contentsOf: target), old)
    }

    func testIgnoreRuleMatchesGit() async throws {
        let repo = try await makeRepo()
        try write("x\n", "dir/#weird[1].txt", repo)
        try write("x\n", "keep.txt", repo)
        try write("/" + "dir/" + IgnoreRule.escape("#weird[1].txt") + "\n", ".gitignore", repo)
        let untracked = try await status(repo).unstaged.map(\.path)
        XCTAssertEqual(untracked, [".gitignore", "keep.txt"])
    }

    func testStashTitle() {
        let entry = StashEntry(ref: "stash@{3}", sha: "x", date: Date(), message: "WIP on main: abc123 subject")
        XCTAssertEqual(entry.index, 3)
        XCTAssertEqual(entry.title, "abc123 subject")
        XCTAssertEqual(StashEntry(ref: "stash@{0}", sha: "x", date: Date(), message: "On feature/x: msg").title, "msg")
    }
}
