import Foundation

public enum RepositoryTool: String, CaseIterable, Identifiable, Sendable {
    case gitFlow, lfs, bisect, submodules, settings
    public var id: Self { self }
    public var title: String {
        switch self {
        case .gitFlow: "Git Flow"
        case .lfs: "Git LFS"
        case .bisect: "Bisect"
        case .submodules: "Submodules"
        case .settings: "Repository Settings"
        }
    }

    public enum Action: String, CaseIterable, Identifiable, Sendable {
        case flowInit = "Initialize Git Flow"
        case flowStart = "Start Branch", flowFinish = "Finish Branch", flowPublish = "Publish Branch"
        case lfsInit = "Initialize Git LFS", lfsStatus = "LFS Status", lfsList = "List Tracked Files"
        case lfsTrack = "Track Pattern", lfsUntrack = "Untrack Pattern"
        case lfsFetch = "Fetch LFS Objects", lfsPull = "Pull LFS Objects", lfsPush = "Push LFS Objects"
        case bisectStart = "Start Bisect", good = "Mark Good", bad = "Mark Bad", skip = "Skip Commit", reset = "End Bisect"
        case addSubmodule = "Add Submodule", updateSubmodule = "Initialize / Update", syncSubmodule = "Sync URLs"
        case saveSetting = "Set Repository Value", unsetSetting = "Use Inherited Value"
        public var id: Self { self }

        /// 需要连接远程，执行期间可以取消。
        public var usesNetwork: Bool { [.lfsFetch, .lfsPull, .lfsPush, .addSubmodule, .updateSubmodule].contains(self) }
    }

    public enum FlowKind: String, CaseIterable, Sendable { case feature, release, hotfix }

    public enum Setting: String, CaseIterable, Sendable {
        case name = "user.name", email = "user.email", signingKey = "user.signingkey"
        case sign = "commit.gpgsign", pullRebase = "pull.rebase", prune = "fetch.prune"
        case autocrlf = "core.autocrlf", excludesFile = "core.excludesfile"
    }

    public struct Input: Sendable {
        public var name = ""
        public var path = ""
        public var knownBad = "HEAD"
        public var knownGood = ""
        public var inspectedCommit: String?
        public var remote = ""
        public var flowKind = FlowKind.feature
        public var setting = Setting.name
        public var recursive = true
        public init() {}
    }

    public struct State: Sendable {
        public let actions: [Action]
        public let detail: String
    }

    public func state(in directory: URL, setting: Setting = .name) async throws -> State {
        switch self {
        case .gitFlow:
            guard (try? await Git.run(["flow", "version"], in: directory, readOnly: true)) != nil else {
                return State(actions: [], detail: "Install git-flow AVH and make git-flow available on your login shell’s PATH, then reopen Twig. The standard Homebrew bin folders are also searched.")
            }
            let branch = try await localValue("gitflow.branch.develop", in: directory)
            guard let branch else { return State(actions: [.flowInit], detail: "") }
            return State(actions: [.flowStart, .flowFinish, .flowPublish], detail: "Development branch: " + branch)
        case .lfs:
            guard (try? await Git.run(["lfs", "version"], in: directory, readOnly: true)) != nil else {
                return State(actions: [], detail: "Install Git LFS and make git-lfs available on your login shell’s PATH, then reopen Twig. The standard Homebrew bin folders are also searched.")
            }
            let filter = try await localValue("filter.lfs.process", in: directory)
            let patterns = try await Git.run(["lfs", "track"], in: directory, readOnly: true)
            let localSetup: [Action] = filter == nil ? [.lfsInit] : []
            return State(actions: localSetup + [.lfsStatus, .lfsList, .lfsTrack, .lfsUntrack, .lfsFetch, .lfsPull, .lfsPush],
                         detail: patterns.text)
        case .bisect:
            guard try await bisecting(in: directory) else { return State(actions: [.bisectStart], detail: "") }
            let log = try await Git.run(["bisect", "log"], in: directory, readOnly: true)
            return State(actions: [.good, .bad, .skip, .reset], detail: log.text)
        case .submodules:
            let output = try await Git.run(["submodule", "status", "--recursive"], in: directory, readOnly: true)
            return State(actions: [.addSubmodule, .updateSubmodule, .syncSubmodule], detail: output.text)
        case .settings:
            let local = try await localValue(setting.rawValue, in: directory)
            let effective = try await Git.run(["config", "--get", setting.rawValue], in: directory,
                                              readOnly: true, allowedStatus: [0, 1])
            return State(actions: local == nil ? [.saveSetting] : [.saveSetting, .unsetSetting],
                         detail: "Repository: " + (local ?? "(inherited)") + "\nEffective: " +
                            (effective.status == 0 ? effective.text.trimmingCharacters(in: .newlines) : "(unset)"))
        }
    }

