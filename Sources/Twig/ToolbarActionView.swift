import AppKit

/// Fork's two-row toolbar control. The original item keeps ownership of its actions, validation and menu.
@MainActor
final class ToolbarActionView: NSView {
    static func toolbarItem(for source: NSToolbarItem) -> NSToolbarItem {
        ToolbarActionItem(source)
    }

    private let source: NSToolbarItem
    private let icon = ToolbarGlyphView()
    private let caption = NSTextField(labelWithString: "")
    private let primary = ToolbarButton()
    private var disclosure: ToolbarButton?
    private var widthConstraint: NSLayoutConstraint!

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
        primary.toolTip = source.toolTip
        disclosure?.isEnabled = enabled
        disclosure?.setAccessibilityLabel("\(title) menu")
        disclosure?.toolTip = "\(title) menu"
        widthConstraint.constant = max(disclosure == nil ? 25 : 48, ceil(caption.intrinsicContentSize.width) + 4)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let center = bounds.midX
        caption.frame = NSRect(x: 0, y: 27, width: bounds.width, height: 15)
        let iconCenter = center - (disclosure == nil ? 0 : 10.5)
        let side: CGFloat
        switch source.itemIdentifier {
        case .openIn: side = 20
        case .workspaces, .branch: side = 15
        default: side = 17
        }
        icon.frame = NSRect(x: round(iconCenter - side / 2), y: round(14 - side / 2), width: side, height: side)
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
