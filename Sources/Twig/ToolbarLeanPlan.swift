import Darwin
import Foundation
import TwigCore

@MainActor
extension RepositoryModel {
    private var leanMainBranchKey: String { "Twig.leanBase." + info.commonDirectory.path }

    var leanMainBranch: BranchRef? {
        let local = localBranches
        let choices = [UserDefaults.standard.string(forKey: leanMainBranchKey), "main", "master", "develop"]
        return choices.compactMap { $0 }.lazy.compactMap { name in local.first { $0.name == name } }.first
            ?? currentBranch ?? local.first
    }

    func setLeanMainBranch(_ name: String) {
        guard localBranches.contains(where: { $0.name == name }) else { return }
        UserDefaults.standard.set(name, forKey: leanMainBranchKey)
    }

    func saveSnapshot(message: String, stageNewFiles: Bool) async {
        let newPaths = status.all.filter { $0.kind == .untracked }.map(\.path)
        await perform("Saving snapshot…") {
            if stageNewFiles && !newPaths.isEmpty {
                try await Git.run(["add", "--pathspec-from-file=-", "--pathspec-file-nul"], in: directory, input: Self.pathspec(newPaths))
            }
            try await ToolbarLeanPlan.snapshot(message, in: directory)
        }
    }
}

struct ToolbarLeanPlan {
    let source: BranchRef, target: BranchRef, start: BranchRef
    init?(source: BranchRef?, target: BranchRef?, start: BranchRef?) {
        guard let source, !source.isRemote, let target, !target.isRemote, let start else { return nil }
        self.source = source
        self.target = target
        self.start = start
    }
    enum Action {
        case start(String), sync, finish(fastForwardOnly: Bool)
        var title: String {
            switch self { case .start: "Starting branch"; case .sync: "Syncing branch"; case .finish: "Finishing branch" }
        }
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "Twig.Toolbar", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    static func snapshot(_ name: String, in directory: URL) async throws {
        let object = try await Git.run(["stash", "create"], in: directory).text.trimmingCharacters(in: .newlines)
        guard !object.isEmpty else { throw error("There are no tracked changes to snapshot.") }
        try await Git.run(["stash", "store", "-m", name.isEmpty ? "Working tree snapshot" : name, object], in: directory)
    }

    func run(_ action: Action, in directory: URL) async throws {
        let info = try await RepositoryInfo.resolve(directory.path)
        let fd = open(info.commonDirectory.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Self.error("Another branch operation is running.") }
        func read(_ args: [String]) async throws -> String {
            try await Git.run(args, in: directory, readOnly: true).text.trimmingCharacters(in: .newlines)
        }
        func ancestor(_ older: String, _ newer: String) async throws -> Bool {
            try await Git.run(["merge-base", "--is-ancestor", older, newer], in: directory, readOnly: true, allowedStatus: [0, 1]).status == 0
        }
        guard OperationState.detect(gitDirectory: info.gitDirectory) == nil,
              !FileManager.default.fileExists(atPath: info.gitDirectory.appendingPathComponent("BISECT_START").path),
              try await read(["ls-files", "--unmerged"]).isEmpty else { throw Self.error("Finish the ongoing Git operation first.") }
        let stale = Self.error("The active branch or its target changed. Reopen the Branch menu before retrying.")
        guard try await read(["symbolic-ref", "HEAD"]) == source.fullName else { throw stale }
        for branch in Set([source, target, start]) {
            guard try await read(["show-ref", "--hash", "--verify", branch.fullName]) == branch.sha else { throw stale }
        }
        switch action {
        case .start, .finish:
            guard try await read(["status", "--porcelain=v1", "--untracked-files=no", "--ignore-submodules=none"]).isEmpty else {
                throw Self.error("Commit or stash tracked changes before starting or finishing a branch.")
            }
        case .sync: break
        }
        switch action {
        case .start(let name):
            guard RefName.validationError(name) == nil else { throw Self.error("Enter a valid new branch name.") }
            try await Git.run(["switch", "--no-overwrite-ignore", "--no-track", "-c", name, start.sha], in: directory)
        case .sync:
            guard source.fullName != start.fullName else { throw Self.error("Configure an upstream for this branch first.") }
            if try await ancestor(start.sha, source.sha) { return }
            try await protectUntrackedPaths(in: directory)
            try await Git.run(["rebase", "--autostash", "--no-update-refs", "--no-fork-point", "--rebase-merges", start.sha], in: directory)
            guard try await read(["ls-files", "--unmerged"]).isEmpty else {
                throw Self.error("Local changes conflicted when Git reapplied the autostash. Resolve the conflicts before continuing.")
            }
        case .finish(let fastForwardOnly):
            guard source.fullName != target.fullName, start.sha == target.sha else { throw Self.error("Update the target branch before finishing.") }
            if fastForwardOnly, try await !ancestor(target.sha, source.sha) { throw Self.error("Sync the feature first or choose a merge commit.") }
            try await Git.run(["switch", "--no-overwrite-ignore", "--no-guess", target.name], in: directory)
            guard try await read(["symbolic-ref", "HEAD"]) == target.fullName, try await read(["rev-parse", "HEAD"]) == target.sha,
                  try await read(["show-ref", "--hash", "--verify", source.fullName]) == source.sha else { throw stale }
            try await Git.run(["merge", "--no-edit", "--no-autostash", "--no-overwrite-ignore", fastForwardOnly ? "--ff-only" : "--no-ff", source.sha], in: directory)
        }
    }

    // Rebase can overwrite ignored paths while resetting to its base or replaying intermediate trees.
    private func protectUntrackedPaths(in directory: URL) async throws {
        func paths(_ args: [String]) async throws -> Set<String> {
            let result = try await Git.run(args, in: directory, readOnly: true)
            return Set(result.data.split(separator: 0).map { String(decoding: $0, as: UTF8.self)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased() })
        }
        let untracked = try await paths(["ls-files", "--others", "--directory", "--no-empty-directory", "-z"])
        if untracked.isEmpty { return }
        let targetChanges = try await paths(["diff", "--no-renames", "--name-only", "-z", source.sha, start.sha, "--"])
        let replay = try await paths(["log", "--format=", "--name-only", "--no-renames", "-m", "-z", start.sha + ".." + source.sha, "--"])
        let changed = targetChanges.union(replay)
        func intersects(_ path: String, _ names: Set<String>) -> Bool {
            var prefix = ""
            for component in path.split(separator: "/") {
                prefix += (prefix.isEmpty ? "" : "/") + component
                if names.contains(prefix) { return true }
            }
            return false
        }
        if untracked.contains(where: { intersects($0, changed) }) || changed.contains(where: { intersects($0, untracked) }) {
            throw Self.error("Move the untracked or ignored paths that overlap this rebase before syncing.")
        }
    }
}
