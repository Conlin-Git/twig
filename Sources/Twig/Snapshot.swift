import AppKit
import TwigCore

/// 开发自检：`Twig --snapshot 输出前缀 [--commits] [--select 路径前缀] [--sheet 名称] (twig://链接 | 仓库路径...)`
/// 走与外部打开相同的逻辑，加载后把每个窗口渲染为 `前缀-N.png`，并输出窗口/标签清单后退出。
/// 自检模式不激活应用，窗口放在屏幕外（无需屏幕录制权限，也不打扰当前使用）。
@MainActor
enum Snapshot {
    private(set) static var windowSize: NSSize?
    static func runIfRequested() -> Bool {
        var arguments = Array(CommandLine.arguments.dropFirst())
        guard let index = arguments.firstIndex(of: "--snapshot"), index + 1 < arguments.count else { return false }
        let output = arguments[index + 1]
        arguments.removeSubrange(index...(index + 1))
        // UserDefaults consumes this launch override; its value is not a repository path.
        if let appearance = arguments.firstIndex(of: "-TwigAppearance"), appearance + 1 < arguments.count {
            arguments.removeSubrange(appearance...(appearance + 1))
        }
        let commits = arguments.contains("--commits")
        if let index = arguments.firstIndex(of: "--size"), index + 1 < arguments.count {
            let dimensions = arguments[index + 1].split(separator: "x").compactMap { Int($0) }
            if dimensions.count == 2, (980...4096).contains(dimensions[0]), (600...2400).contains(dimensions[1]) {
                windowSize = NSSize(width: dimensions[0], height: dimensions[1])
            }
            arguments.removeSubrange(index...(index + 1))
        }
        var select: String?
        if let selectIndex = arguments.firstIndex(of: "--select"), selectIndex + 1 < arguments.count {
            select = arguments[selectIndex + 1]
            arguments.removeSubrange(selectIndex...(selectIndex + 1))
        }
        var filter: String?
        if let filterIndex = arguments.firstIndex(of: "--filter"), filterIndex + 1 < arguments.count {
            filter = arguments[filterIndex + 1]
            arguments.removeSubrange(filterIndex...(filterIndex + 1))
        }
        var collapse: String?
        if let collapseIndex = arguments.firstIndex(of: "--collapse"), collapseIndex + 1 < arguments.count {
            collapse = arguments[collapseIndex + 1]
            arguments.removeSubrange(collapseIndex...(collapseIndex + 1))
        }
        var sheet: String?
        if let sheetIndex = arguments.firstIndex(of: "--sheet"), sheetIndex + 1 < arguments.count {
            sheet = arguments[sheetIndex + 1]
            arguments.removeSubrange(sheetIndex...(sheetIndex + 1))
        }
        var mergeBranch: String?
        if let mergeIndex = arguments.firstIndex(of: "--merge"), mergeIndex + 1 < arguments.count {
            mergeBranch = arguments[mergeIndex + 1]
            arguments.removeSubrange(mergeIndex...(mergeIndex + 1))
        }
        AppDelegate.shared.quiet = true
        let targets = arguments.filter { !$0.hasPrefix("-") }
        let urls = targets.compactMap { $0.contains("://") ? URL(string: $0) : nil }
        let paths = targets.filter { !$0.contains("://") }
        if !paths.isEmpty { AppDelegate.shared.open(OpenRequest(paths: paths, placement: .newWindow)) }
        if !urls.isEmpty { AppDelegate.shared.application(NSApp, open: urls) }
        // 不给仓库时截空状态窗口；--about 额外截关于窗口。
        if targets.isEmpty { AppDelegate.shared.showWelcome(nil) }
        if arguments.contains("--about") { AboutWindowController.shared.show() }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            var fileWindows: [FileHistoryWindow] = []
            if CommandLine.arguments.contains("--exercise"), let repo = WorkspaceWindowController.all.first?.workspace.selected {
                await exercise(repo)
            }
            for controller in WorkspaceWindowController.all {
                guard let repo = controller.workspace.selected else { continue }
                if let mergeBranch, let ref = repo.branches.first(where: { $0.name == mergeBranch }) {
                    await repo.merge(repo.target(ref), type: .default)
                    if arguments.contains("--merge-exercise"), let file = repo.conflictedFiles.first {
                        await repo.resolve(file, using: .theirs)
                        print("  resolved \(file.path) with theirs: conflicts=\(repo.conflictedFiles.count) staged=\(repo.status.staged.map(\.path))")
                        await repo.commit()
                        let log = (try? await Git.run(["log", "-1", "--format=%P%n%B"], in: repo.directory).text) ?? ""
                        print("  after commit: merging=\(repo.isMerging) failure=\(repo.failure?.message ?? "none") log=\(log.replacingOccurrences(of: "\n", with: "⏎"))")
                    }
                    print("  merge \(mergeBranch): merging=\(repo.isMerging) conflicts=\(repo.conflictedFiles.map(\.path)) failure=\(repo.failure?.title ?? "none")")
                    repo.failure = nil
                }
                if commits { repo.section = .commits }
                if arguments.contains("--summary") { HistoryCommand.summary.perform(in: repo) }
                if arguments.contains("--tree") { HistoryCommand.tree.perform(in: repo) }
                if arguments.contains("--stash"), let stash = repo.stashes.first {
                    repo.sidebarSelection = "stash:" + stash.sha
                    repo.revealCommit(stash.sha)
                }
                if let collapse {
                    print("  collapse target '\(collapse)': commits=\(repo.commits.count) merges=\(repo.commits.filter { $0.parents.count > 1 }.map(\.subject))")
                    for commit in repo.commits where commit.parents.count > 1 && commit.subject.contains(collapse) { repo.toggleCollapse(commit) }
                }
                if let filter, let ref = repo.branches.first(where: { $0.name == filter }) {
                    repo.toggleFilter(ref)
                    repo.sidebarSelection = ref.fullName
                }
                let regular = repo.commits.filter { repo.stashesBySHA[$0.sha] == nil }
                switch sheet {
                case "ignore": repo.sheet = .ignore("*.md")
                case "reflog": repo.sheet = .reflog
                case "revisions": repo.sheet = .compareRevisions(nil)
                case "settings": repo.sheet = .repositoryTool(.settings)
                case "pull": repo.sheet = .pull
                case "push": repo.sheet = .push
                case "track": if let ref = repo.branches.first(where: \.isRemote) { repo.sheet = .checkoutRemote(ref) }
                case "mergetool": if let file = repo.conflictedFiles.first { repo.sheet = .mergeTool(file) }
                case "fetch": repo.sheet = .fetch
                case "worktree": repo.sheet = .newWorktree(nil)
                case let name? where name.hasPrefix("worktree:"):
                    if let ref = repo.branches.first(where: { $0.name == name.dropFirst(9) }) { repo.sheet = .newWorktree(ref) }
                case "stash": repo.sheet = .saveStash([])
                case "remote": repo.sheet = .remote(repo.remotes.first)
                case "newbranch": if let target = repo.headTarget { repo.sheet = .newBranch(target) }
                case "newtag": if let target = repo.headTarget { repo.sheet = .newTag(target) }
                case "reset": if let commit = regular.dropFirst().first { repo.sheet = .reset(commit) }
                case "cherrypick": if let commit = regular.first(where: { repo.currentBranchCommits?.contains($0.sha) == false }) {
                    repo.sheet = .cherryPick(commit)
                }
                case "revert": if let commit = regular.first(where: { $0.parents.count > 1 }) ?? regular.first { repo.sheet = .revert(commit) }
                case "irebase": if let commit = regular.dropFirst(3).first { repo.sheet = .interactiveRebase(repo.target(commit)) }
                case "compare": if let commit = regular.dropFirst().first { repo.sheet = .compare(commit) }
                case "applystash": if let stash = repo.stashes.first { repo.sheet = .applyStash(stash) }
                case let name? where name.hasPrefix("rebase:"):
                    if let ref = repo.branches.first(where: { $0.name == name.dropFirst(7) }) { repo.sheet = .rebase(repo.target(ref)) }
                case let name? where name.hasPrefix("delete:"):
                    if let ref = repo.branches.first(where: { $0.name == name.dropFirst(7) }) { repo.sheet = .deleteBranch(ref) }
                case let name? where name.hasPrefix("merge:"):
                    if let ref = repo.branches.first(where: { $0.name == name.dropFirst(6) }) { repo.sheet = .merge(repo.target(ref)) }
                default: break
                }
                if let select {
                    repo.selectedChangeIDs = Set(repo.status.all.filter { $0.path.hasPrefix(select) }.prefix(1).map(\.id))
                    if arguments.contains("--file-history") || arguments.contains("--blame"), let head = repo.headSHA {
                        fileWindows.append(FileHistoryWindow.show(repo, path: select, revision: head,
                                                                  blame: arguments.contains("--blame")))
                    }
                } else if !commits, repo.selectedChange == nil, let first = repo.status.all.first {
                    repo.selectedChangeIDs = [first.id]
                }
            }
            try? await Task.sleep(for: .seconds(2))
            for (number, controller) in WorkspaceWindowController.all.enumerated() {
                let tabs = controller.workspace.repositories.map { "\($0.info.title) [\($0.headBranch ?? "-")] \($0.directory.path)" }
                print("window \(number + 1): \(tabs.count) tab(s)")
                if let repo = controller.workspace.selected, !repo.collapsedMerges.isEmpty {
                    print("  collapsed: \(repo.collapsedMerges.count) visible commits=\(repo.commits.count)")
                }
                if let repo = controller.workspace.selected, !repo.filteredRefs.isEmpty {
                    print("  filtered by: \(repo.filterLabels) commits=\(repo.commits.count) selected=\(repo.selectedCommit?.subject ?? "-")")
                }
                if let size = controller.window?.frame.size { print("  size: \(Int(size.width))x\(Int(size.height))") }
                tabs.forEach { print("  - " + $0) }
                guard let view = controller.window?.contentView?.superview,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(output)-\(number + 1).png"))
                if let sheetView = controller.window?.attachedSheet?.contentView?.superview,
                   let sheetRep = sheetView.bitmapImageRepForCachingDisplay(in: sheetView.bounds) {
                    sheetView.cacheDisplay(in: sheetView.bounds, to: sheetRep)
                    try? sheetRep.representation(using: .png, properties: [:])?
                        .write(to: URL(fileURLWithPath: "\(output)-\(number + 1)-sheet.png"))
                }
            }
            for (index, controller) in fileWindows.enumerated() {
                guard let view = controller.window?.contentView?.superview,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(output)-\(index + 1)-file.png"))
                controller.close()
            }
            if let window = AboutWindowController.shared.window, let view = window.contentView?.superview,
               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(output)-about.png"))
            }
            fflush(stdout)
            // 有弹窗时 terminate 会被挂起的 sheet 拦住，直接退出。
            if sheet != nil || WorkspaceWindowController.all.contains(where: { $0.window?.attachedSheet != nil }) { exit(0) }
            NSApp.terminate(nil)
        }
        return true
    }

    /// 自检：依次执行暂存、提交、推送、检出远程分支、切换分支，打印结果。
    private static func exercise(_ repo: RepositoryModel) async {
        func report(_ step: String) {
            print("[\(step)] branch=\(repo.headBranch ?? "-") head=\(repo.headSHA?.prefix(7) ?? "-") staged=\(repo.status.staged.count) unstaged=\(repo.status.unstaged.count) failure=\(repo.failure.map { $0.title + ": " + $0.message } ?? "none")")
            repo.failure = nil
        }
        report("start")
        await repo.stage(repo.status.unstaged)
        report("stage all")
        if let first = repo.status.staged.first { await repo.unstage([first]); report("unstage \(first.path)"); await repo.stage(repo.status.unstaged) }
        repo.commitSubject = "Twig self-check commit"
        repo.commitDescription = "Second line of the description"
        await repo.commit()
        report("commit")
        let message = (try? await Git.run(["log", "-1", "--format=%B"], in: repo.directory).text) ?? ""
        print("  commit message: \(message.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: "⏎"))")
        if let branch = repo.headBranch {
            await repo.push(local: branch, remote: "origin", remoteBranch: branch, setUpstream: false)
            report("push")
            let remote = (try? await Git.run(["rev-parse", "origin/" + branch], in: repo.directory).text) ?? ""
            print("  origin/\(branch) == HEAD: \(remote.trimmingCharacters(in: .whitespacesAndNewlines) == repo.headSHA)")
        }
        if let develop = repo.branches.first(where: { $0.name == "origin/develop" }) {
            await repo.checkout(develop)
            print("  sheet after remote double-click: \(repo.sheet?.id ?? "none")")
            repo.sheet = nil
            await repo.checkoutRemote(develop, as: "develop")
            report("checkout origin/develop as develop")
            print("  develop upstream: \(repo.currentBranch?.upstream ?? "-")")
        }
        if let feature = repo.localBranches.first(where: { $0.name.hasPrefix("feature/") }) {
            await repo.checkout(feature)
            report("switch back to \(feature.name)")
        }
        if let master = repo.localBranches.first(where: { $0.name == "master" }) {
            await repo.checkout(master)
            report("switch to master (checked out in main worktree, expect failure)")
        }
    }
}