    private func localValue(_ key: String, in directory: URL) async throws -> String? {
        let result = try await Git.run(["config", "--local", "--get", key], in: directory, readOnly: true, allowedStatus: [0, 1])
        return result.status == 0 ? String(result.text.dropLast()) : nil
    }

    private func bisecting(in directory: URL) async throws -> Bool {
        let path = try await Git.run(["rev-parse", "--path-format=absolute", "--git-path", "BISECT_START"], in: directory, readOnly: true)
        return FileManager.default.fileExists(atPath: String(path.text.dropLast()))
    }

    private func error(_ message: String) -> NSError {
        NSError(domain: "Twig.RepositoryTools", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func cleanTrackedFiles(in directory: URL) async throws {
        let status = try await Git.run(["status", "--porcelain=v1", "-z", "--untracked-files=no"], in: directory, readOnly: true)
        guard status.data.isEmpty else { throw error("Commit or stash the changes to tracked files before switching revisions.") }
        let path = try await Git.run(["rev-parse", "--absolute-git-dir"], in: directory, readOnly: true)
        guard OperationState.detect(gitDirectory: URL(fileURLWithPath: String(path.text.dropLast()))) == nil else {
            throw error("Finish the Git operation already in progress before switching revisions.")
        }
    }

    /// 输入始终作为独立参数交给 Git，修订先解析为完整 commit ID。
    public func run(_ action: Action, input: Input, in directory: URL) async throws -> String {
        let name = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = input.path
        let args: [String]
        switch action {
        case .flowInit, .flowStart, .flowFinish, .flowPublish:
            guard !(try await bisecting(in: directory)) else { throw error("End the bisect session first.") }
            if action != .flowPublish { try await cleanTrackedFiles(in: directory) }
            if action == .flowInit {
                guard try await localValue("gitflow.branch.develop", in: directory) == nil else { throw error("Git Flow is already initialized.") }
                args = ["flow", "init", "-d"]
            } else {
                guard !name.isEmpty, RefName.validationError(name) == nil else { throw error("Enter a valid branch name.") }
                let group = input.flowKind.rawValue
                // Git Flow also accepts partial names. Confirm the exact branch before finish or publish.
                if action != .flowStart {
                    guard let prefix = try await localValue("gitflow.prefix." + group, in: directory) else { throw error("Initialize Git Flow first.") }
                    try await Git.run(["show-ref", "--verify", "refs/heads/" + prefix + name], in: directory, readOnly: true)
                }
                switch action {
                case .flowStart: args = ["flow", group, "start", name]
                case .flowFinish: args = ["flow", group, "finish"] + (input.flowKind == .feature ? [] : ["-m", name]) + [name]
                default: args = ["flow", group, "publish", name]
                }
            }
        case .lfsInit: args = ["lfs", "install", "--local"]
        case .lfsStatus: args = ["lfs", "status"]
        case .lfsList: args = ["lfs", "ls-files"]
        case .lfsTrack, .lfsUntrack:
            guard !input.name.isEmpty, !input.name.contains("\n") else { throw error("Enter a file pattern.") }
            args = ["lfs", action == .lfsTrack ? "track" : "untrack", "--", input.name]
        case .lfsFetch, .lfsPull, .lfsPush:
            let remotes = try await Git.run(["remote"], in: directory, readOnly: true).text.split(separator: "\n").map(String.init)
            guard !input.remote.hasPrefix("-"), remotes.contains(input.remote) else { throw error("Choose a configured remote.") }
            if action == .lfsPull {
                // 等同于 git lfs pull，分成可取消的下载和不可打断的检出。
                let fetched = try await Git.run(["lfs", "fetch", input.remote], in: directory)
                let checkedOut = try await Git.run(["lfs", "checkout"], in: directory)
                return [fetched.text, fetched.errorText, checkedOut.text, checkedOut.errorText].filter { !$0.isEmpty }.joined(separator: "\n")
            }
            args = action == .lfsPush ? ["lfs", "push", input.remote, "HEAD"] : ["lfs", "fetch", input.remote]
        case .bisectStart:
            guard !(try await bisecting(in: directory)) else { throw error("A bisect session is already active.") }
            try await cleanTrackedFiles(in: directory)
            func commit(_ value: String) async throws -> String {
                let revision = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !revision.isEmpty else { throw error("Choose both a known good and a known bad revision.") }
                return try await Git.run(["rev-parse", "--verify", "--end-of-options", revision + "^{commit}"],
                                         in: directory, readOnly: true).text.trimmingCharacters(in: .newlines)
            }
            let bad = try await commit(input.knownBad), good = try await commit(input.knownGood)
            guard bad != good else { throw error("Choose two distinct revisions.") }
            args = ["bisect", "start", bad, good, "--"]
        case .good, .bad, .skip, .reset:
            guard try await bisecting(in: directory) else { throw error("The bisect session has ended.") }
            try await cleanTrackedFiles(in: directory)
            let command: String
            switch action { case .good: command = "good"; case .bad: command = "bad"; case .skip: command = "skip"; default: command = "reset" }
            if action != .reset, let expected = input.inspectedCommit {
                let head = try await Git.run(["rev-parse", "--verify", "HEAD"], in: directory, readOnly: true)
                guard head.text.trimmingCharacters(in: .newlines) == expected else {
                    throw error("The checked-out commit changed. Review the new commit before marking it.")
                }
                args = ["bisect", command, expected]
            } else {
                args = ["bisect", command]
            }
        case .addSubmodule:
            guard !name.isEmpty, !name.hasPrefix("-") else { throw error("Enter a repository URL or path.") }
            args = ["submodule", "add", "--", name] + (path.isEmpty ? [] : [path])
        case .updateSubmodule, .syncSubmodule:
            args = ["--literal-pathspecs", "submodule"] + (action == .updateSubmodule ? ["update", "--init", "--checkout"] : ["sync"]) +
                (input.recursive ? ["--recursive"] : []) + ["--"] + (path.isEmpty ? [] : [path])
        case .saveSetting, .unsetSetting:
            if action == .unsetSetting {
                args = ["config", "--local", "--unset-all", input.setting.rawValue]
            } else {
                guard !name.isEmpty else { throw error("Enter a value or use the inherited value.") }
                if [.sign, .prune].contains(input.setting), !["true", "false"].contains(name) {
                    throw error("Use true or false.")
                }
                if input.setting == .pullRebase, !["true", "false", "merges", "interactive"].contains(name) {
                    throw error("Use true, false, merges, or interactive.")
                }
                if input.setting == .autocrlf, !["true", "false", "input"].contains(name) { throw error("Use true, false, or input.") }
                args = ["config", "--local", input.setting.rawValue, name]
            }
        }
        let result = try await Git.run(args, in: directory)
        return [result.text, result.errorText].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
