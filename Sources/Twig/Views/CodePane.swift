import AppKit
import TwigCore

/// 只读代码视图的一行。text 是原始内容（保留制表符）；行号、空白标记等只负责显示，不进入文本，选中复制得到的就是源码。
struct CodeRow {
    enum Style {
        case code
        /// Hunk 标题、截断提示等说明文字：灰色，和代码一起选中时不复制。
        case note
        /// 合并结果里尚未处理的冲突占位，不复制。
        case marker
        /// 并排视图中对侧没有内容的占位行，不复制。
        case filler
    }
    var text = ""
    var style = Style.code
    var carriageReturn = false
    /// 文字前面留出 noteIndent 的宽度（放 Stage Hunk 按钮）。
    var indented = false
    var toolTip: String?
}

/// 固定行高、按行着色的只读文本视图。跨行选取、⌘C、⌘F 都由 NSTextView 提供。
final class CodeTextView: NSTextView, NSLayoutManagerDelegate {
    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let rowHeight: CGFloat = 17
    /// 折行后每一段的高度（与系统文本的行高一致）。
    static let lineHeight: CGFloat = 15
    /// 正文字体，在 setRows 之前设定。
    var codeFont = CodeTextView.font { didSet { advance = "0".codeWidth(codeFont) } }
    private lazy var advance = "0".codeWidth(codeFont)
    /// 文字顶端到基线的整数距离。
    private var ascent: CGFloat { ceil(codeFont.ascender) }

    private(set) var rows: [CodeRow] = []
    /// 每行在文本中的起点（UTF-16）。
    private var starts: [Int] = []
    private var length = 0
    var leading: CGFloat = 4
    /// 整行放得下时文字上方的空白。
    var lineInset: CGFloat = 1
    var wraps = false
    var syntax: DiffSyntax.Language?
    /// 折行的并排视图中，较矮一侧补上的高度。
    var rowPadding: [Int: CGFloat] = [:]
    var showsInvisibles = false { didSet { if oldValue != showsInvisibles { needsDisplay = true } } }
    /// 行底色与行内改动底色，只为可见行求值。
    var tint: (Int) -> NSColor? = { _ in nil }
    var emphasis: (Int) -> (range: NSRange, color: NSColor)? = { _ in nil }
    /// 没有选中文字时 ⌘C 复制的内容（勾选的行）。
    var fallbackCopy: () -> String? = { nil }
    var contextMenu: ((Int) -> NSMenu?)?
    /// 单击（没有拖选）某一行。双击选词时会先触发一次单击，第二次按下时再触发一次以撤回。
    var onClick: ((Int) -> Void)?
    var onSpace: (() -> Void)?
    private var clicked = false

    override var textContainerOrigin: NSPoint { NSPoint(x: leading, y: 0) }

    // MARK: - 内容

