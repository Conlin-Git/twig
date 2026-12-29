import AppKit
import SwiftUI
import TwigCore

/// 上一处 / 下一处改动按钮的状态。只在跨过 hunk 时发布，滚动过程中不刷新 SwiftUI。
@MainActor
final class DiffNavigator: ObservableObject {
    struct Targets: Equatable {
        var previous: Int?
        var next: Int?
    }
    @Published private(set) var targets = Targets()
    fileprivate var jump: ((Int) -> Void)?

    func go(to row: Int?) { if let row { jump?(row) } }

    fileprivate func update(_ new: Targets) { if targets != new { targets = new } }
}

struct DiffHunkButtons: View {
    @ObservedObject var navigator: DiffNavigator

    var body: some View {
        HStack(spacing: 0) {
            button("Go to previous change", "chevron.up", navigator.targets.previous)
            button("Go to next change", "chevron.down", navigator.targets.next)
        }
    }

    private func button(_ title: String, _ icon: String, _ row: Int?) -> some View {
        Button { navigator.go(to: row) } label: { Image(systemName: icon).font(.system(size: 10)).frame(width: 18, height: 19) }
            .buttonStyle(.plain).disabled(row == nil).accessibilityLabel(title).help(title)
    }
}

/// 逐行 / 整块暂存的开关与回调。
struct DiffStaging {
    /// Stage Hunk / Unstage Hunk；只读 diff（如提交详情）为 nil，仍可选行复制补丁。
    let title: String?
    /// 仓库正忙时按钮置灰。
    let busy: Bool
    let selection: Set<Int>
    let select: (Set<Int>) -> Void
    /// 参数为 hunk 标题行的 id。
    let perform: (Int) -> Void
}

struct DiffTextArea: NSViewRepresentable {
    let lines: [DiffLine]
    let split: Bool
    let wrap: Bool
    let invisibles: Bool
    let navigator: DiffNavigator
    let staging: DiffStaging?
    /// 不能按块或按行操作的原因，悬停在 hunk 标题上时显示。
    let limitation: String?
    let actions: DiffSelectionActions?
    /// 快速查看弹窗里在代码区按空格关闭弹窗（代码区获得焦点后空格不再冒泡给 SwiftUI）。
    let onSpace: (() -> Void)?
    var syntax: DiffSyntax.Language? = nil

    func makeNSView(context: Context) -> DiffAreaView { DiffAreaView() }
    func updateNSView(_ view: DiffAreaView, context: Context) { view.update(self) }
}

/// Unified 为一栏，Side by side 为纵向同步、横向各自滚动的两栏。
final class DiffAreaView: NSView {
    private struct Content: Equatable {
        let lines: [DiffLine]
        let split, wrap, selectable: Bool
        let noteIndent: CGFloat
        let limitation: String?
        let syntax: DiffSyntax.Language?
    }

    private(set) var panes: [CodePane] = []
    private var content: Content?
    private var config: DiffTextArea?
    private let overlay = HunkOverlay()
    private let overview = DiffOverview()
    private var hunks: [Int] = []
    /// 每行对应的 diff 行；并排视图左右各一份，nil 为占位行。
    private var sources: [[DiffLine?]] = []
    private var headings: [DiffLine?] = []
    private var widths: [[CGFloat]] = []
    private var alignedWidth: CGFloat?
    private var synchronizing = false
    /// 跳到的 hunk 贴不到顶部时（已到末尾），仍以它为当前位置，直到用户自己滚动。
    private var jumped: (row: Int, y: CGFloat)?
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        overlay.owner = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - 更新

    func update(_ config: DiffTextArea) {
        self.config = config
        config.navigator.jump = { [weak self] in self?.jump(to: $0) }
        let title = config.staging?.title
        let indent = title.map { HunkOverlay.buttonWidth($0) + 8 } ?? 0
        let next = Content(lines: config.lines, split: config.split, wrap: config.wrap, selectable: config.staging != nil,
                           noteIndent: config.split ? 0 : indent, limitation: config.limitation, syntax: config.syntax)
        if content != next { rebuild(next) }
        for pane in panes {
            pane.text.showsInvisibles = config.invisibles
            pane.text.onSpace = config.onSpace
            (pane.gutter as? DiffGutter)?.selection = config.staging?.selection ?? []
        }
        overlay.title = title
        overlay.busy = config.staging?.busy ?? false
        overlay.refresh()
        // 正处于 SwiftUI 更新中，按钮状态留到下一轮发布。
        DispatchQueue.main.async { [weak self] in self?.updateNavigator() }
    }

