import AppKit
import TwigCore

/// 通过 GitHub Releases 检查更新：启动时每天自动检查一次，菜单可手动检查。
/// 安装时下载 Twig.zip，校验后在应用退出后原位替换并重新打开，本机始终只保留一份。
@MainActor
final class Updater {
    static let shared = Updater()

    private let lastCheckKey = "TwigLastUpdateCheck"
    private let skippedKey = "TwigSkippedVersion"
    private var checking = false

    var repository: String {
        Bundle.main.object(forInfoDictionaryKey: "TwigUpdateRepository") as? String ?? "Conlin-Git/twig"
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    func checkOnLaunchIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: "Twig.skipAutomaticUpdates") else { return }
        let last = UserDefaults.standard.object(forKey: lastCheckKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 24 * 3600 else { return }
        Task { await check(userInitiated: false) }
    }

    func check(userInitiated: Bool) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        do {
            let release = try await fetchLatest()
            UserDefaults.standard.set(Date(), forKey: lastCheckKey)
            guard release.isNewer(than: currentVersion) else {
                if userInitiated {
                    alert("You're up to date", "Twig \(currentVersion) is the latest version.")
                }
                return
            }
            let version = release.version?.description ?? release.tagName
            if !userInitiated, UserDefaults.standard.string(forKey: skippedKey) == version { return }
            offer(release, version: version)
        } catch {
            if userInitiated { alert("Couldn't check for updates", error.localizedDescription) }
        }
    }

    private func fetchLatest() async throws -> ReleaseInfo {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            throw UpdateError("Invalid update repository: \(repository)")
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Twig/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw UpdateError("No release has been published yet.") }
        guard status == 200 else { throw UpdateError("GitHub responded with HTTP \(status).") }
        return try ReleaseInfo.decode(data)
    }

    private func offer(_ release: ReleaseInfo, version: String) {
        let alert = NSAlert()
        alert.messageText = "Twig \(version) is available"
        var notes = (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if notes.count > 1200 { notes = String(notes.prefix(1200)) + "…" }
        alert.informativeText = "You have \(currentVersion)." + (notes.isEmpty ? "" : "\n\n" + notes)
        alert.addButton(withTitle: release.archive == nil ? "View Release" : "Install and Relaunch")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Skip This Version")
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if let archive = release.archive {
                Task { await install(archive.browserDownloadUrl, version: version, page: release.htmlUrl) }
            } else {
                NSWorkspace.shared.open(release.htmlUrl)
            }
        case .alertThirdButtonReturn:
            UserDefaults.standard.set(version, forKey: skippedKey)
        default:
            break
        }
    }

    // MARK: - 安装

    private func install(_ archive: URL, version: String, page: URL) async {
        let progress = ProgressPanel(title: "Downloading Twig \(version)…")
        progress.show()
        do {
            let newApp = try await download(archive, expectedVersion: version)
            progress.close()
            try relaunch(replacingWith: newApp)
        } catch {
            progress.close()
            let alert = NSAlert()
            alert.messageText = "Update failed"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "Open Release Page")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(page) }
        }
    }

    /// 下载并解压，校验包标识、版本与签名完整性，返回解压出的 Twig.app。
    private func download(_ url: URL, expectedVersion: String) async throws -> URL {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("TwigUpdate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.setValue("Twig/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (file, response) = try await URLSession.shared.download(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError("Download failed.") }
        let zip = work.appendingPathComponent("Twig.zip")
        try FileManager.default.moveItem(at: file, to: zip)
        try await UpdateSignature.verify(zip, from: url)
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
        guard let app = try FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" }),
              let bundle = Bundle(url: app) else { throw UpdateError("The download does not contain Twig.app.") }
        guard bundle.bundleIdentifier == Bundle.main.bundleIdentifier else { throw UpdateError("The downloaded app is not Twig.") }
        let downloaded = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        guard downloaded == expectedVersion else { throw UpdateError("The downloaded version does not match the release.") }
        guard let new = AppVersion(downloaded), let old = AppVersion(currentVersion), new > old else {
            throw UpdateError("The downloaded app (\(downloaded)) is not newer than \(currentVersion).")
        }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        try UpdateSignature.verifyIdentity(of: app)
        return app
    }

    /// 退出后由脚本原位替换应用并重新打开；替换失败时恢复旧版本。
    private func relaunch(replacingWith newApp: URL) throws {
        let target = Bundle.main.bundleURL
        let parent = target.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw UpdateError("No permission to replace \(target.path).")
        }
        func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let backup = target.path + ".old"
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        let script = """
        while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done
        rm -rf \(quote(backup))
        if mv \(quote(target.path)) \(quote(backup)) && mv \(quote(newApp.path)) \(quote(target.path)); then
            rm -rf \(quote(backup))
        else
            [ -d \(quote(backup)) ] && [ ! -d \(quote(target.path)) ] && mv \(quote(backup)) \(quote(target.path))
        fi
        xattr -dr com.apple.quarantine \(quote(target.path)) 2>/dev/null
        \(lsregister) -f \(quote(target.path))
        open \(quote(target.path))
        rm -rf \(quote(newApp.deletingLastPathComponent().deletingLastPathComponent().path))
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", script]
        try process.run()
        NSApp.terminate(nil)
    }

    private func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError("\((tool as NSString).lastPathComponent) failed (exit \(process.terminationStatus)).")
        }
    }

    private func alert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate()
        alert.runModal()
    }
}

struct UpdateError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// 下载期间的小进度面板。
@MainActor
private final class ProgressPanel {
    private let panel: NSPanel

    init(title: String) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 90),
                        styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "Software Update"
        let label = NSTextField(labelWithString: title)
        let indicator = NSProgressIndicator()
        indicator.style = .bar
        indicator.isIndeterminate = true
        indicator.startAnimation(nil)
        let stack = NSStackView(views: [label, indicator])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        indicator.widthAnchor.constraint(equalToConstant: 280).isActive = true
        panel.contentView = stack
        panel.center()
    }

    func show() { panel.makeKeyAndOrderFront(nil) }
    func close() { panel.close() }
}
