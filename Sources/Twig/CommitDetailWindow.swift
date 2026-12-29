import AppKit
import SwiftUI
import TwigCore

/// 独立窗口有自己的提交选择与详情标签，浏览父提交不会改变主窗口。只读取要看的提交，不加载历史、引用和远程。
@MainActor
final class CommitDetailWindow: NSWindowController, NSWindowDelegate {
    private var model: RepositoryModel?
    private static var opened: [ObjectIdentifier: CommitDetailWindow] = [:]

    static func show(_ commit: Commit, from source: RepositoryModel) {
        let model = RepositoryModel(info: source.info)
        model.detailMode = source.detailMode
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 560),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        let controller = CommitDetailWindow(window: window)
        controller.model = model
        window.contentView = NSHostingView(rootView: CommitDetailView(repo: model, selection: model.historySelectionSignal,
                                                                      detail: model.commitDetailSignal, separate: true)
            .modifier(FailureAlert(repo: model)))
        window.title = source.info.title + " — Commit Details"
        window.minSize = NSSize(width: 620, height: 310)
        window.isReleasedWhenClosed = false
        window.delegate = controller
        window.center()
        opened[ObjectIdentifier(controller)] = controller
        if AppDelegate.shared.quiet {
            window.placeQuietly()
            window.orderBack(nil)
        } else {
            controller.showWindow(nil)
        }
        model.showOnly(commit, remoteRefs: Set(source.branches.lazy.filter(\.isRemote).map(\.fullName)))
    }

    static func bringForward(_ model: RepositoryModel) {
        opened.values.first { $0.model === model }?.showWindow(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model?.shutdown()
        Self.opened.removeValue(forKey: ObjectIdentifier(self))
    }
}