    private func rebuild(_ next: Content) {
        let previous = content
        content = next
        alignedWidth = nil
        jumped = nil
        if previous?.split != next.split || panes.isEmpty { makePanes(split: next.split) }
        var number = 0
        for line in next.lines { number = max(number, line.oldNumber ?? 0, line.newNumber ?? 0) }
        let column = CGFloat(max(2, String(number).count)) * 6.5 + 7.5
        if next.split { fillSplit(next, column: column) } else { fillUnified(next, column: column) }
        hunks = headings.indices.filter { headings[$0]?.kind == .hunk }
        overview.update(sources)
        needsLayout = true
    }

    private func makePanes(split: Bool) {
        for pane in panes { pane.removeFromSuperview() }
        overlay.removeFromSuperview()
        panes = (0..<(split ? 2 : 1)).map { _ in CodePane(gutter: DiffGutter()) }
        for (index, pane) in panes.enumerated() {
            addSubview(pane)
            pane.onScroll = { [weak self, weak pane] in if let pane { self?.didScroll(pane) } }
            pane.onTile = { [weak self, weak pane] in if let pane { self?.alignFindBars(from: pane) } }
            // 并排视图只在右侧显示纵向滚动条，与原来的单一滚动区域一致。
            pane.scroll.hasVerticalScroller = !split || index == 1
            pane.text.setAccessibilityLabel(!split ? "Diff" : index == 0 ? "Before" : "After")
        }
        addSubview(overlay)
        addSubview(overview)
    }

    private static func row(_ line: DiffLine, limitation: String? = nil) -> CodeRow {
        CodeRow(text: line.sourceText, style: line.kind == .hunk || line.kind == .meta ? .note : .code,
                carriageReturn: line.hasCarriageReturn, indented: line.kind == .hunk,
                toolTip: line.kind == .hunk ? limitation : nil)
    }

    /// 显示空白标记时行尾可能多一个 ␍，统一把它算进宽度，切换显示时不必重新排版。
    private static func width(_ line: DiffLine) -> CGFloat {
        line.text.codeWidth() + (line.hasCarriageReturn ? "0".codeWidth() : 0)
    }

    private func fillUnified(_ next: Content, column: CGFloat) {
        let lines = next.lines
        sources = [lines]
        headings = lines.map { $0.kind == .hunk ? $0 : nil }
        widths = [next.wrap ? [] : lines.map(Self.width)]
        let gutter = panes[0].gutter as! DiffGutter
        gutter.configure(rows: lines, numbers: { [$0.oldNumber, $0.newNumber] }, column: column, selectable: next.selectable, split: false)
        configure(panes[0], lines: lines)
        panes[0].setRows(lines.map { Self.row($0, limitation: next.limitation) }, textWidth: ceil(widths[0].max() ?? 0) + 2, wraps: next.wrap,
                         noteIndent: next.noteIndent)
    }

