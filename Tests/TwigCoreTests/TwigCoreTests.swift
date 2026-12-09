import XCTest
@testable import TwigCore

final class TwigCoreTests: XCTestCase {
    func testStatusParser() {
        let raw = "M  staged.txt\0 M src/edit.swift\0MM both.txt\0R  new.txt\0old.txt\0?? 中文/新文件.md\0UU conflict.txt\0 D gone.txt\0"
        let status = StatusParser.parse(Data(raw.utf8))
        XCTAssertEqual(status.staged.map(\.path), ["both.txt", "new.txt", "staged.txt"])
        XCTAssertEqual(status.staged.first { $0.path == "new.txt" }?.oldPath, "old.txt")
        XCTAssertEqual(status.staged.first { $0.path == "new.txt" }?.kind, .renamed)
        XCTAssertEqual(status.unstaged.map(\.path), ["中文/新文件.md", "both.txt", "conflict.txt", "gone.txt", "src/edit.swift"])
        XCTAssertEqual(status.unstaged.first { $0.path == "conflict.txt" }?.kind, .conflicted)
        XCTAssertEqual(status.unstaged.first { $0.path == "gone.txt" }?.kind, .deleted)
        XCTAssertEqual(status.changedPathCount, 7)
    }

    func testRefParser() {
        let text = [
            "refs/heads/master\u{1f}origin/master\u{1f}behind 3\u{1f} \u{1f}aaa\u{1f}",
            "refs/heads/feature/x\u{1f}origin/feature/x\u{1f}ahead 1, behind 2\u{1f}*\u{1f}bbb\u{1f}",
            "refs/heads/old\u{1f}origin/old\u{1f}gone\u{1f} \u{1f}ccc\u{1f}",
            "refs/remotes/origin/HEAD\u{1f}\u{1f}\u{1f} \u{1f}ddd\u{1f}refs/remotes/origin/feature/x",
            "refs/remotes/origin/feature/x\u{1f}\u{1f}\u{1f} \u{1f}eee\u{1f}",
        ].joined(separator: "\n")
        let refs = RefParser.parse(text)
        XCTAssertEqual(refs.map(\.name), ["master", "feature/x", "old", "origin/feature/x"])
        XCTAssertEqual(refs[0].behind, 3)
        XCTAssertTrue(refs[1].isHead)
        XCTAssertEqual(refs[1].ahead, 1)
        XCTAssertEqual(refs[1].behind, 2)
        XCTAssertTrue(refs[2].upstreamGone)
        XCTAssertEqual(refs[3].remote, "origin")
        XCTAssertEqual(refs[3].branchName, "feature/x")
    }

    func testLogParserAndRefLabels() {
        let record = ["a1", "p1 p2", "Conlin", "c@x", "1700000000", "HEAD -> refs/heads/main, refs/remotes/origin/main, refs/remotes/origin/HEAD, tag: refs/tags/v1, refs/heads/dev", "【Feature】标题"]
            .joined(separator: "\u{1f}")
        let commits = LogParser.parse(Data((record + "\0").utf8), remoteRefs: ["refs/remotes/origin/main"])
        XCTAssertEqual(commits.count, 1)
        XCTAssertEqual(commits[0].parents, ["p1", "p2"])
        XCTAssertEqual(commits[0].subject, "【Feature】标题")
        XCTAssertEqual(commits[0].refs, [
            RefLabel(name: "main", kind: .head), RefLabel(name: "origin/main", kind: .remote),
            RefLabel(name: "v1", kind: .tag), RefLabel(name: "dev", kind: .local),
        ])
    }

    func testCommitBodyAndSubjectPrefix() {
        let withBody = ["a1", "", "A", "a@x", "1700000000", "", "fix(EP-1): crash", "Details\n"].joined(separator: "\u{1f}")
        let without = ["b1", "", "A", "a@x", "1700000000", "", "【Feature】x: y", "\n"].joined(separator: "\u{1f}")
        let commits = LogParser.parse(Data((withBody + "\0" + without + "\0").utf8))
        XCTAssertEqual(commits.map(\.hasBody), [true, false])
        XCTAssertEqual(commits[0].subject, "fix(EP-1): crash")
        XCTAssertEqual(commits[0].subjectPrefixLength, "fix(EP-1): ".count)
        XCTAssertEqual(commits[1].subjectPrefixLength, 0)
    }

