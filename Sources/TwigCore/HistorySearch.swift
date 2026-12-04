import Foundation

public enum HistorySearch {
    public enum Field: String, CaseIterable, Sendable {
        case message = "Commit Message", author = "Author", path = "Path", diff = "Diff Content"
    }
    public struct Hit: Identifiable, Equatable, Sendable {
        public let id, author, subject: String
    }

    public static func find(_ term: String, by field: Field, limit: Int = 51, offset: Int = 0, in directory: URL) async throws -> [Hit] {
        guard !term.isEmpty, !term.utf8.contains(0), limit > 0 else { return [] }
        let skip = max(0, offset)
        var args = ["log", "--all", "--no-show-signature", "--regexp-ignore-case", "-z", "--format=%H%x00%an%x00%s"]
        if field == .diff {
            // Git applies --skip before its pickaxe filter. Page the matched records instead.
            let count = skip + min(limit, Int.max - skip)
            args += ["--max-count=\(count)", "--diff-merges=first-parent", "--no-patch", "--no-ext-diff", "--no-textconv",
                     "-G" + escape(term, characters: #"\.^$*+?()[]{}|"#), "--"]
        } else {
            args += ["--fixed-strings", "--skip=\(skip)", "--max-count=\(limit)"]
            switch field {
            case .message: args += ["--grep=" + term, "--"]
            case .author: args += ["--author=" + term, "--"]
            case .path:
                let pattern = ":(icase,glob)**/*" + escape(term, characters: #"\*?[]"#)
                args += term.hasSuffix("/") ? ["--", pattern + "**"] : ["--", pattern + "*", pattern + "*/**"]
            case .diff: break
            }
        }
        let data = try await Git.run(args, in: directory, readOnly: true).data
        try Task.checkCancellation()
        let parts = data.split(separator: 0, omittingEmptySubsequences: false)
        let records = stride(from: 0, to: max(0, parts.count - 2), by: 3)
        return records.dropFirst(field == .diff ? skip : 0).map { i in
            Hit(id: String(decoding: parts[i], as: UTF8.self), author: String(decoding: parts[i + 1], as: UTF8.self),
                subject: String(decoding: parts[i + 2], as: UTF8.self))
        }
    }

    private static func escape(_ text: String, characters: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            if characters.unicodeScalars.contains(scalar) { result.append("\\") }
            result.unicodeScalars.append(scalar)
        }
        return result
    }
}
