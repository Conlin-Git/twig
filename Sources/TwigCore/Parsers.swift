import Foundation

private func nulFields(_ data: Data) -> [String] {
    data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
}

/// `git status --porcelain=v1 -z`
public enum StatusParser {
    public static func parse(_ data: Data) -> WorkingStatus {
        var entries = nulFields(data).makeIterator()
        var files = Files()
        while let entry = entries.next() {
            let bytes = entry.utf8
            guard bytes.count >= 4 else { continue }
            let x = bytes[bytes.startIndex], y = bytes[bytes.index(after: bytes.startIndex)]
            let oldPath = [x, y].contains(where: { $0 == 82 || $0 == 67 }) ? entries.next() : nil
            files.add(x, y, path: String(decoding: bytes.dropFirst(3), as: UTF8.self), oldPath: oldPath)
        }
        return files.status()
    }

    /// Porcelain v2 emits NUL-terminated headers before file records when --branch is requested.
    public struct Snapshot {
        public let branch: String?
        public let oid: String?
        public let records: Data

        public init(_ data: Data) {
            var start = data.startIndex
            var branch: String?, oid: String?
            while start < data.endIndex, data[start] == 35, let end = data[start...].firstIndex(of: 0) {
                let header = data[start..<end]
                if header.starts(with: "# branch.head ".utf8) {
                    branch = String(decoding: header.dropFirst(14), as: UTF8.self)
                } else if header.starts(with: "# branch.oid ".utf8) {
                    oid = String(decoding: header.dropFirst(13), as: UTF8.self)
                }
                start = end + 1
            }
            self.branch = branch
            self.oid = oid
            records = data[start...]
        }

        public func parseFiles() -> WorkingStatus { fileSnapshot().status }

        public func fileSnapshot(reusing previous: FileSnapshot? = nil) -> FileSnapshot {
            let files = records.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                var start = 0
                func next() -> Slice<UnsafeBufferPointer<UInt8>>? {
                    guard start < bytes.count else { return nil }
                    let end = bytes[start...].firstIndex(of: 0) ?? bytes.count
                    defer { start = end + 1 }
                    return bytes[start..<end]
                }
                var files = Files()
                while let record = next(), let kind = record.first {
                    if kind == 63 {
                        files.add(63, 63, path: String(decoding: record.dropFirst(2), as: UTF8.self), oldPath: nil)
                        continue
                    }
                    // Fixed metadata fields end before the path, which can itself contain spaces.
                    let separators: Int
                    switch kind {
                    case 49: separators = 8   // ordinary
                    case 50: separators = 9   // rename or copy
                    case 117: separators = 10 // unmerged
                    default: continue
                    }
                    let original = kind == 50 ? next().map { String(decoding: $0, as: UTF8.self) } : nil
                    guard record.count > 4 else { continue }
                    var path = record[...]
                    for _ in 0..<separators {
                        guard let space = path.firstIndex(of: 32) else { path = path[path.endIndex...]; break }
                        path = path[(space + 1)...]
                    }
                    guard !path.isEmpty else { continue }
                    files.add(record[record.startIndex + 2], record[record.startIndex + 3],
                              path: String(decoding: path, as: UTF8.self), oldPath: original)
                }
                return files
            }
            return FileSnapshot(files: files, previous: previous)
        }
    }

    public struct FileSnapshot: Sendable {
        fileprivate let files: Files
        public let status: WorkingStatus

        fileprivate init(files: Files, previous: FileSnapshot?) {
            self.files = files
            guard let previous else {
                status = files.status()
                return
            }
            let staged = Files.updatedOrder(files.staged, previous.files.staged, sorted: previous.status.staged)
            let unstaged = Files.updatedOrder(files.unstaged, previous.files.unstaged, sorted: previous.status.unstaged)
            if staged == nil, unstaged == nil {
                status = previous.status
            } else {
                status = WorkingStatus(staged: staged ?? previous.status.staged, unstaged: unstaged ?? previous.status.unstaged)
            }
        }
    }

    fileprivate struct Files: Sendable {
        var staged = [FileChange]()
        var unstaged = [FileChange]()

        mutating func add(_ first: UInt8, _ second: UInt8, path: String, oldPath: String?) {
            let x = Character(UnicodeScalar(first)), y = Character(UnicodeScalar(second))
            if x == "!" { return }
            if x == "?" {
                unstaged.append(FileChange(path: path, kind: .untracked, staged: false))
            } else if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") {
                unstaged.append(FileChange(path: path, kind: .conflicted, staged: false, conflictCode: String([x, y])))
            } else {
                if x != " ", x != "." {
                    staged.append(FileChange(path: path, oldPath: "RC".contains(x) ? oldPath : nil, kind: ChangeKind(code: x), staged: true))
                }
                if y != " ", y != "." {
                    unstaged.append(FileChange(path: path, oldPath: "RC".contains(y) ? oldPath : nil, kind: ChangeKind(code: y), staged: false))
                }
            }
        }

        private static func byPath(_ lhs: FileChange, _ rhs: FileChange) -> Bool {
            lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
        }

        func status() -> WorkingStatus {
            WorkingStatus(staged: staged.sorted(by: Self.byPath), unstaged: unstaged.sorted(by: Self.byPath))
        }

        /// Git's record order is independent of display order, but normally stays
        /// stable across refreshes. For a small changed range, keep the natural sort
        /// order of the unaffected files and insert just the changed entries.
        static func updatedOrder(_ current: [FileChange], _ previous: [FileChange], sorted: [FileChange]) -> [FileChange]? {
            let commonCount = min(current.count, previous.count)
            var start = 0
            while start < commonCount, current[start] == previous[start] { start += 1 }
            if start == current.count, start == previous.count { return nil }

            var end = current.count, previousEnd = previous.count
            while end > start, previousEnd > start, current[end - 1] == previous[previousEnd - 1] {
                end -= 1
                previousEnd -= 1
            }
            guard end - start + previousEnd - start <= 32 else { return current.sorted(by: byPath) }

            let removed = Set(previous[start..<previousEnd])
            var updated = removed.isEmpty ? sorted : sorted.filter { !removed.contains($0) }
            guard updated.count == sorted.count - (previousEnd - start) else { return current.sorted(by: byPath) }
            for file in current[start..<end] {
                var low = 0, high = updated.count
                while low < high {
                    let middle = low + (high - low) / 2
                    switch file.path.localizedStandardCompare(updated[middle].path) {
                    case .orderedAscending: high = middle
                    case .orderedDescending: low = middle + 1
                    case .orderedSame: return current.sorted(by: byPath)
                    }
                }
                updated.insert(file, at: low)
            }
            return updated
        }
    }
}

