import AppKit

/// Fork's two-row toolbar control. The original item keeps ownership of its actions, validation and menu.
@MainActor
final class ToolbarActionView: NSView {
    static func toolbarItem(for source: NSToolbarItem, width: CGFloat? = nil) -> NSToolbarItem {
        let item = ToolbarActionItem(source)
        (item.view as? ToolbarActionView)?.preferredWidth = width
        return item
    }

    /// 可伸缩的一项：`card` 的中心尽量放在 `centerX` 给出的窗口横坐标上，`trailing` 按钮紧跟其后（Fork 的仓库框和 Branch）。
    /// 放不下时贴着左侧，`card` 最窄缩到 `minimumCardWidth`；项本身吃掉其余空间，把后面的按钮推到窗口右缘。
    static func centeredItem(_ identifier: NSToolbarItem.Identifier, card: NSView, cardSize: NSSize,
                             trailing: NSToolbarItem, centerX: @escaping (NSWindow) -> CGFloat?) -> NSToolbarItem {
        ToolbarCenteredItem(identifier, card: card, cardSize: cardSize, trailing: trailing, centerX: centerX)
    }

    /// Fork 左侧的一组按钮：每个按钮放在固定位置，`separatorBefore` 的按钮左侧画一条分隔线（Fetch | Pull | Push）。
    struct Slot {
        let source: NSToolbarItem
        let x: CGFloat
        let width: CGFloat
        var separatorBefore = false
    }

    static func clusterItem(_ identifier: NSToolbarItem.Identifier, label: String, slots: [Slot]) -> NSToolbarItem {
        ToolbarClusterItem(identifier, label: label, slots: slots)
    }

