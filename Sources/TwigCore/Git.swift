import Foundation

/// git 命令失败时抛出，`output` 合并了 stderr 与 stdout（hook 输出常写在 stdout）。
public struct GitError: LocalizedError, Sendable {
    public let command: String
    public let status: Int32
    public let output: String

    /// 多步操作（如创建标签后推送）靠它看出是哪一步失败。
    var summary: String { "git \(command) exited with code \(status)" }

    public var errorDescription: String? {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? summary : text + "\n\n(\(summary))"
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
        env = withEnglishMessages(env)
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_PAGER"] = "cat"
        env["PAGER"] = "cat"
        env["GIT_EDITOR"] = "true"
        env["GIT_MERGE_AUTOEDIT"] = "no"
        return env
    }

    /// 按错误文字判断的分支（未合并、远程引用不存在等）依赖英文输出；字符编码仍用用户的设置。
    static func withEnglishMessages(_ environment: [String: String]) -> [String: String] {
        var env = environment
        // LC_ALL 会压过 LC_MESSAGES，改由 LANG 提供它原来设定的区域和编码。
        if let all = env.removeValue(forKey: "LC_ALL"), !all.isEmpty {
            env["LANG"] = all
            for key in env.keys where key.hasPrefix("LC_") { env[key] = nil }
        }
        if env["LANG"]?.isEmpty ?? true { env["LANG"] = "en_US.UTF-8" }
        env["LC_MESSAGES"] = "C"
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

/// 终止正在运行的 Git 进程。只读查询随界面任务取消；网络命令由用户在操作进行中取消；
/// 其他写操作始终等待 Git 自行完成。
public final class GitCancellation: @unchecked Sendable {
    /// 当前操作的取消句柄，网络命令执行时自动登记到这里。
    @TaskLocal public static var current: GitCancellation?

    enum Scope {
        /// 命令只传输数据（fetch、push、clone 和只读查询），可以整组终止。
        case all
        /// 传输之后还会改动工作区（pull、submodule update）：只终止其中负责传输的子进程，由 git 自己报错退出。
        /// 已经在合并或检出时不打断，免得留下检出一半的文件和看不见的自动储藏。
        case transfer
    }

    private let lock = NSLock()
    private var cancelled = false
    private var interrupted = false
    private var process: Process?
    private var scope = Scope.all

    public init() {}

    /// 确实终止了进程。取消得太晚、命令照常结束时为 false。
    var didInterrupt: Bool { lock.withLock { interrupted } }

    func checkCancellation() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }

    func launch(_ child: Process, scope: Scope = .all) throws {
        try lock.withLock {
            if cancelled { interrupted = true; throw CancellationError() }
            try child.run()
            process = child
            self.scope = scope
        }
    }

    public func cancel() {
        let target = lock.withLock { () -> (pid: pid_t, scope: Scope)? in
            guard !cancelled else { return nil }
            cancelled = true
            guard let process, process.isRunning else { return nil }
            let pid = process.processIdentifier
            if scope == .all {
                // Process 让子进程自成一组，terminate 会连同 ssh、git-remote-https 等一起终止。
                interrupted = true
                process.terminate()
            }
            return (pid, scope)
        }
        guard let target else { return }
        switch target.scope {
        case .all:
            guard getpgid(target.pid) == target.pid || kill(-target.pid, 0) == 0 else { return }
            // git 已退出但卡住的 ssh 忽略了 SIGTERM 时，强制结束整组。
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if kill(-target.pid, 0) == 0 { kill(-target.pid, SIGKILL) }
            }
        case .transfer:
            DispatchQueue.global().async { self.stopTransfers(of: target.pid) }
        }
    }

    /// submodule 下载失败会重试，因此持续终止新出现的传输进程，直到主进程退出。
    private func stopTransfers(of leader: pid_t) {
        var firstSeen: [pid_t: Date] = [:], exited: Date?
        while true {
            if exited == nil, !lock.withLock({ process?.isRunning == true }) { exited = Date() }
            if let exited, firstSeen.isEmpty || Date().timeIntervalSince(exited) > 10 { return }
            let running = ProcessGroup.transfers(in: leader)
            for pid in running {
                if let seen = firstSeen[pid] {
                    if Date().timeIntervalSince(seen) > 2 { kill(pid, SIGKILL) }
                } else if kill(pid, SIGTERM) == 0 {
                    firstSeen[pid] = Date()
                    lock.withLock { interrupted = true }
                }
            }
            // fetch 退出后，忽略了 SIGTERM 的 ssh 不再是它的后代，仍要跟到底。
            for (pid, seen) in firstSeen where !running.contains(pid) {
                if kill(pid, 0) != 0 || getpgid(pid) != leader { firstSeen[pid] = nil }
                else if Date().timeIntervalSince(seen) > 2 { kill(pid, SIGKILL) }
            }
            usleep(100_000)
        }
    }
}

