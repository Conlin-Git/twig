import Foundation

/// git 命令失败时抛出，`output` 合并了 stderr 与 stdout（hook 输出常写在 stdout）。
public struct GitError: LocalizedError, Sendable {
    public let command: String
    public let status: Int32
    public let output: String

    public var errorDescription: String? {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "git \(command) exited with code \(status)" : text
    }
}

public struct GitOutput: Sendable {
    public let status: Int32
    public let data: Data
    public let errorText: String
    public var text: String { String(decoding: data, as: UTF8.self) }
}

final class LockedData: @unchecked Sendable {
    private var storage = Data()
    private let lock = NSLock()

    @discardableResult
    func append(_ chunk: Data) -> String {
        lock.lock(); defer { lock.unlock() }
        storage.append(chunk)
        return String(decoding: storage, as: UTF8.self)
    }

    func set(_ data: Data) {
        lock.lock(); storage = data; lock.unlock()
    }

    var data: Data { lock.lock(); defer { lock.unlock() }; return storage }
    var string: String { String(decoding: data, as: UTF8.self) }
}

/// GUI 应用启动时 PATH 很短，提交 hook（husky / lint-staged）需要 node 等命令，
/// 因此从用户的登录 shell 取一次 PATH。
public enum ShellEnvironment {
    public static let shared: [String: String] = make()

    static func make() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let fallback = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        if let path = loginShellPath() {
            let existing = Set(path.components(separatedBy: ":"))
            env["PATH"] = ([path] + fallback.filter { !existing.contains($0) }).joined(separator: ":")
        } else {
            env["PATH"] = (fallback + [env["PATH"] ?? ""]).filter { !$0.isEmpty }.joined(separator: ":")
        }
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_PAGER"] = "cat"
        env["PAGER"] = "cat"
        env["GIT_EDITOR"] = "true"
        env["GIT_MERGE_AUTOEDIT"] = "no"
        return env
    }

    static func loginShellPath() -> String? {
        let configured = ProcessInfo.processInfo.environment["SHELL"] ?? ""
        let shell = configured.isEmpty ? "/bin/zsh" : configured
        let marker = "__TWIG_PATH_MARKER__"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-ilc", "printf '%s%s%s' '\(marker)' \"$PATH\" '\(marker)'"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let buffer = LockedData()
        let done = DispatchSemaphore(value: 0)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            // shell 插件可能留下后台进程占住管道，看到两个标记即可结束，不等 EOF。
            if chunk.isEmpty || buffer.append(chunk).components(separatedBy: marker).count >= 3 {
                handle.readabilityHandler = nil
                done.signal()
            }
        }
        do { try process.run() } catch { return nil }
        _ = done.wait(timeout: .now() + 6)
        pipe.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
        let parts = buffer.string.components(separatedBy: marker)
        guard parts.count >= 3 else { return nil }
        let path = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }
}

public enum Git {
    public static let executable: String = {
        for directory in (ShellEnvironment.shared["PATH"] ?? "").split(separator: ":") {
            let candidate = "\(directory)/git"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return "/usr/bin/git"
    }()

    /// 在后台线程执行 git；`readOnly` 的查询不抢 index.lock，避免与用户终端里的 git 冲突。
    @discardableResult
    public static func run(_ arguments: [String], in directory: URL, input: String? = nil,
                           readOnly: Bool = false, allowedStatus: Set<Int32> = [0],
                           environment extra: [String: String] = [:]) async throws -> GitOutput {
        let activityLog = GitActivityLog.current
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try runSync(arguments, in: directory, input: input,
                                                               readOnly: readOnly, allowedStatus: allowedStatus,
                                                               environment: extra, activityLog: activityLog))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    static func configuredProcess(_ arguments: [String], in directory: URL,
                                  readOnly: Bool, environment extra: [String: String] = [:]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        let usesRemote = arguments.first.map { ["clone", "fetch", "pull", "push", "ls-remote", "submodule", "lfs"].contains($0) } ?? false
        let credentialConfig = usesRemote ? HostingAccount.gitConfiguration(for: HostingAccount.saved) : []
        process.arguments = ["-c", "core.quotepath=false", "-c", "color.ui=false"] + credentialConfig + arguments
        process.currentDirectoryURL = directory
        var environment = ShellEnvironment.shared
        if readOnly { environment["GIT_OPTIONAL_LOCKS"] = "0" }
        environment.merge(extra) { _, new in new }
        process.environment = environment
        return process
    }

    public static func runSync(_ arguments: [String], in directory: URL, input: String? = nil,
                               readOnly: Bool = false, allowedStatus: Set<Int32> = [0],
                               environment extra: [String: String] = [:],
                               activityLog: GitActivityLog? = GitActivityLog.current) throws -> GitOutput {
        let process = configuredProcess(arguments, in: directory, readOnly: readOnly, environment: extra)
        let output = Pipe(), error = Pipe()
        process.standardOutput = output
        process.standardError = error
        let inputPipe = input == nil ? nil : Pipe()
        process.standardInput = inputPipe ?? FileHandle.nullDevice
        // Both pipes can finish before Foundation publishes the exit status.
        // Wake this worker on termination instead of spinning a worker run loop.
        let group = DispatchGroup()
        group.enter()
        process.terminationHandler = { _ in group.leave() }
        do {
            try process.run()
        } catch {
            group.leave()
            throw error
        }
        if let inputPipe, let input {
            DispatchQueue.global().async {
                inputPipe.fileHandleForWriting.write(Data(input.utf8))
                try? inputPipe.fileHandleForWriting.close()
            }
        }
        let errorBuffer = LockedData()
        group.enter()
        DispatchQueue.global().async {
            errorBuffer.set(error.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        let errorText = errorBuffer.string
        let result = GitOutput(status: process.terminationStatus, data: data, errorText: errorText)
        activityLog?.append(arguments: arguments, result: result, readOnly: readOnly)
        guard allowedStatus.contains(process.terminationStatus) else {
            let combined = [errorText, String(decoding: data, as: UTF8.self)]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            throw GitError(command: arguments.first ?? "", status: process.terminationStatus, output: combined)
        }
        return result
    }
}