    private func fillSplit(_ next: Content, column: CGFloat) {
        var before: [DiffLine?] = [], after: [DiffLine?] = [], rows: [[CodeRow]] = [[], []]
        headings = []
        func append(_ old: DiffLine?, _ new: DiffLine?, _ heading: DiffLine?, _ oldRow: CodeRow, _ newRow: CodeRow) {
            before.append(old); after.append(new); headings.append(heading)
            rows[0].append(oldRow); rows[1].append(newRow)
        }
        let filler = CodeRow(style: .filler)
        for pair in SplitDiffRow.rows(next.lines) {
            if let heading = pair.heading { append(nil, nil, heading, filler, filler); continue }
            append(pair.before?.line, pair.after?.line, nil, pair.before.map { Self.row($0.line) } ?? filler, pair.after.map { Self.row($0.line) } ?? filler)
            // 行末没有换行的提示单独占一行，两侧保持对齐。
            if pair.before?.note != nil || pair.after?.note != nil {
                append(nil, nil, nil, pair.before?.note.map { CodeRow(text: $0, style: .note) } ?? filler,
                       pair.after?.note.map { CodeRow(text: $0, style: .note) } ?? filler)
            }
        }
        sources = [before, after]
        widths = sources.map { $0.map { $0.map(Self.width) ?? 0 } }
        for (index, pane) in panes.enumerated() {
            let gutter = pane.gutter as! DiffGutter
            gutter.configure(rows: sources[index], numbers: { index == 0 ? [$0.oldNumber] : [$0.newNumber] }, column: column,
                             selectable: next.selectable, split: true)
            configure(pane, lines: sources[index])
            pane.setRows(rows[index], textWidth: ceil(widths[index].max() ?? 0) + 2, wraps: next.wrap, leading: 0, trailing: next.wrap ? 0 : 8, lineInset: 0)
        }
    }

    private func configure(_ pane: CodePane, lines: [DiffLine?]) {
        pane.text.syntax = content?.syntax
        pane.text.tint = { DiffGutter.tint(lines[$0]) }
        pane.text.emphasis = { row in
            guard let line = lines[row], let range = line.sourceHighlight else { return nil }
            return (range, NSColor(line.kind == .added ? Palette.added : Palette.removed).withAlphaComponent(0.55))
        }
        pane.text.fallbackCopy = { [weak self] in self?.checkedSource }
        pane.text.contextMenu = { [weak self, weak pane] row in pane.flatMap { self?.menu(for: $0, row: row) } }
        (pane.gutter as? DiffGutter)?.select = { [weak self] in self?.config?.staging?.select($0) }
    }

    // MARK: - 复制与右键菜单

    private var checkedSource: String? {
        guard let config, let checked = config.staging?.selection, !checked.isEmpty else { return nil }
        return config.lines.filter { checked.contains($0.id) }.map(\.sourceText).joined(separator: "\n")
    }

    func menu(for pane: CodePane, row: Int) -> NSMenu? {
        guard let side = panes.firstIndex(where: { $0 === pane }), headings.indices.contains(row) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let line = headings[row] ?? sources[side][row]
        if let heading = headings[row], pane.text.selectedSource == nil, checkedSource == nil {
            menu.addItem(MenuAction("Copy") { Clipboard.copy(heading.text) })
        } else {
            menu.addItem(pane.text.copyItem(forRow: row))
        }
        guard let actions = config?.actions, let line, line.kind != .meta else { return menu }
        // 指针落在选中的文字里时，对这些行操作；否则是勾选的行或当前行。
        let selected = pane.text.selectedRows
        let scope = selected.contains(row) ? selected.compactMap { sources[side][$0] } : []
        let editable = actions.canPatch && (line.kind != .context || scope.contains { $0.kind == .added || $0.kind == .removed })
        menu.addItem(.separator())
        menu.addItem(MenuAction("History for Selected Lines…") { actions.run(.history, line, scope) })
        if editable {
            menu.addItem(MenuAction("Copy as Patch") { actions.run(.copy, line, scope) })
            if actions.canDiscard {
                menu.addItem(.separator())
                menu.addItem(MenuAction("Discard Changes…") { actions.run(.discard, line, scope) })
            }
        }
        return menu
    }

    // MARK: - 布局

    override func layout() {
        super.layout()
        if panes.count == 2 {
            let half = max(0, (bounds.width - 1) / 2)
            panes[0].frame = NSRect(x: 0, y: 0, width: half, height: bounds.height)
            panes[1].frame = NSRect(x: half + 1, y: 0, width: half, height: bounds.height)
        } else {
            panes.first?.frame = bounds
        }
        for pane in panes { pane.layoutSubtreeIfNeeded() }
        alignWrappedRows()
        layoutOverlay()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard panes.count == 2 else { return }
        NSColor.separatorColor.setFill()
        NSRect(x: panes[0].frame.maxX, y: 0, width: 1, height: bounds.height).fill()
    }

