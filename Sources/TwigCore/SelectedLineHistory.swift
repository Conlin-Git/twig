import Foundation

public struct SelectedLineHistory: Sendable {
    public struct Group: Identifiable, Sendable {
        public let id, label: String
        public let commits: [String]
    }
    public let groups: [Group]
    public let uncommitted: Int
    private struct Location: Hashable {
        let revision, path: String
    }

    public static func load(source: FileDiffSource, selected: [DiffLine]) async throws -> Self {
        let file = source.file, directory = source.directory
        let head = try await Git.run(["rev-parse", "--verify", "-q", "HEAD"], in: directory, readOnly: true,
                                     allowedStatus: [0, 1]).text.trimmingCharacters(in: .newlines)
        var before: Location?, after: Location?
        var indexEdits: [Edit] = []
        var worktreeEdits: [Edit] = []
        let oldPath = file.oldPath ?? file.path
        switch source.scope {
        case .commit(let sha):
            before = Location(revision: sha + "^1", path: oldPath)
            after = Location(revision: sha, path: file.path)
        case .revisions(let base, let tip):
            before = Location(revision: base, path: oldPath)
            after = Location(revision: tip, path: file.path)
        case .compare(let base):
            before = Location(revision: base, path: oldPath)
            if !head.isEmpty, file.kind != .untracked {
                let data = try await Git.run(["status", "--porcelain=v1", "-z", "--untracked-files=no"],
                                             in: directory, readOnly: true).data
                let staged = StatusParser.parse(data).staged.first { $0.path == file.path }
                if staged?.kind != .added {
                    after = Location(revision: head, path: staged?.oldPath ?? file.path)
                    let tracked = FileChange(path: file.path, oldPath: staged?.oldPath, kind: .modified, staged: false)
                    worktreeEdits = try await edits(in: FileDiffSource(tracked, scope: .compare(head), in: directory))
                }
            }
        case .changes:
            if !head.isEmpty, file.kind != .untracked {
                before = Location(revision: head, path: oldPath)
                if !file.staged {
                    // Unstaged deletes carry index line numbers. Account for staged edits and renames.
                    let data = try await Git.run(["status", "--porcelain=v1", "-z", "--untracked-files=no"],
                                                 in: directory, readOnly: true).data
                    if let indexed = StatusParser.parse(data).staged.first(where: { $0.path == file.path }) {
                        before = indexed.kind == .added ? nil : Location(revision: head, path: indexed.oldPath ?? file.path)
                        if before != nil {
                            indexEdits = try await edits(in: FileDiffSource(indexed, scope: .changes, in: directory))
                        }
                    }
                }
            }
        }

        var positions: [Location: Set<Int>] = [:]
        var unmapped = 0
        for line in selected {
            if let after, line.kind != .removed, let n = line.newNumber, let committed = originalLine(n, edits: worktreeEdits) {
                positions[after, default: []].insert(committed)
            } else if let before, let n = line.oldNumber, let previous = originalLine(n, edits: indexEdits) {
                positions[before, default: []].insert(previous)
            } else { unmapped += 1 }
        }
        var groups: [Group] = []
        for (location, numbers) in positions.sorted(by: { ($0.key.revision, $0.key.path) < ($1.key.revision, $1.key.path) }) {
            let spans = ranges(numbers)
            var arguments = ["log", "--no-patch", "--no-show-signature", "-n", "75", "-z", "--format=%h  %s  ·  %an"]
            for span in spans { arguments += ["-L", "\(span.lowerBound),\(span.upperBound):" + location.path] }
            let descriptions = spans.map { $0.lowerBound == $0.upperBound ? String($0.lowerBound) : "\($0.lowerBound)–\($0.upperBound)" }
            arguments += ["--end-of-options", location.revision]
            let output = try await Git.run(arguments, in: directory, readOnly: true)
            let rangeText = descriptions.joined(separator: ", ")
            let suffix = location.revision.hasSuffix("^1") ? "^1" : ""
            let refLabel = String((suffix.isEmpty ? location.revision[...] : location.revision.dropLast(2)).prefix(12)) + suffix
            groups.append(Group(id: location.revision + "\0" + location.path + "\0" + rangeText,
                                label: location.path + " · " + rangeText + " @ " + refLabel,
                                commits: output.text.split(separator: "\0").map(String.init)))
        }
        if groups.isEmpty, !head.isEmpty, source.scope == .changes || before != nil {
            let revision = before?.revision ?? head, path = before?.path ?? file.path
            let output = try await Git.run(["--literal-pathspecs", "log", "--follow", "--no-patch", "--no-show-signature",
                                            "-n", "75", "-z", "--format=%h  %s  ·  %an", "--end-of-options", revision, "--", path],
                                           in: directory, readOnly: true)
            let commits = output.text.split(separator: "\0").map(String.init)
            if !commits.isEmpty { groups.append(Group(id: revision + "\0" + path, label: "File history · " + path, commits: commits)) }
        }
        return Self(groups: groups, uncommitted: unmapped)
    }

    private static func edits(in source: FileDiffSource) async throws -> [Edit] {
        let preview = try await source.previewForLineMapping()
        guard preview.last?.isPreviewLimit != true else {
            throw GitError(command: "log", status: 1, output: "The diff exceeds the preview limit for mapping line numbers.")
        }
        return preview.filter { $0.kind == .hunk }.compactMap { Edit(header: $0.text) }
    }

    private struct Edit {
        let oldCount, newStart, newCount: Int
        init?(header: String) {
            let fields = header.split(separator: " ")
            guard fields.count >= 3 else { return nil }
            let old = fields[1].dropFirst().split(separator: ","), new = fields[2].dropFirst().split(separator: ",")
            guard !old.isEmpty, let b = new.first.flatMap({ Int($0) }) else { return nil }
            newStart = b
            oldCount = old.count == 1 ? 1 : Int(old[1]) ?? 0
            newCount = new.count == 1 ? 1 : Int(new[1]) ?? 0
        }
    }

    private static func originalLine(_ number: Int, edits: [Edit]) -> Int? {
        var delta = 0
        for edit in edits {
            let first = edit.newCount == 0 ? edit.newStart + 1 : edit.newStart
            if number < first { break }
            if number < first + edit.newCount { return nil }
            delta += edit.oldCount - edit.newCount
        }
        return number + delta
    }

    private static func ranges(_ values: Set<Int>) -> [ClosedRange<Int>] {
        var result: [ClosedRange<Int>] = []
        for value in values.sorted() {
            if let last = result.last, last.upperBound + 1 == value { result[result.count - 1] = last.lowerBound...value }
            else { result.append(value...value) }
        }
        return result
    }
}
