import AppKit
import SwiftUI

/// 应用与作者信息（参考 SnipGo 的关于页）。
@MainActor
enum AppInfo {
    static let name = "Twig"
    static let author = "Conlin"
    static let authorGitHub = "Conlin-Git"
    static let authorURL = URL(string: "https://github.com/Conlin-Git")!

    static var repositoryURL: URL { URL(string: "https://github.com/" + Updater.shared.repository)! }
    static var issuesURL: URL { repositoryURL.appendingPathComponent("issues") }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    static var copyright: String { "© \(Calendar.current.component(.year, from: Date())) \(author)" }
}

/// Twig › About Twig：图标、版本、检查更新、作者与 GitHub 信息。
@MainActor
final class AboutWindowController {
    static let shared = AboutWindowController()

    private(set) var window: NSWindow?

    func show() {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 480),
                                  styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "About Twig"
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: AboutView())
            window.center()
            self.window = window
        }
        if AppDelegate.shared.quiet {
            window?.setFrameOrigin(NSPoint(x: -12000, y: 80))
            window?.orderBack(nil)
        } else {
            window?.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }
}

struct AboutView: View {
    @State private var checking = false

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 112, height: 112)
                .padding(.bottom, 10)
            Text(AppInfo.name)
                .font(.system(size: 26, weight: .semibold))
            Text("Version \(AppInfo.version)")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            Button {
                checking = true
                Task {
                    await Updater.shared.check(userInitiated: true)
                    checking = false
                }
            } label: {
                if checking {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking…") }
                } else {
                    Text("Check for Updates")
                }
            }
            .disabled(checking)
            .padding(.top, 10)
            Text("A Fork-style Git client for macOS")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 12)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 16) {
                infoRow("Author:") { Text(AppInfo.author) }
                infoRow("GitHub:") { Link("@\(AppInfo.authorGitHub)", destination: AppInfo.authorURL) }
                infoRow("Project:") {
                    HStack(spacing: 8) {
                        Link(AppInfo.repositoryURL.absoluteString, destination: AppInfo.repositoryURL)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(AppInfo.repositoryURL.absoluteString, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .help("Copy project URL")
                    }
                }
                infoRow("Feedback:") { Link("GitHub Issues", destination: AppInfo.issuesURL) }
            }
            .font(.system(size: 14))
            .padding(.top, 28)

            Text(AppInfo.copyright)
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
                .padding(.top, 30)
        }
        .padding(.horizontal, 50)
        .padding(.top, 36)
        .padding(.bottom, 32)
        .frame(width: 560)
    }

    private func infoRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        GridRow {
            Text(label)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 110, alignment: .trailing)
                .gridColumnAlignment(.trailing)
            content().gridColumnAlignment(.leading)
        }
    }
}