    private func layoutOverlay() {
        let top = panes.map { convert($0.visibleFrame, from: $0).minY }.max() ?? 0
        overlay.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        overview.frame = NSRect(x: max(0, bounds.width - 9), y: top, width: 6, height: max(0, bounds.height - top - 10))
        if let pane = panes.last {
            overview.isHidden = pane.text.bounds.height <= pane.scroll.contentView.bounds.height + 1
        }
        overlay.refresh()
    }

    /// 一侧打开查找栏时，另一侧让出同样的高度。
    private func alignFindBars(from pane: CodePane) {
        if panes.count == 2, !synchronizing {
            synchronizing = true
            panes[0].match(panes[1])
            panes[1].match(panes[0])
            synchronizing = false
            mirror(pane)
        }
        layoutOverlay()
    }

    /// 折行的并排视图：较矮的一侧补齐高度，左右逐行对齐。
    private func alignWrappedRows() {
        guard panes.count == 2, content?.wrap == true, let width = panes[0].text.textContainer?.size.width, alignedWidth != width else { return }
        alignedWidth = width
        let texts = panes.map(\.text)
        for text in texts where !text.rowPadding.isEmpty {
            text.rowPadding = [:]
            text.layoutManager?.invalidateLayout(forCharacterRange: NSRange(location: 0, length: text.textStorage?.length ?? 0), actualCharacterRange: nil)
        }
        for row in headings.indices where widths.contains(where: { $0[row] > width - 1 }) {
            let heights = texts.map { $0.rect(ofRow: row).height }
            if heights[0] < heights[1] { texts[0].rowPadding[row] = heights[1] - heights[0] }
            if heights[1] < heights[0] { texts[1].rowPadding[row] = heights[0] - heights[1] }
        }
        for text in texts where !text.rowPadding.isEmpty {
            text.layoutManager?.invalidateLayout(forCharacterRange: NSRange(location: 0, length: text.textStorage?.length ?? 0), actualCharacterRange: nil)
            text.needsDisplay = true
        }
    }

    // MARK: - 滚动

    /// 让另一侧滚动到逐行对齐的位置。查找栏悬浮时两侧内容区的起点不同，按起点差换算。
    private func mirror(_ pane: CodePane) {
        guard panes.count == 2, !synchronizing else { return }
        synchronizing = true
        func top(_ pane: CodePane) -> CGFloat { convert(pane.scroll.contentView.frame, from: pane.scroll).minY }
        let start = pane.scroll.contentView.bounds.minY - top(pane)
        for other in panes where other !== pane {
            let clip = other.scroll.contentView, y = start + top(other)
            guard clip.bounds.minY != y else { continue }
            clip.setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y))
            other.scroll.reflectScrolledClipView(clip)
        }
        synchronizing = false
    }

    private func didScroll(_ pane: CodePane) {
        mirror(pane)
        overlay.refresh()
        updateNavigator()
    }

    private func jump(to row: Int) {
        guard let pane = panes.first else { return }
        pane.scrollToRow(row)
        jumped = (row, pane.scroll.contentView.bounds.minY)
        updateNavigator()
    }

    private func updateNavigator() {
        guard let pane = panes.first, let navigator = config?.navigator else { return }
        if let jumped, abs(pane.scroll.contentView.bounds.minY - jumped.y) > 0.5 { self.jumped = nil }
        let current = jumped?.row ?? pane.topRow
        var low = 0, high = hunks.count
        while low < high {
            let mid = (low + high) / 2
            if hunks[mid] <= current { low = mid + 1 } else { high = mid }
        }
        let previous = low - (low > 0 && hunks[low - 1] == current ? 2 : 1)
        navigator.update(.init(previous: previous >= 0 ? hunks[previous] : nil, next: low < hunks.count ? hunks[low] : nil))
    }

    // MARK: - Hunk 标题

    /// 悬浮层需要显示的标题：并排视图连文字一起画（横跨两栏），单栏的文字在正文里，这里只有按钮。
    fileprivate func visibleHeadings(in overlay: NSView) -> [(row: Int, line: DiffLine, frame: NSRect, text: Bool)] {
        guard let pane = panes.first, let content else { return [] }
        let text = pane.text
        return text.rows(in: pane.scroll.contentView.bounds).compactMap { row in
            guard let line = headings.indices.contains(row) ? headings[row] : nil else { return nil }
            let y = overlay.convert(NSPoint(x: 0, y: text.rect(ofRow: row).minY), from: text).y
            let x = content.split ? 6 : pane.gutter.width + text.leading
            return (row, line, NSRect(x: x, y: y, width: max(0, bounds.width - x), height: CodeTextView.rowHeight), content.split)
        }
    }

    fileprivate func perform(_ line: DiffLine) { config?.staging?.perform(line.id) }
    fileprivate var limitation: String? { content?.limitation }
    fileprivate var isScrolledHorizontally: Bool { panes.contains { $0.scroll.contentView.bounds.minX > 0 } }
}