    private let source: NSToolbarItem
    private let icon = ToolbarGlyphView()
    private let caption = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "")
    private let primary = ToolbarButton()
    private var disclosure: ToolbarButton?
    private var widthConstraint: NSLayoutConstraint!
    /// 固定宽度（按钮组按 Fork 的间距排布时使用），为空时按标题宽度计算。
    var preferredWidth: CGFloat? { didSet { refresh() } }

    fileprivate init(source: NSToolbarItem) {
        self.source = source
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        icon.setAccessibilityElement(false)
        caption.font = .systemFont(ofSize: 11)
        caption.alignment = .center
        caption.setAccessibilityElement(false)
        addSubview(icon)
        addSubview(caption)
        if source.itemIdentifier == .push || source.itemIdentifier == .pull {
            badge.font = .systemFont(ofSize: 9, weight: .semibold)
            badge.textColor = .white
            badge.alignment = .center
            badge.wantsLayer = true
            badge.layer?.cornerRadius = 6
            badge.layer?.backgroundColor = NSColor.systemGray.cgColor
            badge.setAccessibilityElement(false)
            addSubview(badge)
        }
        let menuItem = source as? NSMenuToolbarItem
        primary.target = self
        primary.action = source.action == nil && menuItem != nil ? #selector(popUpMenu) : #selector(performPrimary)
        addSubview(primary)
        if menuItem != nil {
            primary.showMenu = { [weak self] in self?.popUpMenu() }
            if source.action != nil {
                let arrow = ToolbarButton()
                arrow.target = self
                arrow.action = #selector(popUpMenu)
                arrow.setAccessibilityRole(.popUpButton)
                arrow.drawsChevron = true
                addSubview(arrow)
                primary.nextKeyView = arrow
                disclosure = arrow
            } else {
                primary.setAccessibilityRole(.popUpButton)
            }
        }
        widthConstraint = widthAnchor.constraint(equalToConstant: 40)
        NSLayoutConstraint.activate([widthConstraint, heightAnchor.constraint(equalToConstant: 42)])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    fileprivate static let glyphColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.914, green: 0.914, blue: 0.914, alpha: 1) : .labelColor
    }
    // An opaque tint keeps inactive glyphs readable on a material-backed title bar.
    fileprivate static let disabledColor = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let level: CGFloat = dark ? 0.63 : 0.44
        return NSColor(srgbRed: level, green: level, blue: level, alpha: 1)
    }
    private static let captionColor = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let level: CGFloat = dark ? 0.75 : 0.32
        return NSColor(srgbRed: level, green: level, blue: level, alpha: 1)
    }

    fileprivate func refresh() {
        let title = source.label
        caption.stringValue = title
        icon.image = source.image
        let enabled = source.isEnabled
        icon.tint = enabled ? Self.glyphColor : Self.disabledColor
        caption.textColor = enabled ? Self.captionColor : Self.disabledColor
        primary.isEnabled = enabled
        primary.setAccessibilityLabel(title)
        if badge.superview != nil {
            let branch = (source.target as? WorkspaceWindowController)?.selected?.currentBranch
            let count = (source.itemIdentifier == .pull ? branch?.behind : branch?.ahead) ?? 0
            badge.isHidden = count == 0
            badge.stringValue = count > 99 ? "99+" : String(count)
            primary.setAccessibilityValue(count == 0 ? nil : String(count))
        }
        primary.toolTip = source.toolTip
        disclosure?.isEnabled = enabled
        disclosure?.setAccessibilityLabel("\(title) menu")
        disclosure?.toolTip = "\(title) menu"
        widthConstraint.constant = preferredWidth ?? max(disclosure == nil ? 25 : 48, ceil(caption.intrinsicContentSize.width) + 4)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let center = bounds.midX
        // 标题可以比按钮宽（Fork 的 Quick Launch），保持居中。
        let captionWidth = max(bounds.width, ceil(caption.intrinsicContentSize.width))
        caption.frame = NSRect(x: round(center - captionWidth / 2), y: 27, width: captionWidth, height: 15)
        let iconCenter = center - (disclosure == nil ? 0 : 10.5)
        let side: CGFloat
        switch source.itemIdentifier {
        case .openIn: side = 20
        case .workspaces, .branch: side = 15
        default: side = 17
        }
        icon.frame = NSRect(x: round(iconCenter - side / 2), y: round(14 - side / 2), width: side, height: side)
        if badge.superview != nil, !badge.isHidden {
            let width = max(13, ceil(badge.intrinsicContentSize.width) + 3)
            badge.frame = NSRect(x: bounds.width - width, y: 0, width: width, height: 12)
        }
        primary.frame = bounds
        if let disclosure {
            disclosure.frame = NSRect(x: round(center + 5), y: 1, width: 18, height: 24)
        }
    }

    @objc fileprivate func performPrimary() {
        guard source.isEnabled, let action = source.action else { return }
        NSApp.sendAction(action, to: source.target, from: source)
    }

    @objc private func popUpMenu() {
        guard source.isEnabled, let item = source as? NSMenuToolbarItem else { return }
        item.menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY + 1), in: self)
    }
}

private final class ToolbarGlyphView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var tint: NSColor = .labelColor { didSet { needsDisplay = true } }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image, image.size.width > 0, image.size.height > 0,
              let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let rect = NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                          width: size.width, height: size.height)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        tint.setFill()
        bounds.fill(using: .sourceIn)
        context.endTransparencyLayer()
    }
}

/// A plain NSToolbarItem can host a custom view on every supported macOS version.
/// Keeping the original item separate also preserves validation with the original target and sender.
@MainActor
private final class ToolbarActionItem: NSToolbarItem, NSMenuDelegate {
    private let source: NSToolbarItem
    private let control: ToolbarActionView
    private var observations: [NSKeyValueObservation] = []

