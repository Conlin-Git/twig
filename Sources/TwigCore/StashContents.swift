import Foundation

public struct StashFile: Identifiable, Hashable, Sendable {
    public enum Group: String, CaseIterable, Sendable {
        case staged = "Staged", unstaged = "Unstaged", untracked = "Untracked"
    }

    public let group: Group
    public let file: FileChange
    public let base: String
    public let tip: String
    public var id: String { group.rawValue + ":" + file.path }

    public func source(in directory: URL) -> FileDiffSource {
        FileDiffSource(file, scope: .revisions(base: base, tip: tip), in: directory)
    }

    public static func load(_ stash: StashEntry, in directory: URL) async throws -> [Self] {
        // Read immutable objects so a subsequent stash push cannot change the preview.
        let parents = try await Git.run(["show", "--no-patch", "--format=%P", stash.sha], in: directory, readOnly: true)
            .text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parents.count >= 2 else {
            throw GitError(command: "stash", status: 1, output: "The selected stash has no index snapshot.")
        }
        func changes(_ group: Group, from base: String, to tip: String) async throws -> [Self] {
            let output = try await Git.run(["diff", "--no-ext-diff", "--name-status", "-z", "-M", base, tip, "--"],
                                           in: directory, readOnly: true)
            return NameStatusParser.parse(output.data).map { Self(group: group, file: $0, base: base, tip: tip) }
        }
        var files = try await changes(.staged, from: parents[0], to: parents[1])
        files += try await changes(.unstaged, from: parents[1], to: stash.sha)
        if parents.count > 2 {
            let emptyTree = try await Git.run(["hash-object", "-t", "tree", "--stdin"], in: directory, input: "", readOnly: true)
                .text.trimmingCharacters(in: .newlines)
            files += try await changes(.untracked, from: emptyTree, to: parents[2])
        }
        return files
    }
}
