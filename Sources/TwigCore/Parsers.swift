import Foundation

private func nulFields(_ data: Data) -> [String] {
    data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
}

/// `git status --porcelain=v1 -z`
public enum StatusParser {
    public static func parse(_ data: Data) -> WorkingStatus {
        let fields = nulFields(data)
        var staged: [FileChange] = [], unstaged: [FileChange] = []
        var index = 0
        while index < fields.count {
            let entry = fields[index].utf8
            index += 1
            guard entry.count >= 4 else { continue }
            let x = Character(UnicodeScalar(entry[entry.startIndex]))
            let y = Character(UnicodeScalar(entry[entry.index(after: entry.startIndex)]))
            let path = String(decoding: entry.dropFirst(3), as: UTF8.self)
            var oldPath: String?
            if "RC".contains(x) || "RC".contains(y), index < fields.count {
                oldPath = fields[index]
                index += 1
            }
            if x == "!" { continue }
            if x == "?" {
                unstaged.append(FileChange(path: path, kind: .untracked, staged: false))
                continue
            }
            if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") {
                unstaged.append(FileChange(path: path, kind: .conflicted, staged: false, conflictCode: String([x, y])))
                continue
            }
            if x != " " {
                staged.append(FileChange(path: path, oldPath: "RC".contains(x) ? oldPath : nil,
                                                kind: ChangeKind(code: x), staged: true))
            }
            if y != " " {
                unstaged.append(FileChange(path: path, oldPath: "RC".contains(y) ? oldPath : nil, kind: ChangeKind(code: y), staged: false))
            }
        }
        let order: (FileChange, FileChange) -> Bool = { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        staged.sort(by: order)
        unstaged.sort(by: order)
        return WorkingStatus(staged: staged, unstaged: unstaged)
    }
}

/// `git for-each-ref --format=RefParser.format refs/heads refs/remotes`
public enum RefParser {
    public static let format = "%(refname)%1f%(upstream:short)%1f%(upstream:track,nobracket)%1f%(HEAD)%1f%(objectname)"

    public static func parse(_ text: String) -> [BranchRef] {
        text.split(separator: "\n").compactMap { line -> BranchRef? in
            let fields = line.components(separatedBy: "\u{1f}")
            guard fields.count >= 5 else { return nil }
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
                guard !name.hasSuffix("/HEAD"), let slash = name.firstIndex(of: "/") else { return nil }
                return BranchRef(fullName: fullName, name: name, isRemote: true, remote: String(name[..<slash]),
                                 upstream: nil, ahead: 0, behind: 0, upstreamGone: false, isHead: false, sha: fields[4])
            }
            return nil
        }
    }

    static func track(_ text: String) -> (Int, Int, Bool) {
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

/// `git log -z --format=LogParser.format`
public enum LogParser {
    public static let format = "%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%D%x1f%s%x1f%b"

    public static func parse(_ data: Data, remotes: Set<String>, hiding hidden: Set<String> = []) -> [Commit] {
        nulFields(data).compactMap { record -> Commit? in
            let fields = record.trimmingCharacters(in: .newlines).components(separatedBy: "\u{1f}")
            guard fields.count >= 7, !fields[0].isEmpty else { return nil }
            return Commit(sha: fields[0],
                          parents: fields[1].split(separator: " ").map(String.init),
                          author: fields[2],
                          email: fields[3],
                          date: Date(timeIntervalSince1970: TimeInterval(fields[4]) ?? 0),
                          refs: refLabels(fields[5], remotes: remotes).filter { label in
                              switch label.kind {
                              case .head, .local: !hidden.contains("refs/heads/" + label.name)
                              case .remote: !hidden.contains("refs/remotes/" + label.name)
                              case .tag: !hidden.contains("refs/tags/" + label.name)
                              }
                          },
                          subject: fields[6],
                          hasBody: fields.count > 7 && !fields[7...].joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    public static func refLabels(_ decoration: String, remotes: Set<String>) -> [RefLabel] {
        var labels: [RefLabel] = []
        for part in decoration.components(separatedBy: ", ") where !part.isEmpty {
            if part.hasPrefix("HEAD -> ") {
                labels.append(RefLabel(name: String(part.dropFirst("HEAD -> ".count)), kind: .head))
            } else if part == "HEAD" {
                labels.append(RefLabel(name: "HEAD", kind: .head))
            } else if part.hasPrefix("tag: ") {
                labels.append(RefLabel(name: String(part.dropFirst("tag: ".count)), kind: .tag))
            } else if let slash = part.firstIndex(of: "/"), remotes.contains(String(part[..<slash])) {
                if !part.hasSuffix("/HEAD") { labels.append(RefLabel(name: part, kind: .remote)) }
            } else {
                labels.append(RefLabel(name: part, kind: .local))
            }
        }
        return labels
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

    public var visibleWhitespace: String {
        (tabbedText ?? text).replacingOccurrences(of: " ", with: "·").replacingOccurrences(of: "\t", with: "→   ")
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
                let oldText = lines[removedStart + offset].text, newText = lines[addedStart + offset].text
                guard oldText.utf8.count <= highlightByteLimit, newText.utf8.count <= highlightByteLimit else { continue }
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