    init(_ source: NSToolbarItem) {
        self.source = source
        control = ToolbarActionView(source: source)
        super.init(itemIdentifier: source.itemIdentifier)
        label = source.label
        paletteLabel = source.paletteLabel
        toolTip = source.toolTip
        visibilityPriority = source.visibilityPriority
        view = control
        let overflow = NSMenuItem(title: source.label, action: #selector(activate), keyEquivalent: "")
        overflow.target = self
        if source is NSMenuToolbarItem {
            overflow.action = nil
            let menu = NSMenu(title: source.label)
            menu.autoenablesItems = false
            menu.delegate = self
            overflow.submenu = menu
        }
        menuFormRepresentation = overflow
        observations = [
            source.observe(\.label) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } },
            source.observe(\.isEnabled) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } }
        ]
        validate()
    }

    required init(coder: NSCoder) { fatalError() }

    override func validate() {
        if !(source is NSMenuToolbarItem), let action = source.action,
           let target = NSApp.target(forAction: action, to: source.target, from: source) as? NSToolbarItemValidation {
            source.isEnabled = target.validateToolbarItem(source)
        } else {
            source.validate()
        }
        refresh()
    }

    private func refresh() {
        label = source.label
        isEnabled = source.isEnabled
        menuFormRepresentation?.title = source.label
        menuFormRepresentation?.isEnabled = source.isEnabled
        control.refresh()
    }

    @objc private func activate() {
        validate()
        control.performPrimary()
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        validate()
        return source.isEnabled
    }

    // Copy the currently available commands without reparenting the original popup menu.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        validate()
        guard source.isEnabled, let original = (source as? NSMenuToolbarItem)?.menu else { return }
        original.delegate?.menuNeedsUpdate?(original)
        if source.action != nil {
            menu.addItem(withTitle: source.label, action: #selector(activate), keyEquivalent: "").target = self
            if !original.items.isEmpty { menu.addItem(.separator()) }
        }
        for item in original.items {
            if let copy = item.copy() as? NSMenuItem { menu.addItem(copy) }
        }
    }
}

/// 一组按 Fork 位置排布的工具栏按钮。各按钮仍由自己的原始项负责动作、校验和菜单。
@MainActor
private final class ToolbarClusterItem: NSToolbarItem {
    private let members: [ToolbarActionItem]

    init(_ identifier: NSToolbarItem.Identifier, label: String, slots: [ToolbarActionView.Slot]) {
        members = slots.map { ToolbarActionItem($0.source) }
        super.init(itemIdentifier: identifier)
        self.label = label
        paletteLabel = label
        let container = ToolbarClusterView()
        container.separators = slots.filter(\.separatorBefore).map(\.x)
        var constraints = [container.heightAnchor.constraint(equalToConstant: 42),
                           container.widthAnchor.constraint(equalToConstant: slots.map { $0.x + $0.width }.max() ?? 0)]
        let overflow = NSMenu(title: label)
        for (slot, member) in zip(slots, members) {
            guard let control = member.view as? ToolbarActionView else { continue }
            control.preferredWidth = slot.width
            container.addSubview(control)
            constraints += [control.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: slot.x),
                            control.topAnchor.constraint(equalTo: container.topAnchor)]
            if let item = member.menuFormRepresentation { overflow.addItem(item) }
        }
        NSLayoutConstraint.activate(constraints)
        view = container
        let menuItem = NSMenuItem(title: label, action: nil, keyEquivalent: "")
        menuItem.submenu = overflow
        menuFormRepresentation = menuItem
    }

    required init(coder: NSCoder) { fatalError() }

    override func validate() { members.forEach { $0.validate() } }
}

@MainActor
private final class ToolbarCenteredItem: NSToolbarItem {
    private let trailing: ToolbarActionItem

    init(_ identifier: NSToolbarItem.Identifier, card: NSView, cardSize: NSSize,
         trailing source: NSToolbarItem, centerX: @escaping (NSWindow) -> CGFloat?) {
        trailing = ToolbarActionItem(source)
        super.init(itemIdentifier: identifier)
        label = ""
        let control = trailing.view as? ToolbarActionView
        control?.preferredWidth = 52
        view = ToolbarCenteredView(card: card, cardSize: cardSize, trailing: control, centerX: centerX)
        visibilityPriority = .high
    }

    required init(coder: NSCoder) { fatalError() }

    override func validate() { trailing.validate() }
}