/// 悬浮在代码上方的 Stage Hunk 按钮（并排视图还有标题文字）：随行纵向移动，横向滚动时留在原位。
private final class HunkOverlay: NSView {
    weak var owner: DiffAreaView?
    var title: String?
    var busy = false
    private var items: [Int: Item] = [:]
    override var isFlipped: Bool { true }

    private final class Item: NSView {
        var text = "" { didSet { if oldValue != text { needsDisplay = true } } }
        var textX: CGFloat = 0
        /// 盖住从下面滚过的文字。没有横向滚动时不画，免得在选中的底色上留下缺口。
        var backed = false { didSet { if oldValue != backed { needsDisplay = true } } }
        var button: NSHostingView<HunkButton>?
        override var isFlipped: Bool { true }
        /// 只有按钮接收点击，其余位置交给下面的代码视图（选取、右键菜单）。
        override func hitTest(_ point: NSPoint) -> NSView? { button.flatMap { $0.hitTest(convert(point, from: superview)) } }
        override func draw(_ dirtyRect: NSRect) {
            if backed {
                Palette.canvasColor.setFill()
                bounds.fill()
            }
            (text as NSString).draw(at: NSPoint(x: textX, y: 1), withAttributes: [.font: CodeTextView.font, .foregroundColor: NSColor.secondaryLabelColor])
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    private static var widths: [String: CGFloat] = [:]
    static func buttonWidth(_ title: String) -> CGFloat {
        if let width = widths[title] { return width }
        let width = NSHostingView(rootView: HunkButton(title: title, heading: "", busy: false) {}).fittingSize.width
        widths[title] = width
        return width
    }

    func refresh() {
        guard let owner else { return }
        let headings = owner.visibleHeadings(in: self).filter { $0.text || title != nil }
        let visible = Set(headings.map(\.row))
        for (row, item) in items where !visible.contains(row) {
            item.removeFromSuperview()
            items[row] = nil
        }
        for heading in headings {
            let item = items[heading.row] ?? Item()
            if items[heading.row] == nil {
                items[heading.row] = item
                addSubview(item)
            }
            var x: CGFloat = 0
            if let title {
                let root = HunkButton(title: title, heading: heading.line.text, busy: busy) { [weak owner] in owner?.perform(heading.line) }
                if let button = item.button { button.rootView = root } else {
                    let button = NSHostingView(rootView: root)
                    item.button = button
                    item.addSubview(button)
                }
                let size = NSSize(width: Self.buttonWidth(title), height: 13)
                item.button?.frame = NSRect(x: 0, y: 2, width: size.width, height: size.height)
                x = size.width + 8
            } else {
                item.button?.removeFromSuperview()
                item.button = nil
            }
            var frame = heading.frame
            item.backed = heading.text || owner.isScrolledHorizontally
            if heading.text {
                item.textX = x
                item.text = heading.line.text
            } else {
                frame.size.width = x
            }
            item.toolTip = title == nil ? owner.limitation : nil
            if item.frame != frame { item.frame = frame }
        }
    }
}

private struct HunkButton: View {
    let title: String
    let heading: String
    let busy: Bool
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .font(.system(size: 11, weight: .medium))
            .disabled(busy)
            .fixedSize()
            .accessibilityLabel(title + " " + heading)
    }
}

/// 右侧滚动条上的增删标记。只在换内容时聚合相邻行，不参与滚轮与拖动命中。
private final class DiffOverview: NSView {
    private var spans: [(start: CGFloat, end: CGFloat, added: Bool)] = []
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(_ sources: [[DiffLine?]]) {
        spans.removeAll(keepingCapacity: true)
        for lines in sources where !lines.isEmpty {
            var index = 0
            while index < lines.count {
                let start = index, kind = lines[index]?.kind
                index += 1
                guard kind == .added || kind == .removed else { continue }
                while index < lines.count, lines[index]?.kind == kind { index += 1 }
                let count = CGFloat(lines.count)
                spans.append((CGFloat(start) / count, CGFloat(index) / count, kind == .added))
            }
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        for span in spans {
            (span.added ? NSColor.systemGreen : NSColor.systemRed).withAlphaComponent(0.6).setFill()
            NSRect(x: 0, y: span.start * bounds.height, width: bounds.width, height: max(2, (span.end - span.start) * bounds.height)).fill()
        }
    }
}

/// 行号栏：勾选圆圈、旧 / 新行号和分隔线。整栏都能点选，按住左键上下拖动连续勾选，Shift+单击勾选一段。
final class DiffGutter: CodeGutter, NSViewToolTipOwner {
    private var rows: [DiffLine?] = []
    private var numbers: (DiffLine) -> [Int?] = { _ in [] }
    private var column: CGFloat = 0
    private var selectable = false
    private var split = false
    var selection: Set<Int> = [] { didSet { if oldValue != selection { needsDisplay = true } } }
    var select: ((Set<Int>) -> Void)?

