import SwiftUI
import TwigCore

@MainActor
final class CheckoutBranchPanel: NSPanel, NSWindowDelegate {
    static let pickerSize = NSSize(width: 506, height: 341)
    private var outsideClick: Any?
    override var canBecomeKey: Bool { true }

    static func show(for repo: RepositoryModel, in owner: NSWindow) {
        if let existing = owner.childWindows?.first(where: { $0 is CheckoutBranchPanel }) {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let panel = CheckoutBranchPanel(contentRect: NSRect(origin: .zero, size: pickerSize),
                                       styleMask: .borderless, backing: .buffered, defer: false)
        panel.title = "Checkout Branch"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.setAccessibilitySubrole(.dialog)
        panel.contentView = NSHostingView(rootView: CheckoutBranchPicker(repo: repo) { [weak panel] in
            let parent = panel?.parent
            panel?.close()
            parent?.makeKey()
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary)))
        let content = owner.convertToScreen(owner.contentLayoutRect)
        var frame = NSRect(x: content.midX - pickerSize.width / 2, y: content.maxY - pickerSize.height - 4,
                           width: pickerSize.width, height: pickerSize.height)
        if let screen = owner.screen { frame = panel.constrainFrameRect(frame, to: screen) }
        panel.setFrame(frame, display: false)
        owner.addChildWindow(panel, ordered: .above)
        panel.delegate = panel
        panel.makeKeyAndOrderFront(nil)
        panel.outsideClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak panel] event in
            if let panel, let window = event.window, window !== panel { panel.close() }
            return event
        }
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    override func close() {
        delegate = nil
        if let outsideClick { NSEvent.removeMonitor(outsideClick); self.outsideClick = nil }
        parent?.removeChildWindow(self)
        super.close()
    }
}

struct CheckoutBranchPicker: View {
    @ObservedObject var repo: RepositoryModel
    let dismiss: () -> Void
    @State private var query = ""
    @State private var selection: BranchRef.ID?
    @FocusState private var searching: Bool

    private var matches: [BranchRef] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let branches = repo.localBranches + repo.branches.filter(\.isRemote)
        return term.isEmpty ? branches : branches.filter { $0.name.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        let results = matches
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text("Checkout Branch")
                    .padding(.horizontal, 5)
                    .background(RoundedRectangle(cornerRadius: 4).fill(.quaternary))
                TextField("branch to checkout", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onKeyPress(.downArrow) { move(1, in: results); return .handled }
                    .onKeyPress(.upArrow) { move(-1, in: results); return .handled }
                    .onKeyPress(keys: [.return], phases: .down) { press in
                        guard press.modifiers.contains(.command) else { return .ignored }
                        checkoutSelected(in: results, inCurrentTab: true)
                        return .handled
                    }
                    .onSubmit { checkoutSelected(in: results) }
            }
            .font(.system(size: 15))
            .padding(.horizontal, 12)
            .frame(height: 43)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Text("Branches")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .frame(height: 23)
                        ForEach(results) { ref in
                            Button { checkout(ref) } label: {
                                HStack(spacing: 7) {
                                    BranchGlyph(size: 13).frame(width: 17)
                                    Text(ref.name).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                }
                                .font(.system(size: 13))
                                .padding(.horizontal, 8)
                                .frame(height: 27)
                                .foregroundStyle(ref.id == selection ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                                .background(RoundedRectangle(cornerRadius: 4).fill(ref.id == selection ? Color.accentColor : .clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(ref.id == selection ? .isSelected : [])
                            .id(ref.id)
                        }
                        if results.isEmpty {
                            Text("No matching branches").foregroundStyle(.secondary).padding(8)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .onChange(of: selection) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            Button("⌘ - open in current tab") { checkoutSelected(in: results, inCurrentTab: true) }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(results.isEmpty)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .frame(height: 15)
        }
        .frame(width: CheckoutBranchPanel.pickerSize.width, height: CheckoutBranchPanel.pickerSize.height)
        .onChange(of: query) { _, _ in selection = results.first?.id }
        .onChange(of: results.map(\.id), initial: true) { _, ids in
            if selection.map(ids.contains) != true { selection = ids.first }
        }
        .onAppear { searching = true }
        .onExitCommand(perform: dismiss)
    }

    private func move(_ offset: Int, in results: [BranchRef]) {
        guard !results.isEmpty else { return }
        let current = results.firstIndex { $0.id == selection } ?? 0
        selection = results[min(max(current + offset, 0), results.count - 1)].id
    }

    private func checkoutSelected(in results: [BranchRef], inCurrentTab: Bool = false) {
        if let ref = results.first(where: { $0.id == selection }) { checkout(ref, inCurrentTab: inCurrentTab) }
    }

    /// 分支已在别的工作树检出时，回车和单击打开那个工作树；按住 ⌘ 则坚持在当前标签检出，由 Git 判断是否允许。
    private func checkout(_ ref: BranchRef, inCurrentTab: Bool = false) {
        dismiss()
        guard !repo.isBusy, !ref.isHead else { return }
        Task { await repo.checkout(ref, openExistingWorktree: !inCurrentTab) }
    }
}