private final class ToolbarCenteredView: NSView {
    // Fork：Branch 按钮在仓库框右侧 7 点处，宽 52。
    private static let gap: CGFloat = 7
    private let card: NSView
    private let cardSize: NSSize
    private let trailing: NSView?
    private let centerX: (NSWindow) -> CGFloat?

    init(card: NSView, cardSize: NSSize, trailing: NSView?, centerX: @escaping (NSWindow) -> CGFloat?) {
        self.card = card
        self.cardSize = cardSize
        self.trailing = trailing
        self.centerX = centerX
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        card.translatesAutoresizingMaskIntoConstraints = true
        // Branch 由 layout() 手工定位，先按约束确定初始大小，避免首次安装时和零尺寸的 autoresizing mask 冲突。
        if let trailing { trailing.setFrameSize(trailing.fittingSize) }
        trailing?.translatesAutoresizingMaskIntoConstraints = true
        addSubview(card)
        if let trailing { addSubview(trailing) }
        setContentHuggingPriority(.init(1), for: .horizontal)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: minimumWidth),
            widthAnchor.constraint(lessThanOrEqualToConstant: 10_000),
            heightAnchor.constraint(equalToConstant: 42)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private var trailingWidth: CGFloat { trailing.map { $0.fittingSize.width } ?? 0 }
    // 窗口较窄时仓库框缩窄，保证右侧按钮不进溢出菜单。
    private static let minimumCardWidth: CGFloat = 200
    private var trailingSpace: CGFloat { trailing == nil ? 0 : Self.gap + trailingWidth }
    private var minimumWidth: CGFloat { min(cardSize.width, Self.minimumCardWidth) + trailingSpace }

    override func layout() {
        super.layout()
        let width = max(min(cardSize.width, bounds.width - trailingSpace), 0)
        var x: CGFloat = 0
        if let window, let center = centerX(window) {
            let origin = convert(bounds, to: nil).minX
            x = (center - width / 2 - origin).rounded()
        }
        x = min(max(0, x), max(0, bounds.width - width - trailingSpace))
        card.frame = NSRect(x: x, y: ((bounds.height - cardSize.height) / 2).rounded(), width: width, height: cardSize.height)
        trailing?.frame = NSRect(x: card.frame.maxX + Self.gap, y: 0, width: trailingWidth, height: bounds.height)
    }
}

private final class ToolbarClusterView: NSView {
    var separators: [CGFloat] = [] { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // 与 Stash、Branch 菜单箭头前的分隔线同一样式。
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        for x in separators {
            NSRect(x: x - 1, y: 3, width: 1, height: 20).fill()
        }
    }
}

@MainActor
private final class ToolbarButton: NSButton {
    var showMenu: (() -> Void)?
    var drawsChevron = false

    init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .exterior
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted {
            NSColor.labelColor.withAlphaComponent(0.10).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        }
        guard drawsChevron else { return }
        NSColor.separatorColor.setStroke()
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 1, y: bounds.midY - 10))
        path.line(to: NSPoint(x: 1, y: bounds.midY + 10))
        path.stroke()
        path.removeAllPoints()
        let color: NSColor = isEnabled ? ToolbarActionView.glyphColor : ToolbarActionView.disabledColor
        color.setStroke()
        let y = bounds.midY
        let sign: CGFloat = isFlipped ? 1 : -1
        let center = bounds.midX + 1
        path.move(to: NSPoint(x: center - 2.5, y: y - sign * 1.25))
        path.line(to: NSPoint(x: center, y: y + sign * 1.25))
        path.line(to: NSPoint(x: center + 2.5, y: y - sign * 1.25))
        path.lineWidth = 1.35
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }

    override func keyDown(with event: NSEvent) {
        if isEnabled, event.specialKey == .downArrow, let showMenu { showMenu() }
        else if isEnabled, event.keyCode == 36 || event.keyCode == 76 { performClick(nil) }
        else { super.keyDown(with: event) }
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard isEnabled, let showMenu else { return false }
        showMenu()
        return true
    }
}