    private var anchor: Int?
    private var drag: (start: Int, adding: Bool, base: Set<Int>)?
    private var autoscroll: Timer?

    private static let unifiedFont = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)

    static func tint(_ line: DiffLine?) -> NSColor? {
        switch line?.kind {
        case .added: Palette.diffAddition
        case .removed: Palette.diffRemoval
        default: nil
        }
    }

    func configure(rows: [DiffLine?], numbers: @escaping (DiffLine) -> [Int?], column: CGFloat, selectable: Bool, split: Bool) {
        self.rows = rows
        self.numbers = numbers
        self.column = column
        self.selectable = selectable
        self.split = split
        anchor = nil
        endDrag()
        needsDisplay = true
    }

    override var width: CGFloat {
        split ? (selectable ? 24 : 0) + column + 4 : (selectable ? 20 : 0) + column * 2 + 7
    }

    private static let symbols = [false: "circle", true: "checkmark.circle.fill"].mapValues {
        NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
    }

    private static func drawCircle(selected: Bool, y: CGFloat) {
        guard let image = symbols[selected] ?? nil, let context = NSGraphicsContext.current?.cgContext else { return }
        let size = image.size
        let rect = NSRect(x: (20 - size.width) / 2, y: y + (17 - size.height) / 2, width: size.width, height: size.height)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        (selected ? NSColor.controlAccentColor : .secondaryLabelColor.withAlphaComponent(0.7 * NSColor.secondaryLabelColor.alphaComponent)).set()
        rect.insetBy(dx: -1, dy: -1).fill(using: .sourceIn)
        context.endTransparencyLayer()
    }

    override func draw(row: Int, in rect: NSRect) {
        guard rows.indices.contains(row) else { return }
        let line = rows[row]
        if split, let color = Self.tint(line) {
            color.setFill()
            let padding = pane?.text.rowPadding[row] ?? 0
            NSRect(x: 0, y: rect.minY, width: rect.width, height: rect.height - padding).fill()
        }
        if let line {
            if isSelectable(row) { Self.drawCircle(selected: selection.contains(line.id), y: rect.minY) }
            var right: CGFloat = selectable ? (split ? 24 : 20) : 0
            for number in numbers(line) {
                right += column
                if let number { Self.number(number, font: split ? CodeTextView.font : Self.unifiedFont, right: right, y: rect.minY) }
            }
        }
        if !split {
            NSColor.separatorColor.setFill()
            NSRect(x: rect.width - 1, y: rect.minY, width: 1, height: rect.height).fill()
        }
    }