/// `git for-each-ref --format=RefParser.format refs/heads refs/remotes`
public enum RefParser {
    public static let format = "%(refname)%1f%(upstream:short)%1f%(upstream:track,nobracket)%1f%(HEAD)%1f%(objectname)%1f%(symref)"

    public static func parse(_ text: String) -> [BranchRef] {
        text.split(separator: "\n").compactMap { line -> BranchRef? in
            let fields = line.components(separatedBy: "\u{1f}")
            guard fields.count >= 6 else { return nil }
            let fullName = fields[0]
            if fullName.hasPrefix("refs/heads/") {
                let (ahead, behind, gone) = track(fields[2])
                return BranchRef(fullName: fullName, name: String(fullName.dropFirst("refs/heads/".count)),
                                 isRemote: false, remote: nil, upstream: fields[1].isEmpty ? nil : fields[1],
                                 ahead: ahead, behind: behind, upstreamGone: gone,
                                 isHead: fields[3] == "*", sha: fields[4])
            }
            if fullName.hasPrefix("refs/remotes/") {
                let name = String(fullName.dropFirst("refs/remotes/".count))
                guard fields[5].isEmpty, let slash = name.firstIndex(of: "/") else { return nil }
                return BranchRef(fullName: fullName, name: name, isRemote: true, remote: String(name[..<slash]),
                                 upstream: nil, ahead: 0, behind: 0, upstreamGone: false, isHead: false, sha: fields[4])
            }
            return nil
        }
    }

    static func track(_ text: String) -> (Int, Int, Bool) {
        guard !text.isEmpty else { return (0, 0, false) }
        if text == "gone" { return (0, 0, true) }
        var ahead = 0, behind = 0
        for part in text.components(separatedBy: ", ") {
            let pieces = part.split(separator: " ")
            guard pieces.count == 2, let value = Int(pieces[1]) else { continue }
            if pieces[0] == "ahead" { ahead = value }
            if pieces[0] == "behind" { behind = value }
        }
        return (ahead, behind, false)
    }
}

/// `git log -z --decorate=full --format=LogParser.format`
public enum LogParser {
    public static let format = "%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%D%x1f%s%x1f%b"

