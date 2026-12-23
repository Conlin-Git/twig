import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// 拖动中的仓库标签（只在 Twig 进程内可见）。
    static let twigTab = UTType(exportedAs: "com.conlin.twig.tab")
}

/// 各标签在标签栏坐标系中的位置。只在拖放计算落点时读取，滚动和重排时更新不触发界面刷新。
@MainActor
final class TabFrames {
    var values: [UUID: CGRect] = [:]

    /// 落点对应的插入位置：中线在落点左侧的标签数量。换位后相邻标签会移到另一侧，指针不动时不会来回跳。
    func insertionIndex(at x: CGFloat, in tabs: [UUID]) -> Int {
        tabs.filter { id in values[id].map { $0.midX < x } ?? false }.count
    }
}

/// 拖动仓库标签：
/// - 在自己的标签栏里拖动，经过相邻标签的中线时实时换位；
/// - 拖到另一个窗口的标签栏 / 活动框上，仓库作为标签并入那个窗口，原窗口没有仓库后自动关闭；
/// - 拖到所有工作区窗口之外松开，仓库拆出为独立窗口。
/// 用 AppKit 拖动会话而不是 SwiftUI 的 onDrag，才能知道拖动在窗口外结束。
@MainActor
enum TabDrag {
    /// 正在拖动的仓库，以及拖动开始时的位置（按 Esc 取消时恢复）。
    private static var dragging: UUID?
    private static var origin: (workspace: WorkspaceModel, index: Int)?

    static func begin(_ repo: RepositoryModel) {
        guard dragging == nil, let event = NSApp.currentEvent, event.type == .leftMouseDragged,
              let view = event.window?.contentView else { return }
        start(repo.id)
        let item = NSPasteboardItem()
        item.setString(repo.id.uuidString, forType: NSPasteboard.PasteboardType(UTType.twigTab.identifier))
        let draggingItem = NSDraggingItem(pasteboardWriter: item)
        let image = preview(repo.info.tabTitle, scale: event.window?.backingScaleFactor ?? 2)
        let point = view.convert(event.locationInWindow, from: nil)
        draggingItem.setDraggingFrame(NSRect(x: point.x - image.size.width / 2, y: point.y - image.size.height / 2,
                                             width: image.size.width, height: image.size.height),
                                      contents: image)
        let session = view.beginDraggingSession(with: [draggingItem], event: event, source: TabDragSource.shared)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    static func start(_ id: UUID) {
        dragging = id
        origin = WorkspaceWindowController.all.lazy.map(\.workspace).compactMap { workspace in
            workspace.repositories.firstIndex { $0.id == id }.map { (workspace, $0) }
        }.first
    }

    /// cancelled 为按 Esc 取消：恢复原来的顺序，不拆窗。
    static func ended(at screenPoint: NSPoint, dropped: Bool, cancelled: Bool = false) {
        defer { dragging = nil; origin = nil }
        guard !dropped, let id = dragging else { return }
        if cancelled {
            if let origin, let current = origin.workspace.repositories.firstIndex(where: { $0.id == id }) {
                origin.workspace.moveRepository(id: id, to: current < origin.index ? origin.index + 1 : origin.index)
            }
            return
        }
        // 落在工作区窗口上（包括原窗口）但没有被接收时不拆出。设置面板、提示和弹出框不算。
        let windows = WorkspaceWindowController.all.compactMap(\.window)
        if windows.contains(where: { $0.isVisible && !$0.isMiniaturized && $0.frame.contains(screenPoint) }) { return }
        WorkspaceWindowController.tearOffRepository(id, at: screenPoint)
    }

    static func isLocal(to workspace: WorkspaceModel) -> Bool {
        workspace.repositories.contains { $0.id == dragging }
    }

    static func accepts(_ workspace: WorkspaceModel, reordering: Bool) -> Bool {
        dragging != nil && (reordering || !isLocal(to: workspace))
    }

    /// 在自己的标签栏里拖动时直接换位。
    static func reorder(in workspace: WorkspaceModel, to index: Int) {
        guard let dragging, isLocal(to: workspace) else { return }
        withAnimation(.easeInOut(duration: 0.12)) { workspace.moveRepository(id: dragging, to: index) }
    }

    static func drop(into workspace: WorkspaceModel, at index: Int?) -> Bool {
        guard let dragging else { return false }
        if isLocal(to: workspace) { return true }
        // 等拖动会话收尾后再移动：原窗口可能因此关闭。
        DispatchQueue.main.async { WorkspaceWindowController.moveRepository(dragging, to: workspace, at: index) }
        return true
    }

    /// 拖动时跟随鼠标的标签胶囊。
    private static func preview(_ title: String, scale: CGFloat) -> NSImage {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let renderer = ImageRenderer(content:
            Text(title)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 26)
                .frame(width: 220, height: TabBarView.tabHeight)
                .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(Capsule().stroke(Color.primary.opacity(0.25), lineWidth: 1))
                .environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = scale
        return renderer.nsImage ?? NSImage(size: NSSize(width: 220, height: TabBarView.tabHeight))
    }
}

@MainActor
private final class TabDragSource: NSObject, NSDraggingSource {
    static let shared = TabDragSource()

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        // 正常松手时左键已抬起；仍按着说明是按 Esc 取消的。
        TabDrag.ended(at: screenPoint, dropped: !operation.isEmpty, cancelled: NSEvent.pressedMouseButtons & 1 != 0)
    }
}