    func testGraphUsedColumns() {
        let commits = [("m", ["a", "b"]), ("b", ["a"]), ("a", [])].map { sha, parents in
            Commit(sha: sha, parents: parents, author: "", email: "", date: Date(), refs: [], subject: sha)
        }
        let rows = CommitGraph.layout(commits).rows
        XCTAssertEqual(rows.map(\.usedColumns), [2, 2, 2])
    }

    func testConflictParseAndResolve() {
        let text = "a\n<<<<<<< HEAD\nmine\n||||||| base\nold\n=======\ntheirs\n>>>>>>> feature\nb\n"
        let file = ConflictFile.parse(text)
        XCTAssertEqual(file.conflictCount, 1)
        XCTAssertEqual(file.segments[1], .conflict(ours: ["mine"], theirs: ["theirs"]))
        XCTAssertNil(file.resolved([:]))
        XCTAssertEqual(file.resolved([0: [.theirs]]), "a\ntheirs\nb\n")
        XCTAssertEqual(file.resolved([0: [.ours, .theirs]]), "a\nmine\ntheirs\nb\n")
    }

    func testConflictMarkerBoundaries() {
        let text = "before\n<<<<<<< HEAD\n======= ordinary text\n=======\nother\n>>>>>>> topic\nafter"
        XCTAssertEqual(ConflictFile.parse(text).resolved([0: [.ours]]), "before\n======= ordinary text\nafter")
        let broken = text + "\n<<<<<<< HEAD\nx\n||||||| base\noriginal"
        let parsed = ConflictFile.parse(broken)
        XCTAssertTrue(parsed.hasMalformedMarkers)
        XCTAssertNil(parsed.resolved([0: [.ours]]))
        let empty = ConflictFile.parse("<<<<<<< HEAD\n=======\nadded\n>>>>>>> topic\n")
        XCTAssertEqual(empty.resolved([0: [.ours]]), "")
    }

    func testLiteralStatusPathsAndNestedCollapse() {
        let original = "\nold\n", renamed = "\nnew\n"
        let files = NameStatusParser.parse(Data(("R100\0" + original + "\0" + renamed + "\0").utf8))
        XCTAssertEqual(files.first?.oldPath, original)
        XCTAssertEqual(files.first?.path, renamed)
        let status = StatusParser.parse(Data("MM a/b/f\0 M a/g\0UU a/b/c/k\0?? root\0".utf8))
        let expanded = FileTree.rows(for: status.unstaged)
        for folders: Set<String> in [[], ["a"], ["a/b"], ["a", "a/b/c"], ["a/b", "unknown"]] {
            XCTAssertEqual(FileTree.visibleRows(expanded, collapsed: folders), FileTree.rows(for: status.unstaged, collapsed: folders))
        }
        let ids: Set<String> = ["S:a/b/f", "U:root", "U:a/b/f"]
        XCTAssertEqual(status.firstSelected(ids)?.id, "U:a/b/f")
        XCTAssertEqual(status.selected(ids, staged: true).map(\.id), ["S:a/b/f"])
    }

    func testMergeMessageAndConflictStatus() {
        XCTAssertEqual(MergeMessage.source(from: "Merge branch 'feature/x' into master\n\n# Conflicts:"), "feature/x")
        XCTAssertEqual(MergeMessage.source(from: "Merge remote-tracking branch 'origin/dev'"), "origin/dev")
        XCTAssertNil(MergeMessage.source(from: "Squashed commit of the following:"))
        let status = StatusParser.parse(Data("UU a.txt\0UD b.txt\0".utf8))
        XCTAssertEqual(status.unstaged.map(\.conflictCode), ["UU", "UD"])
        XCTAssertEqual(status.unstaged[1].conflictChange(ours: false), "deleted")
        XCTAssertEqual(status.unstaged[1].conflictChange(ours: true), "modified")
    }

    func testNameStatusParser() {
        let raw = "\nM\0a.txt\0R087\0old.txt\0new.txt\0A\0b/c.txt\0"
        let files = NameStatusParser.parse(Data(raw.utf8))
        XCTAssertEqual(files.map(\.path), ["a.txt", "b/c.txt", "new.txt"])
        XCTAssertEqual(files.last?.oldPath, "old.txt")
    }