    public static func parse(_ data: Data, remoteRefs: Set<String> = [], hiding hidden: Set<String> = []) -> [Commit] {
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var commits: [Commit] = []
            var start = 0
            while start < bytes.count {
                let end = bytes[start...].firstIndex(of: 0) ?? bytes.count
                let record = bytes[start..<end]
                start = end + 1
                // Seven separators end the fixed fields. A long message body does not
                // need to be copied just to determine whether the row shows a body.
                let fields = record.split(separator: 31, maxSplits: 7, omittingEmptySubsequences: false)
                guard fields.count >= 7 else { continue }
                func field(_ index: Int) -> String { String(decoding: fields[index], as: UTF8.self) }
                let sha = String(field(0).unicodeScalars.drop(while: CharacterSet.newlines.contains))
                guard !sha.isEmpty else { continue }
                let labels = fields[5].isEmpty ? [] : refLabels(field(5), remoteRefs: remoteRefs, hiding: hidden)
                let hasBody = fields.count > 7 && hasMessageText(fields[7])
                var subject = field(6)
                if fields.count == 7 {
                    while let scalar = subject.unicodeScalars.last, CharacterSet.newlines.contains(scalar) {
                        subject.unicodeScalars.removeLast()
                    }
                }
                commits.append(Commit(sha: sha, parents: fields[1].split(separator: 32).map { String(decoding: $0, as: UTF8.self) },
                                      author: field(2), email: field(3), date: Date(timeIntervalSince1970: TimeInterval(field(4)) ?? 0),
                                      refs: labels, subject: subject,
                                      hasBody: hasBody))
            }
            return commits
        }
    }

    private static func hasMessageText(_ body: Slice<UnsafeBufferPointer<UInt8>>) -> Bool {
        for byte in body {
            if byte == 32 || byte == 31 || (9...13).contains(byte) { continue }
            if byte < 128 { return true }
            return String(decoding: body, as: UTF8.self).unicodeScalars.contains {
                $0.value != 31 && !CharacterSet.whitespacesAndNewlines.contains($0)
            }
        }
        return false
    }

    private static func refLabels(_ decoration: String, remoteRefs: Set<String>, hiding hidden: Set<String>) -> [RefLabel] {
        decoration.components(separatedBy: ", ").compactMap { part in
            if part == "HEAD" { return RefLabel(name: "HEAD", kind: .head) }
            let isHead = part.hasPrefix("HEAD -> ")
            let fullName = isHead ? String(part.dropFirst("HEAD -> ".count)) : part
            // Git's decoration includes symbolic remote aliases. Only direct remote
            // refs from for-each-ref are shown, even when a branch ends in /HEAD.
            guard !hidden.contains(fullName) else { return nil }
            if fullName.hasPrefix("refs/heads/") {
                return RefLabel(name: String(fullName.dropFirst("refs/heads/".count)), kind: isHead ? .head : .local)
            }
            if remoteRefs.contains(fullName) {
                return RefLabel(name: String(fullName.dropFirst("refs/remotes/".count)), kind: .remote)
            }
            if fullName.hasPrefix("tag: refs/tags/") {
                let ref = String(fullName.dropFirst("tag: ".count))
                guard !hidden.contains(ref) else { return nil }
                return RefLabel(name: String(ref.dropFirst("refs/tags/".count)), kind: .tag)
            }
            return nil
        }
    }
}

/// `git show --name-status -z`
public enum NameStatusParser {
    public static func parse(_ data: Data) -> [FileChange] {
        let fields = nulFields(data)
        var files: [FileChange] = []
        var index = 0
        while index < fields.count {
            let code = fields[index].trimmingCharacters(in: .newlines)
            index += 1
            guard let first = code.first, first.isLetter, index < fields.count else { continue }
            if first == "R" || first == "C" {
                guard index + 1 < fields.count else { break }
                files.append(FileChange(path: fields[index + 1], oldPath: fields[index], kind: ChangeKind(code: first), staged: true))
                index += 2
            } else {
                files.append(FileChange(path: fields[index], kind: ChangeKind(code: first), staged: true))
                index += 1
            }
        }
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}

public struct DiffLine: Identifiable, Hashable, Sendable {
    public enum Kind: Sendable { case hunk, context, added, removed, meta }
    public let id: Int
    public let kind: Kind
    public let oldNumber: Int?
    public let newNumber: Int?
    public let text: String
    /// 行内变化区间（字符偏移），用于高亮单词级改动。
    public var highlight: Range<Int>?
    /// 末尾提示行标记整个预览已截断，界面可同时提供完整导出。
    public var isPreviewLimit = false
    public internal(set) var tabbedText: String?
    public internal(set) var hasCarriageReturn = false

    /// 原始内容：保留制表符，不含行尾回车。text 则把每个制表符展开成 4 个空格，用于比较和测宽。
    public var sourceText: String { tabbedText ?? text }

