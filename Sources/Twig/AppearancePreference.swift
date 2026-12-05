import AppKit

@MainActor
final class AppearancePreference: NSObject, NSMenuItemValidation {
    enum Mode: String, CaseIterable {
        case system, light, dark

        var title: String {
            switch self {
            case .system: "Follow System"
            case .light: "Light"
            case .dark: "Dark"
            }
        }

        var appearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    static let shared = AppearancePreference(defaults: .standard)
    private let defaults: UserDefaults
    private let key = "TwigAppearance"

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    var mode: Mode {
        defaults.string(forKey: key).flatMap(Mode.init(rawValue:)) ?? .system
    }

    func restore() {
        NSApp.appearance = mode.appearance
    }

    func populate(_ menu: NSMenu) {
        for choice in Mode.allCases {
            let item = menu.addItem(withTitle: choice.title, action: #selector(selectMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.rawValue
            item.state = choice == mode ? .on : .off
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.state = menuItem.representedObject as? String == mode.rawValue ? .on : .off
        return true
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String, let choice = Mode(rawValue: rawValue) else { return }
        defaults.set(rawValue, forKey: key)
        NSApp.appearance = choice.appearance
        for item in sender.menu?.items ?? [] {
            item.state = item === sender ? .on : .off
        }
    }
}
