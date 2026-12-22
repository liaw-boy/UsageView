import Foundation
import XCTest
@testable import QuotaBarCore

final class GlobalShortcutTests: XCTestCase {
    private typealias S = GlobalShortcut

    func testNeedsAModifierThatIsNotShift() {
        XCTAssertNil(S(keyCode: 32, modifiers: 0, key: "u"))
        XCTAssertNil(S(keyCode: 32, modifiers: S.shift, key: "U"))
        XCTAssertNil(S(keyCode: 32, modifiers: S.command, key: "\u{1}"), "no visible name")
        XCTAssertNil(S(keyCode: 999, modifiers: S.command, key: "u"))
        XCTAssertEqual(S(keyCode: 32, modifiers: S.command | S.shift | S.option | S.control, key: "u")?.displayText, "⌃⌥⇧⌘U")
        XCTAssertEqual(S(keyCode: 49, modifiers: S.option, key: " ")?.displayText, "⌥Space")
    }

    @MainActor
    func testIsStoredRemovedAndIgnoredWhenDamaged() throws {
        let suite = "shortcut-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        XCTAssertNil(settings.panelShortcut)
        let shortcut = S(keyCode: 32, modifiers: S.command | S.option, key: "u")
        settings.panelShortcut = shortcut
        XCTAssertEqual(SettingsStore(defaults: defaults).panelShortcut, shortcut)
        settings.panelShortcut = nil
        XCTAssertNil(SettingsStore(defaults: defaults).panelShortcut)
        defaults.set(Data(#"{"keyCode":32,"modifiers":0,"key":"U"}"#.utf8), forKey: "panelShortcut")
        XCTAssertNil(SettingsStore(defaults: defaults).panelShortcut, "would swallow plain typing")
    }
}