    /// highlight 对应到 sourceText 的 UTF-16 区间。
    public var sourceHighlight: NSRange? {
        guard let highlight, !highlight.isEmpty else { return nil }
        var column = 0, offset = 0, start: Int?
        for character in sourceText {
            let end = column + (character == "\t" ? 4 : 1)
            if start == nil, end > highlight.lowerBound { start = offset }
            offset += character.utf16.count
            column = end
            if column >= highlight.upperBound { break }
        }
        return start.map { NSRange(location: $0, length: offset - $0) }
    }

    public var visibleWhitespace: String {
        sourceText.replacingOccurrences(of: " ", with: "·").replacingOccurrences(of: "\t", with: "→   ")
            + (hasCarriageReturn ? "␍" : "")
    }
}

public enum DiffParser {
    public static let lineLimit = 30_000
    public static let truncationMessage = "Diff preview limit reached. Remaining content is hidden."

    static let byteLimit = 4 * 1024 * 1024
    static let lineByteLimit = 8 * 1024
    static let highlightByteLimit = 1_024

    public static func parse(_ text: String) -> [DiffLine] {
        var parser = DiffPreviewParser()
        var input = text
        input.withUTF8 { parser.consume($0) }
        return parser.finish()
    }

    static func hunkStart(_ line: String) -> (Int, Int) {
        var old = 0, new = 0
        for token in line.split(separator: " ") {
            if token.hasPrefix("-"), old == 0 { old = Int(token.dropFirst().split(separator: ",").first ?? "") ?? 0 }
            if token.hasPrefix("+"), new == 0 { new = Int(token.dropFirst().split(separator: ",").first ?? "") ?? 0 }
        }
        return (old, new)
    }

    /// 同等数量的删除行紧跟新增行时逐行配对，标出公共前后缀之外的差异部分。
    static func highlightWordChanges(_ lines: inout [DiffLine]) {
        var index = 0
        while index < lines.count {
            guard lines[index].kind == .removed else { index += 1; continue }
            let removedStart = index
            while index < lines.count, lines[index].kind == .removed { index += 1 }
            let addedStart = index
            while index < lines.count, lines[index].kind == .added { index += 1 }
            let removedCount = addedStart - removedStart, addedCount = index - addedStart
            guard removedCount == addedCount, removedCount > 0 else { continue }
            for offset in 0..<removedCount {
                var oldText = lines[removedStart + offset].text, newText = lines[addedStart + offset].text
                guard oldText.utf8.count <= highlightByteLimit, newText.utf8.count <= highlightByteLimit else { continue }
                let edges = oldText.withUTF8 { old in newText.withUTF8 { new in asciiChange(old, new) } }
                if let edges {
                    lines[removedStart + offset].highlight = edges.old
                    lines[addedStart + offset].highlight = edges.new
                    continue
                }
                let old = Array(oldText), new = Array(newText)
                var prefix = 0
                while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
                var suffix = 0
                while suffix < old.count - prefix, suffix < new.count - prefix,
                      old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
                guard prefix + suffix > 0 else { continue }
                if prefix < old.count - suffix { lines[removedStart + offset].highlight = prefix..<(old.count - suffix) }
                if prefix < new.count - suffix { lines[addedStart + offset].highlight = prefix..<(new.count - suffix) }
            }
        }
    }

    /// Printable ASCII has one byte per character. Unicode and control characters
    /// (including CR/LF graphemes) retain the character-based comparison above.
    private static func asciiChange(_ old: UnsafeBufferPointer<UInt8>, _ new: UnsafeBufferPointer<UInt8>)
        -> (old: Range<Int>?, new: Range<Int>?)? {
        guard old.allSatisfy({ (32..<127).contains($0) }), new.allSatisfy({ (32..<127).contains($0) }) else { return nil }
        let limit = min(old.count, new.count)
        var prefix = 0
        while prefix < limit, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < limit - prefix, old[old.count - suffix - 1] == new[new.count - suffix - 1] { suffix += 1 }
        guard prefix + suffix > 0 else { return (nil, nil) }
        return (prefix < old.count - suffix ? prefix..<(old.count - suffix) : nil,
                prefix < new.count - suffix ? prefix..<(new.count - suffix) : nil)
    }

}

/// 按 LF 字节拆行，管道分块可以落在 CRLF 或多字节 UTF-8 字符中间。
struct DiffPreviewParser {
    private var lines: [DiffLine] = []
    private var oldLine = 0, newLine = 0
    private var inHunk = false, combined = false
    private var partial: [UInt8] = []
    private var clippedLine = false
    private var hasClippedLines = false
    private var bytesRead = 0
    private(set) var truncated = false

