import AppKit

/// diff 可能从多行注释的中间开始，只为能在单行识别的词着色。保留原文和所有 UTF-16 位置。
enum DiffSyntax {
    enum Language { case code, script, markdown }
    static func language(for path: String?) -> Language? {
        guard let path else { return nil }
        switch (path as NSString).pathExtension.lowercased() {
        case "swift", "kt", "java", "c", "cpp", "h", "hpp", "m", "mm", "go", "rs", "cs",
             "js", "jsx", "ts", "tsx", "json", "vue", "css", "scss", "strings": return .code
        case "py", "rb", "sh", "bash", "zsh", "yaml", "yml", "toml": return .script
        case "md", "markdown": return .markdown
        default: return nil
        }
    }

    private static let keywords: Set<String> = [
        "actor", "as", "async", "await", "break", "case", "catch", "class", "const", "continue", "def", "default", "defer", "do",
        "else", "enum", "export", "extends", "extension", "false", "final", "fn", "for", "from", "func", "function", "guard", "if",
        "impl", "import", "in", "init", "interface", "internal", "is", "let", "new", "nil", "null", "of", "override", "private",
        "protected", "protocol", "public", "return", "self", "static", "struct", "switch", "throw", "throws", "true", "try",
        "type", "typealias", "var", "void", "while", "with", "yield"
    ]
    private static let literals = #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\b\d+(?:\.\d+)?\b|\b[a-zA-Z_]\w*\b"#
    private static let code = try! NSRegularExpression(pattern: "//.*|" + literals)
    private static let script = try! NSRegularExpression(pattern: "#.*|" + literals)
    private static let keyword = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.44, green: 0.77, blue: 1, alpha: 1) : NSColor(srgbRed: 0, green: 0.28, blue: 0.60, alpha: 1)
    }
    private static let number = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.82, green: 0.93, blue: 0.65, alpha: 1) : NSColor(srgbRed: 0.26, green: 0.36, blue: 0.06, alpha: 1)
    }

    static func highlight(_ text: NSMutableAttributedString, language: Language, rows: [CodeRow], starts: [Int]) {
        guard text.length <= 150_000, rows.count <= 3_000 else { return }
        let string = text.string
        let source = string as NSString
        let expression = language == .script ? script : code
        text.beginEditing()
        defer { text.endEditing() }
        for (i, row) in rows.enumerated() where row.style == .code {
            let end = i + 1 < starts.count ? starts[i + 1] - 1 : text.length
            let range = NSRange(location: starts[i], length: end - starts[i])
            guard range.length > 0, range.length <= 2048 else { continue }
            if language == .markdown {
                if row.text.hasPrefix("#") { text.addAttribute(.foregroundColor, value: keyword, range: range) }
                continue
            }
            expression.enumerateMatches(in: string, range: range) { result, _, _ in
                guard let result else { return }
                let token = source.substring(with: result.range)
                let color: NSColor
                switch token.first {
                case "/", "#": color = .secondaryLabelColor
                case "\"", "'": color = .systemOrange
                default:
                    if token.first?.isNumber == true { color = number }
                    else if keywords.contains(token) || token.first?.isUppercase == true { color = keyword }
                    else { return }
                }
                text.addAttribute(.foregroundColor, value: color, range: result.range)
            }
        }
    }
}