    private func isSelectable(_ row: Int) -> Bool {
        guard selectable, rows.indices.contains(row), let kind = rows[row]?.kind else { return false }
        return kind == .added || kind == .removed
    }

    // MARK: - 勾选

    private func ids(_ range: ClosedRange<Int>) -> Set<Int> {
        Set(range.filter(isSelectable).compactMap { rows[$0]?.id })
    }

    override func mouseDown(with event: NSEvent) {
        guard selectable, let row = row(at: event) else { return }
        // 让代码区获得焦点，勾选后可以直接按 ⌘C。
        if let text = pane?.text { window?.makeFirstResponder(text) }
        if event.modifierFlags.contains(.shift), let anchor {
            select?(selection.union(ids(min(anchor, row)...max(anchor, row))))
            return
        }
        let id = isSelectable(row) ? rows[row]?.id : nil
        drag = (row, id.map { !selection.contains($0) } ?? true, selection)
        if id != nil { anchor = row }
        extendSelection(to: row)
    }

    private func extendSelection(to row: Int) {
        guard let drag else { return }
        let changed = ids(min(drag.start, row)...max(drag.start, row))
        let next = drag.adding ? drag.base.union(changed) : drag.base.subtracting(changed)
        if next != selection { select?(next) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard drag != nil else { return }
        let y = convert(event.locationInWindow, from: nil).y
        extendSelection(atY: y)
        let overflow = y < 0 ? y : max(0, y - bounds.height)
        autoscroll?.invalidate()
        autoscroll = nil
        guard overflow != 0 else { return }
        // 指针停在视口外时持续滚动并扩展选择。
        autoscroll = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, let pane = self.pane else { timer.invalidate(); return }
                pane.scroll(toY: pane.scroll.contentView.bounds.minY + min(max(overflow, -60), 60) / 2)
                self.extendSelection(atY: y)
            }
        }
    }

    private func extendSelection(atY y: CGFloat) {
        guard let text = pane?.text, !rows.isEmpty else { return }
        let point = text.convert(NSPoint(x: 0, y: min(max(0, y), bounds.height - 1)), from: self)
        extendSelection(to: text.row(atY: point.y) ?? rows.count - 1)
    }

    override func mouseUp(with event: NSEvent) { endDrag() }

    /// 拖动途中 diff 被换掉时收不到 mouseUp。
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { endDrag() }
    }

    private func endDrag() {
        drag = nil
        autoscroll?.invalidate()
        autoscroll = nil
    }

    // MARK: - 提示与辅助功能

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        removeAllToolTips()
        if selectable { addToolTip(NSRect(x: 0, y: 0, width: 20, height: size.height), owner: self, userData: nil) }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData: UnsafeMutableRawPointer?) -> String {
        guard let text = pane?.text, let row = text.row(atY: text.convert(point, from: self).y), isSelectable(row) else { return "" }
        return "Select this line for staging or unstaging. Drag or Shift-click to select several lines."
    }

    override func accessibilityChildren() -> [Any]? {
        guard selectable else { return nil }
        return visibleRows().filter { isSelectable($0.row) }.compactMap { row, rect in
            guard let line = rows[row] else { return nil }
            let element = LineCheckbox()
            element.setAccessibilityParent(self)
            element.setAccessibilityRole(.checkBox)
            element.setAccessibilityLabel("Select " + (line.kind == .added ? "added" : "removed") + " line " + String(line.newNumber ?? line.oldNumber ?? 0))
            element.setAccessibilityValue(selection.contains(line.id) ? 1 : 0)
            element.setAccessibilityFrameInParentSpace(NSRect(x: 0, y: rect.minY, width: 20, height: rect.height))
            element.press = { [weak self] in
                guard let self else { return }
                self.select?(self.selection.symmetricDifference([line.id]))
            }
            return element
        }
    }

    private final class LineCheckbox: NSAccessibilityElement {
        var press: (() -> Void)?
        override func accessibilityPerformPress() -> Bool { press?(); return press != nil }
    }
}
