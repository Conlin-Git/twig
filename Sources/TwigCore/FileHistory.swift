import Foundation

public enum FileHistory {
    public struct Entry: Identifiable, Sendable {
        public let id, author, subject: String
        public let date: Date
        public let file: FileChange
    }

    public struct Line: Identifiable, Sendable {
        public let id: Int
        public let sha, author, text: String
    }

    /// Read the path at each commit; older entries use its old name after a rename.
    public static func entries(path: String, revision: String, limit: Int, in directory: URL) async throws -> [Entry] {
        let output = try await Git.run(["--literal-pathspecs", "log", "--follow", "-M", "--name-status", "-z",
                                        "--no-show-signature", "--format=%x00%H%x00%an%x00%at%x00%s", "-n", String(limit),
                                        "--end-of-options", revision, "--", path], in: directory, readOnly: true)
        let fields = output.data.split(separator: 0, omittingEmptySubsequences: false)
        func string(_ i: Int) -> String { String(decoding: fields[i], as: UTF8.self) }
        var entries = [Entry]()
        var i = 0
        var currentPath = path
        while i + 4 < fields.count {
            guard fields[i].isEmpty else { break }
            let sha = string(i + 1), author = string(i + 2), time = TimeInterval(string(i + 3)) ?? 0, subject = string(i + 4)
            i += 5
            var match: FileChange?
            while i + 1 < fields.count, !fields[i].isEmpty {
                guard let code = string(i).trimmingCharacters(in: .newlines).first else { break }
                let old = string(i + 1)
                i += 2
                let file: FileChange
                if code == "R" || code == "C" {
                    guard i < fields.count else { break }
                    file = FileChange(path: string(i), oldPath: old, kind: ChangeKind(code: code), staged: true)
                    i += 1
                } else {
                    file = FileChange(path: old, kind: ChangeKind(code: code), staged: true)
                }
                if file.path == currentPath { match = file }
            }
            if let file = match {
                entries.append(Entry(id: sha, author: author, subject: subject, date: Date(timeIntervalSince1970: time), file: file))
                if let old = file.oldPath { currentPath = old }
            }
        }
        return entries
    }

    public static func blame(path: String, revision: String, start: Int, count: Int, in directory: URL) async throws -> [Line] {
        guard start > 0, count > 0 else { return [] }
        guard let file = try await CommitFile.entries(tree: revision, path: path, in: directory).first else {
            throw GitError(command: "blame", status: 1, output: "This file does not exist at the selected revision.")
        }
        let contents = try await file.contents(in: directory)
        switch contents.body {
        case .binary, .submodule: throw GitError(command: "blame", status: 1, output: "Line attribution is available for text files.")
        case .large: throw GitError(command: "blame", status: 1, output: "This file exceeds the 1 MiB text preview limit.")
        case .text(let text): if text.isEmpty { return [] }
        }
        let data = try await Git.run(["--literal-pathspecs", "blame", "--line-porcelain", "--no-textconv",
                                      "-L", "\(start),+\(count)", revision, "--", path], in: directory, readOnly: true).data
        var rows = [Line]()
        var sha = "", author = "", line = 0
        for raw in data.split(separator: 10) {
            let value = String(decoding: raw, as: UTF8.self)
            if line == 0 {
                let fields = value.split(separator: " ")
                guard fields.count >= 3, let number = Int(fields[2]) else { continue }
                sha = String(fields[0])
                line = number
                author = ""
            } else if value.hasPrefix("author ") {
                author = String(value.dropFirst(7))
            } else if raw.first == 9 {
                rows.append(Line(id: line, sha: sha, author: author, text: String(decoding: raw.dropFirst(), as: UTF8.self)))
                line = 0
            }
        }
        return rows
    }
}