private struct TabDraggable: ViewModifier {
    let repo: RepositoryModel

    func body(content: Content) -> some View {
        content.gesture(DragGesture(minimumDistance: 5).onChanged { _ in TabDrag.begin(repo) })
    }
}

struct TabDropDelegate: DropDelegate {
    let workspace: WorkspaceModel
    /// 标签栏提供各标签的位置，可以换位和指定插入点；活动框和空窗口为 nil，只接收其他窗口的标签。
    let frames: TabFrames?
    @Binding var targeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.twigTab]) && MainActor.assumeIsolated { TabDrag.accepts(workspace, reordering: frames != nil) }
    }

    /// 自己的标签拖动时用实时换位反馈，不需要整条高亮。
    func dropEntered(info: DropInfo) {
        targeted = validateDrop(info: info) && MainActor.assumeIsolated { !TabDrag.isLocal(to: workspace) }
    }

    func dropExited(info: DropInfo) { targeted = false }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else { return DropProposal(operation: .forbidden) }
        MainActor.assumeIsolated {
            if let index = index(at: info.location) { TabDrag.reorder(in: workspace, to: index) }
        }
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        return MainActor.assumeIsolated { TabDrag.drop(into: workspace, at: index(at: info.location)) }
    }

    @MainActor private func index(at location: CGPoint) -> Int? {
        frames?.insertionIndex(at: location.x, in: workspace.repositories.map(\.id))
    }
}

private struct TabDropTarget<S: Shape>: ViewModifier {
    let workspace: WorkspaceModel
    let shape: S
    let frames: TabFrames?
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if targeted {
                    shape.fill(Color.accentColor.opacity(0.12))
                        .overlay(shape.stroke(Color.accentColor, lineWidth: 2))
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.twigTab], delegate: TabDropDelegate(workspace: workspace, frames: frames, targeted: $targeted))
    }
}

extension View {
    /// 让仓库标签（或活动框）可以拖到其他窗口，或拖出为独立窗口。
    func tabDraggable(_ repo: RepositoryModel) -> some View {
        modifier(TabDraggable(repo: repo))
    }

    /// 接受从其他窗口拖来的仓库标签，悬停时高亮；传入 frames 时还支持本窗口内换位和按落点插入。
    func tabDropTarget<S: Shape>(_ workspace: WorkspaceModel, shape: S, frames: TabFrames? = nil) -> some View {
        modifier(TabDropTarget(workspace: workspace, shape: shape, frames: frames))
    }
}