    func testDiffParser() {
        let diff = """
        diff --git a/f.txt b/f.txt
        index 1..2 100644
        --- a/f.txt
        +++ b/f.txt
        @@ -10,3 +10,3 @@ func
         keep
        -"nextId": 404062,
        +"nextId": 404064,
         end
        \\ No newline at end of file

        """
        let lines = DiffParser.parse(diff)
        XCTAssertEqual(lines.map(\.kind), [.hunk, .context, .removed, .added, .context, .meta])
        XCTAssertEqual(lines[1].oldNumber, 10)
        XCTAssertEqual(lines[2].oldNumber, 11)
        XCTAssertNil(lines[2].newNumber)
        XCTAssertEqual(lines[3].newNumber, 11)
        XCTAssertEqual(lines[4].newNumber, 12)
        XCTAssertEqual(lines[2].highlight, 15..<16)
        XCTAssertEqual(lines[3].highlight, 15..<16)
    }

    func testCommitGraph() {
        func commit(_ sha: String, _ parents: [String]) -> Commit {
            Commit(sha: sha, parents: parents, author: "", email: "", date: Date(), refs: [], subject: sha)
        }
        // m 合并 b，b 与 a 都来自 r
        let commits = [commit("m", ["a", "b"]), commit("b", ["r"]), commit("a", ["r"]), commit("r", [])]
        let (rows, width) = CommitGraph.layout(commits)
        XCTAssertEqual(width, 2)
        XCTAssertEqual(rows.map(\.column), [0, 1, 0, 0])
        XCTAssertEqual(rows[0].after, ["a", "b"])
        XCTAssertEqual(rows[1].after, ["a", "r"])
        XCTAssertEqual(rows[2].after, ["r", "r"])
        XCTAssertEqual(rows[3].after, [])
    }

    func testMergeCollapse() {
        func commit(_ sha: String, _ parents: [String]) -> Commit {
            Commit(sha: sha, parents: parents, author: "", email: "", date: Date(), refs: [], subject: sha)
        }
        // m2 合并 x（x2 ← x1 ← base），m1 合并 y（y1 ← base，但 y1 还被分支 tip t 引用）
        let commits = [
            commit("m2", ["m1", "x2"]), commit("t", ["y1"]), commit("x2", ["x1"]), commit("m1", ["base", "y1"]),
            commit("x1", ["base"]), commit("y1", ["base"]), commit("base", []),
        ]
        let hidden = MergeCollapse.hiddenCommits(in: commits, collapsed: ["m2"])
        XCTAssertEqual(hidden, ["x2", "x1"])
        // y1 还有可见的子提交 t，折叠 m1 也不能隐藏它
        XCTAssertEqual(MergeCollapse.hiddenCommits(in: commits, collapsed: ["m1"]), [])
        XCTAssertEqual(MergeCollapse.hiddenCommits(in: commits, collapsed: ["m2"], protected: ["x2"]), [])
        let visible = MergeCollapse.visible(commits, hiding: hidden)
        XCTAssertEqual(visible.map(\.sha), ["m2", "t", "m1", "y1", "base"])
        XCTAssertEqual(visible.first?.parents, ["m1"])
        XCTAssertEqual(CommitGraph.layout(visible).rows.first?.after, ["m1"])
        XCTAssertEqual(MergeCollapse.reachable(from: "m1", in: commits), ["m1", "base", "y1"])
        XCTAssertEqual(MergeCollapse.reachable(from: "t", in: commits), ["t", "y1", "base"])
        XCTAssertEqual(MergeCollapse.reachable(from: "missing", in: commits), [])
    }

    func testFileTree() {
        let files = [
            FileChange(path: "src/components/a.vue", kind: .modified, staged: false),
            FileChange(path: "src/b.ts", kind: .added, staged: false),
            FileChange(path: "README.md", kind: .modified, staged: false),
        ]
        let rows = FileTree.rows(for: files)
        XCTAssertEqual(rows.map(\.name), ["src", "components", "a.vue", "b.ts", "README.md"])
        XCTAssertEqual(rows.map(\.depth), [0, 1, 2, 1, 0])
        XCTAssertEqual(FileTree.rows(for: files, collapsed: ["src"]).map(\.name), ["src", "README.md"])
    }

    func testBranchTree() {
        let refs = RefParser.parse([
            "refs/heads/master\u{1f}\u{1f}\u{1f} \u{1f}a\u{1f}",
            "refs/heads/feature/2026/x\u{1f}\u{1f}\u{1f}*\u{1f}b\u{1f}",
            "refs/remotes/origin/test\u{1f}\u{1f}\u{1f} \u{1f}c\u{1f}",
        ].joined(separator: "\n"))
        let local = BranchTree.local(refs)
        XCTAssertEqual(local.map(\.name), ["feature", "master"])
        XCTAssertEqual(local[0].children?.first?.children?.first?.ref?.name, "feature/2026/x")
        XCTAssertEqual(BranchTree.ancestorIDs(of: refs[1]), ["L:feature", "L:feature/2026"])
        let remotes = BranchTree.remotes(refs, remotes: ["origin"])
        XCTAssertEqual(remotes.first?.children?.first?.name, "test")
    }