    func setRows(_ rows: [CodeRow], noteIndent: CGFloat) {
        self.rows = rows
        rowPadding = [:]
        starts.removeAll(keepingCapacity: true)
        starts.reserveCapacity(rows.count)
        length = 0
        var content = ""
        for (index, row) in rows.enumerated() {
            if index > 0 { content += "\n"; length += 1 }
            starts.append(length)
            let shown = Self.displayText(row.text)
            content += shown
            length += shown.utf16.count
        }
        let text = NSMutableAttributedString(string: content, attributes: [
            .font: codeFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph(indent: 0)
        ])
        let note = paragraph(indent: noteIndent)
        for (index, row) in rows.enumerated() where row.style == .note {
            let range = NSRange(location: starts[index], length: min(rowLength(index) + 1, length - starts[index]))
            text.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range)
            if let toolTip = row.toolTip { text.addAttribute(.toolTip, value: toolTip, range: range) }
            if row.indented { text.addAttribute(.paragraphStyle, value: note, range: range) }
        }
        if let syntax { DiffSyntax.highlight(text, language: syntax, rows: rows, starts: starts) }
        textStorage?.setAttributedString(text)
        // 换内容后插入点默认落在末尾，会把视图带到底部。
        setSelectedRange(NSRange(location: 0, length: 0))
    }

    private func paragraph(indent: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = wraps ? .byWordWrapping : .byClipping
        style.baseWritingDirection = .leftToRight
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        return style
    }

    /// 行内若有换页、单独的回车等会让排版另起一行的字符，用同样长度的可见符号代替显示；复制时仍取原文。
    private static func displayText(_ text: String) -> String {
        let breaks = text.unicodeScalars.contains { [0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029].contains($0.value) }
        guard breaks else { return text }
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0B, 0x0C, 0x0D: result.append(Unicode.Scalar(0x2400 + scalar.value)!)
            case 0x85, 0x2028, 0x2029: result.append("\u{2424}")
            default: result.append(scalar)
            }
        }
        return String(result)
    }

    private func rowLength(_ row: Int) -> Int {
        (row + 1 < starts.count ? starts[row + 1] - 1 : length) - starts[row]
    }

    private func row(containing index: Int) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] <= index { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    // MARK: - 行的位置

    /// 行在本视图中的区域。不折行时每行等高，直接算出，不触发排版。
    func rect(ofRow row: Int) -> NSRect {
        guard rows.indices.contains(row) else { return .zero }
        guard wraps, let layoutManager, let container = textContainer else {
            return NSRect(x: 0, y: CGFloat(row) * Self.rowHeight, width: bounds.width, height: Self.rowHeight)
        }
        let length = rowLength(row)
        if row == rows.count - 1, length == 0 {
            layoutManager.ensureLayout(for: container)
            let extra = layoutManager.extraLineFragmentRect
            return NSRect(x: 0, y: extra.minY, width: bounds.width, height: max(extra.height, Self.rowHeight))
        }
        let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: starts[row], length: max(length, 1)),
                                              actualCharacterRange: nil)
        let first = layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let last = layoutManager.lineFragmentRect(forGlyphAt: max(glyphs.location, glyphs.upperBound - 1), effectiveRange: nil)
        return NSRect(x: 0, y: first.minY, width: bounds.width, height: last.maxY - first.minY)
    }

    func row(atY y: CGFloat) -> Int? {
        guard y >= 0, !rows.isEmpty else { return nil }
        guard wraps, let layoutManager, let container = textContainer else {
            let row = Int(y / Self.rowHeight)
            return row < rows.count ? row : nil
        }
        layoutManager.ensureLayout(forBoundingRect: NSRect(x: 0, y: y, width: 1, height: Self.rowHeight), in: container)
        let used = layoutManager.usedRect(for: container)
        guard y < max(used.maxY, layoutManager.extraLineFragmentRect.maxY) else { return nil }
        if layoutManager.extraLineFragmentRect.height > 0, y >= layoutManager.extraLineFragmentRect.minY { return rows.count - 1 }
        let glyph = layoutManager.glyphIndex(for: NSPoint(x: 0, y: y), in: container)
        return row(containing: layoutManager.characterIndexForGlyph(at: glyph))
    }

    func rows(in rect: NSRect) -> Range<Int> {
        guard !rows.isEmpty, rect.height > 0, let first = row(atY: max(0, rect.minY)) else { return 0..<0 }
        return first..<((row(atY: rect.maxY) ?? rows.count - 1) + 1)
    }

    // MARK: - 排版

    /// 整段放得下的行高 17；折行时每段 15（与原来的 Text 一致）。文字基线固定，不受中文等后备字体影响。
    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange glyphs: NSRange) -> Bool {
        var height = Self.rowHeight, inset = lineInset
        if wraps {
            let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let row = row(containing: characters.location)
            let end = starts[row] + rowLength(row)
            if characters.location > starts[row] || characters.upperBound < end { height = Self.lineHeight; inset = 0 }
            if characters.upperBound >= end { height += rowPadding[row] ?? 0 }
        }
        rect.pointee.size.height = height
        used.pointee.size.height = height
        baselineOffset.pointee = inset + ascent
        return true
    }

    /// 制表符固定显示为 4 个字符宽。
    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt index: Int) -> NSLayoutManager.ControlCharacterAction {
        (textStorage?.string as NSString?)?.character(at: index) == 9 ? .whitespace : action
    }

    func layoutManager(_ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyph: Int, for textContainer: NSTextContainer,
                       proposedLineFragment: NSRect, glyphPosition: NSPoint, characterIndex: Int) -> NSRect {
        NSRect(x: glyphPosition.x, y: glyphPosition.y, width: 4 * advance, height: proposedLineFragment.height)
    }

    // MARK: - 绘制

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        for row in rows(in: rect) {
            let frame = self.rect(ofRow: row)
            if let color = tint(row) {
                color.setFill()
                NSRect(x: 0, y: frame.minY, width: bounds.width, height: frame.height - (rowPadding[row] ?? 0)).fill()
            }
            if let (range, color) = emphasis(row), let layoutManager, let container = textContainer, range.upperBound <= rowLength(row) {
                color.setFill()
                let characters = NSRange(location: starts[row] + range.location, length: range.length)
                let glyphs = layoutManager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
                layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                                      in: container) { box, _ in
                    // 高度取字体的上下沿，左右对齐到半点，与系统文本的底色一致。
                    let baseline = box.minY + (box.height < Self.rowHeight ? 0 : self.lineInset) + self.ascent
                    let left = floor((self.leading + box.minX) * 2) / 2, right = floor((self.leading + box.maxX) * 2) / 2
                    NSRect(x: left, y: baseline - self.codeFont.ascender, width: right - left,
                           height: self.codeFont.ascender - self.codeFont.descender).fill()
                }
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if showsInvisibles { drawInvisibles(in: dirtyRect) }
    }

    private func drawInvisibles(in rect: NSRect) {
        guard let layoutManager, let container = textContainer, let string = textStorage?.string as NSString? else { return }
        func mark(_ text: String) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [.font: codeFont, .foregroundColor: NSColor.labelColor])
        }
        let space = mark("·"), tab = mark("→"), carriageReturn = mark("␍")
        for row in rows(in: rect) where rows[row].style == .code {
            let length = rowLength(row)
            for index in starts[row]..<(starts[row] + length) {
                let character = string.character(at: index)
                guard character == 32 || character == 9 else { continue }
                let glyph = layoutManager.glyphIndexForCharacter(at: index)
                let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let position = layoutManager.location(forGlyphAt: glyph)
                (character == 32 ? space : tab).draw(with: NSRect(x: leading + fragment.minX + position.x, y: fragment.minY + position.y,
                                                                  width: 0, height: 0), options: [])
            }
            if rows[row].carriageReturn {
                let frame = self.rect(ofRow: row)
                var x: CGFloat = 0, baseline = frame.minY + lineInset + ascent
                if length > 0 {
                    let glyph = layoutManager.glyphIndexForCharacter(at: starts[row] + length - 1)
                    x = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).maxX
                    baseline = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + layoutManager.location(forGlyphAt: glyph).y
                }
                carriageReturn.draw(with: NSRect(x: leading + x, y: baseline, width: 0, height: 0), options: [])
            }
        }
    }

    // MARK: - 复制

    /// 所选范围的源码。标题、占位行不计入；只选中标题时复制标题本身。
    func source(in range: NSRange) -> String {
        guard range.length > 0, !rows.isEmpty else { return "" }
        let selected = row(containing: range.location)...row(containing: range.upperBound - 1)
        let wanted: CodeRow.Style = selected.contains { rows[$0].style == .code } ? .code : .note
        var result = ""
        for index in selected where rows[index].style == wanted {
            let start = starts[index], end = start + rowLength(index)
            let from = max(range.location, start), to = min(range.upperBound, end)
            if from < to { result += (rows[index].text as NSString).substring(with: NSRange(location: from - start, length: to - from)) }
            if range.upperBound > end { result += "\n" }
        }
        return result
    }

    var selectedSource: String? {
        let text = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }.map(source).joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    /// 选中的文字涉及的行。
    var selectedRows: IndexSet {
        var result = IndexSet()
        for range in selectedRanges.map(\.rangeValue) where range.length > 0 {
            result.insert(integersIn: row(containing: range.location)...row(containing: range.upperBound - 1))
        }
        return result
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    /// 拖出文字和系统服务也使用源码。
    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let selectedSource else { return false }
        return pboard.setString(selectedSource, forType: .string)
    }

    override func copy(_ sender: Any?) {
        if let text = selectedSource ?? fallbackCopy() { Clipboard.copy(text) }
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return selectedRange().length > 0 || fallbackCopy() != nil }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: - 事件

    override func mouseDown(with event: NSEvent) {
        let hadSelection = selectedRange().length > 0
        let row = row(atY: convert(event.locationInWindow, from: nil).y)
        // super 会一直跟踪到松开鼠标。
        super.mouseDown(with: event)
        guard let onClick, let row, event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty else { return }
        if event.clickCount == 1 {
            // 原来有选区时，这一下只用来取消选取。
            clicked = !hadSelection && selectedRange().length == 0
            if clicked { onClick(row) }
        } else if event.clickCount == 2, clicked {
            clicked = false
            onClick(row)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        menu(atRow: row(atY: convert(event.locationInWindow, from: nil).y))
    }

    func menu(atRow row: Int?) -> NSMenu? {
        guard let row else { return nil }
        if let contextMenu { return contextMenu(row) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(copyItem(forRow: row))
        return menu
    }

    /// 右键菜单的 Copy：依次取选中的文字、勾选的行、指针所在行。
    func copyItem(forRow row: Int) -> NSMenuItem {
        let line = rows[row]
        let text = selectedSource ?? fallbackCopy() ?? ([.code, .note].contains(line.style) ? line.text : nil)
        return MenuAction("Copy", enabled: text != nil) { if let text { Clipboard.copy(text) } }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49, let onSpace, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty { onSpace() }
        else { super.keyDown(with: event) }
    }
}

/// Edit › Find 的目标：焦点所在的代码视图，否则取窗口里显示的那一个（优先已打开查找栏的）。
@MainActor
final class CodeFinder: NSObject, NSMenuItemValidation {
    static let shared = CodeFinder()

    static func target(in window: NSWindow?) -> NSTextView? {
        if let focused = window?.firstResponder as? NSTextView, !focused.isFieldEditor, focused.usesFindBar || focused.isEditable { return focused }
        func texts(_ view: NSView) -> [NSTextView] {
            guard !view.isHidden else { return [] }
            if let text = view as? NSTextView { return text.usesFindBar && !text.visibleRect.isEmpty ? [text] : [] }
            return view.subviews.flatMap(texts)
        }
        let candidates = window?.contentView.map(texts) ?? []
        return candidates.first { $0.enclosingScrollView?.isFindBarVisible == true } ?? candidates.last
    }

    @objc func performTextFinderAction(_ sender: Any?) {
        guard let window = NSApp.keyWindow, let text = Self.target(in: window) else { return }
        if window.firstResponder !== text, text.enclosingScrollView?.isFindBarVisible != true { window.makeFirstResponder(text) }
        text.performTextFinderAction(sender)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let text = Self.target(in: NSApp.keyWindow) else { return false }
        return text.validateUserInterfaceItem(item)
    }
}

/// 直接执行闭包的菜单项。
final class MenuAction: NSMenuItem {
    private let perform: () -> Void

    init(_ title: String, enabled: Bool = true, action: @escaping () -> Void) {
        perform = action
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        isEnabled = enabled
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc func run() { perform() }
}

/// 固定在代码左侧的行号栏：纵向与代码同步，横向不动。只绘制可见行。
class CodeGutter: NSView {
    weak var pane: CodePane?
    var width: CGFloat { 0 }
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// rect 是该行在行号栏中的区域。
    func draw(row: Int, in rect: NSRect) {}

    override func draw(_ dirtyRect: NSRect) {
        Palette.canvasColor.setFill()
        bounds.fill()
        for (row, rect) in visibleRows() { draw(row: row, in: rect) }
    }

    func visibleRows() -> [(row: Int, rect: NSRect)] {
        guard let text = pane?.text else { return [] }
        return text.rows(in: text.convert(bounds, from: self).intersection(text.bounds)).map { row in
            let frame = text.rect(ofRow: row)
            return (row, NSRect(x: 0, y: convert(NSPoint(x: 0, y: frame.minY), from: text).y, width: bounds.width, height: frame.height))
        }
    }

    func row(at event: NSEvent) -> Int? {
        guard let text = pane?.text else { return nil }
        return text.row(atY: text.convert(event.locationInWindow, from: nil).y)
    }

    static func number(_ value: Int, font: NSFont, right: CGFloat, y: CGFloat) {
        let text = NSAttributedString(string: String(value), attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        // 与系统文本一样按半点对齐。
        text.draw(at: NSPoint(x: right - ceil(text.size().width * 2) / 2, y: y))
    }

    override func scrollWheel(with event: NSEvent) { pane?.scroll.scrollWheel(with: event) }
    override func menu(for event: NSEvent) -> NSMenu? { pane?.text.menu(atRow: row(at: event)) }
}

/// 查找栏出现或消失时也会重新布局，借此同步行号栏。
final class CodeScrollView: NSScrollView {
    var onTile: (() -> Void)?

    override func tile() {
        if scrollerStyle != .overlay { scrollerStyle = .overlay }
        super.tile()
        onTile?()
    }

    /// 查找栏占用的高度。macOS 26 起它悬浮在内容上方（inset），此前是把内容区下移（shift）。
    var findBar: (shift: CGFloat, inset: CGFloat) {
        guard isFindBarVisible, let height = findBarView?.frame.height else { return (0, 0) }
        let shift = contentView.frame.minY
        return shift > 0 ? (shift, 0) : (0, height)
    }
}

/// 行号栏 + 代码 + 常驻横向滚动条。
final class CodePane: NSView {
    /// 最后一行下方的空白，横向滚动条不会挡住它。
    static let bottomInset = OverflowScrollbar.height + 1

    let text: CodeTextView
    let gutter: CodeGutter
    let scroll = CodeScrollView()
    let scrollbar = OverflowScrollbar()
    private let storage = NSTextStorage()
    private var trailing: CGFloat = 16
    private var textWidth: CGFloat = 0
    /// 为对侧的查找栏让出的高度，保持并排的两栏逐行对齐。
    private(set) var topInset: CGFloat = 0 { didSet { if oldValue != topInset { needsLayout = true; layoutSubtreeIfNeeded() } } }
    private var contentInset: CGFloat = 0
    var onScroll: (() -> Void)?
    var onTile: (() -> Void)?
    override var isFlipped: Bool { true }

    init(gutter: CodeGutter) {
        self.gutter = gutter
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 1_000_000, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        layoutManager.addTextContainer(container)
        layoutManager.usesFontLeading = false
        storage.addLayoutManager(layoutManager)
        text = CodeTextView(frame: .zero, textContainer: container)
        super.init(frame: .zero)
        clipsToBounds = true
        layoutManager.delegate = text

        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.importsGraphics = false
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        text.isAutomaticLinkDetectionEnabled = false
        text.isAutomaticDataDetectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.drawsBackground = true
        text.backgroundColor = Palette.canvasColor
        text.textContainerInset = NSSize(width: 0, height: Self.bottomInset / 2)
        text.isHorizontallyResizable = false
        text.isVerticallyResizable = false
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        scroll.drawsBackground = true
        scroll.backgroundColor = Palette.canvasColor
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = text
        addSubview(scroll)
        addSubview(gutter)
        gutter.pane = self
        scrollbar.attach(to: scroll, in: self)
        scroll.onTile = { [weak self] in
            self?.tileDecorations()
            self?.onTile?()
        }
        let clip = scroll.contentView
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(didScroll), name: name, object: clip)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// textWidth 为最长一行的宽度；wraps 时忽略。保留当前纵向位置，内容变短时自动收回。
    func setRows(_ rows: [CodeRow], textWidth: CGFloat, wraps: Bool, noteIndent: CGFloat = 0, leading: CGFloat = 4, trailing: CGFloat = 16,
                 lineInset: CGFloat = 1) {
        let position = scroll.contentView.bounds.minY
        // 查找结果指向旧文本，内容换新前先收起查找栏。
        if scroll.isFindBarVisible { hideFindBar() }
        text.wraps = wraps
        text.leading = leading
        text.lineInset = lineInset
        text.isVerticallyResizable = wraps
        self.trailing = trailing
        self.textWidth = textWidth + noteIndent
        text.setRows(rows, noteIndent: noteIndent)
        fitText()
        scroll(toY: position)
        gutter.needsDisplay = true
        needsLayout = true
    }

    private func hideFindBar() {
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.hideFindInterface.rawValue
        text.performTextFinderAction(item)
    }

    override func layout() {
        super.layout()
        let width = gutter.width
        scrollbar.leading = width
        scroll.frame = NSRect(x: width, y: topInset, width: max(0, bounds.width - width), height: max(0, bounds.height - topInset))
        fitText()
        tileDecorations()
    }

    private func fitText() {
        let clip = scroll.contentView.bounds.size
        guard clip.width > 0, let container = text.textContainer else { return }
        if text.wraps {
            let width = max(40, clip.width - text.leading - trailing)
            text.minSize = NSSize(width: 0, height: clip.height)
            if container.size.width != width || text.frame.width != clip.width {
                // 改变宽度会重新折行，保持顶部显示的仍是同一行。首次布局从头开始。
                let top = text.frame.width > 0 ? topRow : 0
                container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
                text.setFrameSize(NSSize(width: clip.width, height: max(clip.height, text.frame.height)))
                text.sizeToFit()
                scrollToRow(top)
            }
        } else {
            if container.size.width != 1_000_000 { container.size = NSSize(width: 1_000_000, height: CGFloat.greatestFiniteMagnitude) }
            let height = CGFloat(text.rows.count) * CodeTextView.rowHeight + Self.bottomInset
            let size = NSSize(width: max(clip.width, text.leading + textWidth + trailing), height: max(clip.height, height))
            if text.frame.size != size { text.setFrameSize(size) }
        }
    }

    /// 正文实际可见的区域（不含查找栏），本视图坐标。
    var visibleFrame: NSRect {
        var frame = convert(scroll.contentView.frame, from: scroll)
        let inset = scroll.findBar.inset
        frame.origin.y += inset
        frame.size.height = max(0, frame.height - inset)
        return frame
    }

    /// 对侧打开了查找栏：让出同样的位置。
    func match(_ other: CodePane) {
        let own = scroll.findBar, peer = other.scroll.findBar
        topInset = max(0, peer.shift + peer.inset - own.shift - own.inset)
    }

    private func tileDecorations() {
        let clip = scroll.contentView
        if clip.contentInsets.top != contentInset {
            // 查找栏出现或消失时，内容随之下移或上移，不让它盖住正在看的行。
            let delta = clip.contentInsets.top - contentInset
            contentInset = clip.contentInsets.top
            scroll(toY: clip.bounds.minY - delta)
        }
        let visible = visibleFrame
        let frame = NSRect(x: 0, y: visible.minY, width: gutter.width, height: visible.height)
        if gutter.frame != frame { gutter.frame = frame }
        gutter.needsDisplay = true
        scrollbar.refresh()
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.canvasColor.setFill()
        dirtyRect.fill()
    }

    @objc private func didScroll() {
        gutter.needsDisplay = true
        onScroll?()
    }

    // MARK: - 滚动

    /// 视口顶部所在的行。
    var topRow: Int {
        let y = scroll.contentView.bounds.minY + contentInset
        return y <= 0 ? 0 : text.row(atY: y) ?? max(0, text.rows.count - 1)
    }

    func scrollToRow(_ row: Int) { scroll(toY: text.rect(ofRow: row).minY - contentInset) }

    func scroll(toY y: CGFloat) {
        let clip = scroll.contentView
        let maximum = max(0, text.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(max(-contentInset, y), maximum)))
        scroll.reflectScrolledClipView(clip)
    }

    func centerRow(_ row: Int) {
        let clip = scroll.contentView
        let y = min(max(0, text.rect(ofRow: row).midY - clip.bounds.height / 2), max(0, text.frame.height - clip.bounds.height))
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y))
        } completionHandler: { [weak scroll] in
            MainActor.assumeIsolated { if let scroll { scroll.reflectScrolledClipView(scroll.contentView) } }
        }
    }
}

extension String {
    /// 等宽代码字体下的显示宽度。可打印 ASCII 等宽，其余按实际字形量宽；制表符须已展开。
    @MainActor func codeWidth(_ codeFont: NSFont? = nil) -> CGFloat {
        let bytes = utf8, font = codeFont ?? CodeTextView.font
        return bytes.allSatisfy { (32..<127).contains($0) } ? CGFloat(bytes.count) * Self.advance(font)
            : (self as NSString).size(withAttributes: [.font: font]).width
    }

    @MainActor private static var advances: [NSFont: CGFloat] = [:]
    @MainActor private static func advance(_ font: NSFont) -> CGFloat {
        if let width = advances[font] { return width }
        let width = ("0" as NSString).size(withAttributes: [.font: font]).width
        advances[font] = width
        return width
    }
}
