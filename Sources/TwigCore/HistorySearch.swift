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

    /// Diff searches cannot use Git's --skip because it counts commits before
    /// pickaxe filtering. Keep the matched prefix and extend it with lookahead.
    public actor Pager {
        private struct Query: Equatable {
            let term: String
            let field: Field
            let revision: Int
        }

        private let directory: URL
        private var query: Query?
        private var hits: [Hit] = []
        private var exhausted = false

        public init(directory: URL) { self.directory = directory }

        public func find(_ term: String, by field: Field, limit: Int, offset: Int, revision: Int) async throws -> [Hit] {
            try Task.checkCancellation()
            guard !term.isEmpty, !term.utf8.contains(0), limit > 0 else { return [] }
            let request = Query(term: term, field: field, revision: revision)
            if query != request {
                query = request
                hits = []
                exhausted = false
            }
            guard field == .diff else {
                return try await HistorySearch.find(term, by: field, limit: limit, offset: offset, in: directory)
            }

            let start = max(0, offset)
            let end = start + min(limit, Int.max - start)
            if end > hits.count, !exhausted {
                // The first page stays cheap. Subsequent misses read ahead, capped
                // to avoid an unbounded amount of work on a deep page.
                let lookahead = min(start, min(450, Int.max - end))
                let count = end + lookahead
                let updated = try await HistorySearch.find(term, by: field, limit: count, in: directory)
                try Task.checkCancellation()
                guard query == request else { throw CancellationError() }
                if updated.count >= hits.count {
                    hits = updated
                    exhausted = updated.count < count
                }
            }
            return Array(hits.dropFirst(start).prefix(limit))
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