    func testVersionAndRelease() throws {
        XCTAssertTrue(AppVersion("v1.0.10")! > AppVersion("1.0.9")!)
        XCTAssertTrue(AppVersion("1.1")! > AppVersion("1.0.5")!)
        XCTAssertEqual(AppVersion("1.0")!, AppVersion("1.0.0")!)
        XCTAssertNil(AppVersion("1.x"))
        let json = """
        {"tag_name":"v1.2.0","name":"Twig 1.2.0","body":"notes","html_url":"https://github.com/o/twig/releases/tag/v1.2.0",
         "draft":false,"prerelease":false,"assets":[{"name":"checksums.txt","browser_download_url":"https://x/c"},
         {"name":"Twig-1.2.0.zip","browser_download_url":"https://x/Twig-1.2.0.zip"}]}
        """
        let release = try ReleaseInfo.decode(Data(json.utf8))
        XCTAssertEqual(release.version?.description, "1.2.0")
        XCTAssertEqual(release.archive?.browserDownloadUrl.absoluteString, "https://x/Twig-1.2.0.zip")
        XCTAssertTrue(release.isNewer(than: "1.1.9"))
        XCTAssertFalse(release.isNewer(than: "1.2.0"))
        let pre = try ReleaseInfo.decode(Data(json.replacingOccurrences(of: "\"prerelease\":false", with: "\"prerelease\":true").utf8))
        XCTAssertFalse(pre.isNewer(than: "1.0.0"))
    }

    func testOpenRequest() throws {
        let url = try XCTUnwrap(URL(string: "twig://open?path=/tmp/a%20b&path=~/repo&window=current"))
        let request = try XCTUnwrap(OpenRequest(url: url))
        XCTAssertEqual(request.placement, .currentWindow)
        XCTAssertEqual(request.paths, ["/tmp/a b", NSHomeDirectory() + "/repo"])
        XCTAssertEqual(OpenRequest(url: request.url), request)
        XCTAssertEqual(OpenRequest(url: URL(string: "twig://open?path=/x")!)?.placement, .newWindow)
        XCTAssertNil(OpenRequest(url: URL(string: "twig://open")!))
        XCTAssertNil(OpenRequest(url: URL(string: "other://open?path=/x")!))
    }

    func testRepositoryTitle() {
        let main = RepositoryInfo(root: URL(fileURLWithPath: "/r/app"), gitDirectory: URL(fileURLWithPath: "/r/app/.git"),
                                  commonDirectory: URL(fileURLWithPath: "/r/app/.git"))
        XCTAssertEqual(main.title, "app")
        let worktree = RepositoryInfo(root: URL(fileURLWithPath: "/r/app-worktrees/EP-1"),
                                      gitDirectory: URL(fileURLWithPath: "/r/app/.git/worktrees/EP-1"),
                                      commonDirectory: URL(fileURLWithPath: "/r/app/.git"))
        XCTAssertEqual(worktree.title, "app: EP-1")
    }

    func testGitRoundTrip() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("twig-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await Git.run(["init", "-q", "-b", "main"], in: directory)
        try "hello\n".write(to: directory.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let info = try await RepositoryInfo.resolve(directory.path)
        XCTAssertEqual(info.root.resolvingSymlinksInPath().path, directory.resolvingSymlinksInPath().path)
        var status = StatusParser.parse(try await Git.run(["status", "--porcelain=v1", "-z", "--untracked-files=all"], in: directory).data)
        XCTAssertEqual(status.unstaged.map(\.kind), [.untracked])
        try await Git.run(["add", "-A"], in: directory)
        try await Git.run(["-c", "user.name=T", "-c", "user.email=t@t", "commit", "-q", "-F", "-"], in: directory, input: "第一次提交\n\n描述")
        status = StatusParser.parse(try await Git.run(["status", "--porcelain=v1", "-z"], in: directory).data)
        XCTAssertEqual(status, WorkingStatus())
        let log = LogParser.parse(try await Git.run(["log", "-z", "--decorate=full", "--format=" + LogParser.format], in: directory).data)
        XCTAssertEqual(log.first?.subject, "第一次提交")
        do {
            try await Git.run(["checkout", "no-such-branch"], in: directory)
            XCTFail("should throw")
        } catch let error as GitError {
            XCTAssertFalse(error.output.isEmpty)
        }
    }
}
