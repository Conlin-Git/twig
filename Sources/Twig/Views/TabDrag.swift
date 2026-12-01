import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// 拖动中的仓库标签（只在 Twig 进程内可见）。
    static let twigTab = UTType(exportedAs: "com.conlin.twig.tab")
}

/// 在窗口之间拖动仓库标签：
/// - 拖到另一个窗口的标签栏 / 活动框上，仓库作为标签并入那个窗口，原窗口没有仓库后自动关闭；
/// - 拖到所有 Twig 窗口之外松开，仓库拆出为独立窗口。
/// 用 AppKit 拖动会话而不是 SwiftUI 的 onDrag，才能知道拖动在窗口外结束。
@MainActor
enum TabDrag {
    /// 正在拖动的仓库，用来在放下前判断目标窗口是否接受（不接受拖回自己所在的窗口）。
    private static var dragging: UUID?

    static func begin(_ repo: RepositoryModel) {
        guard dragging == nil, let event = NSApp.currentEvent, event.type == .leftMouseDragged,
              let view = event.window?.contentView else { return }
        dragging = repo.id
        let item = NSPasteboardItem()
        item.setString(repo.id.uuidString, forType: NSPasteboard.PasteboardType(UTType.twigTab.identifier))
        let draggingItem = NSDraggingItem(pasteboardWriter: item)
        let image = preview(repo.info.title)
        let point = view.convert(event.locationInWindow, from: nil)
        draggingItem.setDraggingFrame(NSRect(x: point.x - image.size.width / 2, y: point.y - image.size.height / 2,
                                             width: image.size.width, height: image.size.height),
                                      contents: image)
        let session = view.beginDraggingSession(with: [draggingItem], event: event, source: TabDragSource.shared)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    static func ended(at screenPoint: NSPoint, dropped: Bool) {
        defer { dragging = nil }
        guard !dropped, let id = dragging else { return }
        // 落在 Twig 窗口上（包括原窗口）但没有被接收时不拆出，只有拖到窗口外才新开窗口。
        if NSApp.windows.contains(where: { $0.isVisible && $0.frame.contains(screenPoint) }) { return }
        WorkspaceWindowController.tearOffRepository(id, at: screenPoint)
    }

    static func accepts(_ workspace: WorkspaceModel) -> Bool {
        guard let dragging else { return false }
        return !workspace.repositories.contains { $0.id == dragging }
    }

    static func drop(_ providers: [NSItemProvider], into workspace: WorkspaceModel) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.twigTab.identifier) }) else {
            return false
        }
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.twigTab.identifier) { data, _ in
            guard let data, let id = UUID(uuidString: String(decoding: data, as: UTF8.self)) else { return }
            Task { @MainActor in WorkspaceWindowController.moveRepository(id, to: workspace) }
        }
        return true
    }

    /// 拖动时跟随鼠标的标签胶囊。
    private static func preview(_ title: String) -> NSImage {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let renderer = ImageRenderer(content:
            Text(title)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 26)
                .frame(width: 220, height: 26)
                .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(Capsule().stroke(Color.primary.opacity(0.25), lineWidth: 1))
                .environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        return renderer.nsImage ?? NSImage(size: NSSize(width: 220, height: 26))
    }
}

@MainActor
private final class TabDragSource: NSObject, NSDraggingSource {
    static let shared = TabDragSource()

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        TabDrag.ended(at: screenPoint, dropped: !operation.isEmpty)
    }
}

private struct TabDraggable: ViewModifier {
    let repo: RepositoryModel

    func body(content: Content) -> some View {
        content.gesture(DragGesture(minimumDistance: 5).onChanged { _ in TabDrag.begin(repo) })
    }
}

private struct TabDropDelegate: DropDelegate {
    let workspace: WorkspaceModel
    @Binding var targeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.twigTab]) && MainActor.assumeIsolated { TabDrag.accepts(workspace) }
    }

    func dropEntered(info: DropInfo) { targeted = validateDrop(info: info) }
    func dropExited(info: DropInfo) { targeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        return MainActor.assumeIsolated { TabDrag.drop(info.itemProviders(for: [.twigTab]), into: workspace) }
    }
}

private struct TabDropTarget<S: Shape>: ViewModifier {
    let workspace: WorkspaceModel
    let shape: S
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
            .onDrop(of: [.twigTab], delegate: TabDropDelegate(workspace: workspace, targeted: $targeted))
    }
}

extension View {
    /// 让仓库标签（或活动框）可以拖到其他窗口，或拖出为独立窗口。
    func tabDraggable(_ repo: RepositoryModel) -> some View {
        modifier(TabDraggable(repo: repo))
    }

    /// 接受从其他窗口拖来的仓库标签，悬停时高亮。
    func tabDropTarget<S: Shape>(_ workspace: WorkspaceModel, shape: S) -> some View {
        modifier(TabDropTarget(workspace: workspace, shape: shape))
    }
}
