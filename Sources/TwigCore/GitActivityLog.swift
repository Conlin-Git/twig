import Foundation

public final class GitActivityLog: @unchecked Sendable {
    @TaskLocal public static var current: GitActivityLog?
    private let lock = NSLock()
    private var entries = [String]()
    public init() {}

    public var text: String {
        lock.lock(); defer { lock.unlock() }
        return entries.joined(separator: "\n\n")
    }

    public func transcript(endingWith error: Error?) -> String {
        let history = text
        guard let error else { return history }
        // 命令输出已经在记录末尾时，只补上哪条命令以什么退出码失败。
        if let git = error as? GitError {
            let output = Self.clean(String(git.output.prefix(2048)))
            if !output.isEmpty, history.hasSuffix(output) { return history + "\n\n(" + git.summary + ")" }
        }
        let detail = Self.clean(String(error.localizedDescription.prefix(4096)))
        return [history, detail].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)(https?://)[^\s/]+@"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func append(arguments: [String], result: GitOutput, readOnly: Bool) {
        let args = Git.subcommand(arguments)
        guard let command = args.first else { return }
        // These operations supply ref names and switches. Other commands can include a message or config value.
        let visible = ["fetch", "push", "pull", "checkout", "switch", "rebase", "merge"].contains(command)
            ? args.joined(separator: " ") : command
        var entry = "$ git " + Self.clean(String(visible.prefix(2048)))
        // A read-only query can return an entire blob. Only its invocation belongs in the activity history.
        if !readOnly {
            let output = Self.clean(String(result.errorText.prefix(2048)) + String(decoding: result.data.prefix(2048), as: UTF8.self))
            if !output.isEmpty { entry += "\n\n" + output }
        }
        lock.lock(); defer { lock.unlock() }
        if entries.count < 64 { entries.append(entry) }
    }
}
