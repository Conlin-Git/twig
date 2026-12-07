import AppKit
import SwiftUI
import TwigCore

/// 独立窗口有自己的提交选择与详情标签，浏览父提交不会改变主窗口。
@MainActor
final class CommitDetailWindow: NSWindowController, NSWindowDelegate {
    private var model: RepositoryModel?
    private var initialLoad: Task<Void, Never>?
    private static var opened: [ObjectIdentifier: CommitDetailWindow] = [:]

    static func show(_ commit: Commit, from source: RepositoryModel) {
        let model = RepositoryModel(info: source.info)
        model.detailMode = source.detailMode
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 560),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        let controller = CommitDetailWindow(window: window)
        controller.model = model
        window.contentView = NSHostingView(rootView: CommitDetailView(repo: model, selection: model.historySelectionSignal,
                                                                      detail: model.commitDetailSignal, separate: true))
        window.title = source.info.title + " — Commit Details"
        window.minSize = NSSize(width: 620, height: 310)
        window.isReleasedWhenClosed = false
        window.delegate = controller
        window.center()
        opened[ObjectIdentifier(controller)] = controller
        if AppDelegate.shared.quiet {
            window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
            window.orderBack(nil)
        } else {
            controller.showWindow(nil)
        }
        model.section = .commits
        controller.initialLoad = Task {
            await model.refresh(.remotes)
            if !Task.isCancelled { model.revealCommit(commit.sha) }
        }
    }

    func windowWillClose(_ notification: Notification) {
        initialLoad?.cancel()
        Self.opened.removeValue(forKey: ObjectIdentifier(self))
    }
}