/// 查看某个 git 命令所在进程组里的进程。
enum ProcessGroup {
    /// 正在传输的进程：git fetch / clone 及其全部后代（git-remote-https、ssh、index-pack 等）。
    static func transfers(in group: pid_t) -> Set<pid_t> {
        var pids = [pid_t](repeating: 0, count: 256)
        let bytes = proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(group), &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        let members = pids.prefix(max(0, Int(bytes) / MemoryLayout<pid_t>.size)).filter { $0 > 0 && $0 != group }
        var children: [pid_t: [pid_t]] = [:]
        for pid in members {
            var info = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { continue }
            children[pid_t(info.pbi_ppid), default: []].append(pid)
        }
        var result = Set<pid_t>()
        var queue = members.filter { pid in
            Git.subcommand(Array(arguments(of: pid).dropFirst())).first.map { ["fetch", "clone"].contains($0) } ?? false
        }
        while let pid = queue.popLast() { if result.insert(pid).inserted { queue += children[pid] ?? [] } }
        return result
    }

    private static func arguments(of pid: pid_t) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [] }
        let count = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        // 布局：argc、可执行文件路径、补零、argv[0…]。
        let strings = buffer[MemoryLayout<Int32>.size..<size]
        guard let pathEnd = strings.firstIndex(of: 0), let start = strings[pathEnd...].firstIndex(where: { $0 != 0 }) else { return [] }
        return strings[start...].split(separator: 0, maxSplits: count, omittingEmptySubsequences: false).prefix(count)
            .map { String(decoding: $0, as: UTF8.self) }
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
        let scope = readOnly ? .all : cancellationScope(arguments)
        let cancellation = readOnly ? GitCancellation() : scope == nil ? nil : GitCancellation.current
        return try await withTaskCancellationHandler {
            let result: Result<GitOutput, Error> = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: Result {
                        try execute(arguments, in: directory, input: input, readOnly: readOnly,
                                    allowedStatus: allowedStatus, environment: extra, activityLog: activityLog,
                                    cancellation: cancellation, scope: scope ?? .all)
                    })
                }
            }
            if readOnly { try Task.checkCancellation() }
            // 取消时命令可能已经成功或早已进入合并阶段，此时按它自己的结果处理。
            if !readOnly, cancellation?.didInterrupt == true, case .failure = result { throw CancellationError() }
            return try result.get()
        } onCancel: { if readOnly { cancellation?.cancel() } }
    }

    /// 跳过 -c key=value、--literal-pathspecs 等全局选项后的子命令。
    static func subcommand(_ arguments: [String]) -> ArraySlice<String> {
        var rest = arguments[...]
        while let first = rest.first, first.hasPrefix("-") { rest = rest.dropFirst(first == "-c" ? 2 : 1) }
        return rest
    }

    /// 用户可以取消的命令；nil 表示总是等它完成。
    private static func cancellationScope(_ arguments: [String]) -> GitCancellation.Scope? {
        let command = subcommand(arguments)
        switch command.first {
        case "clone", "fetch", "push", "ls-remote": return .all
        case "lfs": return command.dropFirst().first.map { ["fetch", "push"].contains($0) } == true ? .all : nil
        case "pull", "submodule": return .transfer
        default: return nil
        }
    }

    private static func usesNetwork(_ arguments: [String]) -> Bool {
        subcommand(arguments).first.map { ["clone", "fetch", "pull", "push", "ls-remote", "submodule", "lfs"].contains($0) } ?? false
    }

    static func configuredProcess(_ arguments: [String], in directory: URL,
                                  readOnly: Bool, environment extra: [String: String] = [:]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        let credentialConfig = usesNetwork(arguments) ? HostingAccount.gitConfiguration(for: HostingAccount.saved) : []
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
        try execute(arguments, in: directory, input: input, readOnly: readOnly, allowedStatus: allowedStatus,
                    environment: extra, activityLog: activityLog, cancellation: nil)
    }

    private static func execute(_ arguments: [String], in directory: URL, input: String?, readOnly: Bool,
                                allowedStatus: Set<Int32>, environment extra: [String: String],
                                activityLog: GitActivityLog?, cancellation: GitCancellation?,
                                scope: GitCancellation.Scope = .all) throws -> GitOutput {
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
            if let cancellation { try cancellation.launch(process, scope: scope) } else { try process.run() }
        } catch {
            group.leave()
            throw error
        }
        if let inputPipe, let input {
            DispatchQueue.global().async {
                let writer = inputPipe.fileHandleForWriting
                _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
                try? writer.write(contentsOf: Data(input.utf8))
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
            throw GitError(command: subcommand(arguments).first ?? "", status: process.terminationStatus, output: combined)
        }
        return result
    }
}
