import AppKit
import XCTest
@testable import Twig

@MainActor final class AppearancePreferenceTests: XCTestCase {
    func testMenuChangesExistingAndNewWindowsAndRestoresPreference() throws {
        let app = NSApplication.shared
        let previousAppearance = app.appearance
        defer { app.appearance = previousAppearance }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preference = AppearancePreference(defaults: defaults)
        let menu = NSMenu()
        preference.populate(menu)
        XCTAssertEqual(preference.mode, .system)
        let existing = NSWindow()
        for (mode, expected) in [(AppearancePreference.Mode.light, NSAppearance.Name.aqua), (.dark, .darkAqua)] {
            let item = try XCTUnwrap(menu.item(withTitle: mode.title))
            menu.performActionForItem(at: menu.index(of: item))
            XCTAssertEqual(menu.items.filter { $0.state == .on }, [item])
            XCTAssertEqual(existing.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), expected)
            XCTAssertEqual(NSWindow().effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), expected)

            let restored = AppearancePreference(defaults: defaults)
            app.appearance = nil
            restored.restore()
            XCTAssertEqual(app.appearance?.name, expected)
        }
        let system = try XCTUnwrap(menu.item(withTitle: AppearancePreference.Mode.system.title))
        menu.performActionForItem(at: menu.index(of: system))
        XCTAssertNil(app.appearance)
        XCTAssertEqual(AppearancePreference(defaults: defaults).mode, .system)
        XCTAssertEqual(menu.items.filter { $0.state == .on }, [system])
    }
}