    mutating func consume(_ chunk: UnsafeBufferPointer<UInt8>) {
        var start = 0
        let end = min(chunk.count, DiffParser.byteLimit - bytesRead)
        bytesRead += end
        while start < end, !truncated {
            let newline = chunk[start..<end].firstIndex(of: 10)
            let stop = newline ?? end
            let limit = min(stop - start, DiffParser.lineByteLimit - partial.count)
            partial.append(contentsOf: chunk[start..<(start + limit)])
            if limit < stop - start { clippedLine = true }
            if newline != nil { flushLine() }
            start = stop + 1
        }
        if end < chunk.count, !truncated {
            if !partial.isEmpty {
                clippedLine = true
                flushLine()
            }
            truncated = true
        }
    }

    mutating func finish() -> [DiffLine] {
        if !partial.isEmpty, !truncated { flushLine() }
        if truncated || hasClippedLines {
            let notice = truncated ? DiffParser.truncationMessage : "Long lines have been shortened in this preview."
            lines.append(DiffLine(id: lines.count, kind: .meta, oldNumber: nil, newNumber: nil, text: notice, isPreviewLimit: true))
        }
        DiffParser.highlightWordChanges(&lines)
        return lines
    }

    private mutating func flushLine() {
        guard lines.count < DiffParser.lineLimit else { truncated = true; return }
        let carriageReturn = partial.last == 13 && !clippedLine
        if carriageReturn { partial.removeLast() }
        // 字节上限可能截在多字节字符中间，只保留其前完整的 UTF-8 内容。
        if clippedLine, let lead = partial.lastIndex(where: { $0 & 0xc0 != 0x80 }) {
            let byte = partial[lead]
            let length = byte < 0x80 ? 1 : byte < 0xe0 ? 2 : byte < 0xf0 ? 3 : 4
            if partial.count - lead < length { partial.removeSubrange(lead...) }
        }
        var line = String(decoding: partial, as: UTF8.self)
        if clippedLine {
            line += " … [line truncated]"
            hasClippedLines = true
        }
        partial.removeAll(keepingCapacity: true)
        clippedLine = false
        if line.hasPrefix("diff ") { inHunk = false; return }
        if line.hasPrefix("@@") {
            inHunk = true
            combined = line.hasPrefix("@@@")
            let numbers = DiffParser.hunkStart(line)
            oldLine = numbers.0
            newLine = numbers.1
            lines.append(DiffLine(id: lines.count, kind: .hunk, oldNumber: nil, newNumber: nil, text: line))
            return
        }
        if !inHunk {
            if line.hasPrefix("Binary files") {
                lines.append(DiffLine(id: lines.count, kind: .meta, oldNumber: nil, newNumber: nil, text: "Binary file"))
            }
            return
        }
        if line.hasPrefix("\\") {
            lines.append(DiffLine(id: lines.count, kind: .meta, oldNumber: nil, newNumber: nil, text: line))
            return
        }
        let bytes = line.utf8
        let raw = String(decoding: bytes.dropFirst(combined ? 2 : 1), as: UTF8.self)
        let hasTabs = raw.utf8.contains(9)
        let body = hasTabs ? raw.replacingOccurrences(of: "\t", with: "    ") : raw
        let count = lines.count
        defer {
            if lines.count > count {
                if hasTabs { lines[count].tabbedText = raw }
                lines[count].hasCarriageReturn = carriageReturn
            }
        }
        if combined {
            let marks = bytes.prefix(2)
            if marks.contains(45) {
                lines.append(DiffLine(id: lines.count, kind: .removed, oldNumber: nil, newNumber: nil, text: body))
            } else if marks.contains(43) {
                lines.append(DiffLine(id: lines.count, kind: .added, oldNumber: nil, newNumber: newLine, text: body))
                newLine += 1
            } else {
                lines.append(DiffLine(id: lines.count, kind: .context, oldNumber: nil, newNumber: newLine, text: body))
                newLine += 1
            }
            return
        }
        guard let marker = bytes.first else {
            // 末尾空行
            return
        }
        switch marker {
        case 43:
            lines.append(DiffLine(id: lines.count, kind: .added, oldNumber: nil, newNumber: newLine, text: body))
            newLine += 1
        case 45:
            lines.append(DiffLine(id: lines.count, kind: .removed, oldNumber: oldLine, newNumber: nil, text: body))
            oldLine += 1
        case 32:
            lines.append(DiffLine(id: lines.count, kind: .context, oldNumber: oldLine, newNumber: newLine, text: body))
            oldLine += 1
            newLine += 1
        default:
            inHunk = false
        }
    }
}
