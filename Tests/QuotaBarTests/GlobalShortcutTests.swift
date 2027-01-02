import Foundation
import XCTest
@testable import QuotaBarCore

final class GlobalShortcutTests: XCTestCase {
    private typealias S = GlobalShortcut

    func testNeedsAModifierThatIsNotShift() {
        XCTAssertNil(S(keyCode: 32, modifiers: 0, key: "u"))
        XCTAssertNil(S(keyCode: 32, modifiers: S.shift, key: "U"))
        XCTAssertNil(S(keyCode: 127, modifiers: S.command, key: "\u{1}"), "no visible name")
        XCTAssertNil(S(keyCode: 999, modifiers: S.command, key: "u"))
        XCTAssertEqual(S(keyCode: 32, modifiers: S.command | S.shift | S.option | S.control, key: "u")?.displayText, "⌃⌥⇧⌘U")
        XCTAssertEqual(S(keyCode: 49, modifiers: S.option, key: " ")?.displayText, "⌥Space")
    }

    /// Zhuyin types "ㄇ" on the A key; the name stays the English letter, also for shortcuts stored before this rule.
    func testNameIsTheEnglishLetterUnderAnyInputMethod() throws {
        let recorded = try XCTUnwrap(S(keyCode: 0, modifiers: S.control, key: "ㄇ"))
        XCTAssertEqual(recorded, S(keyCode: 0, modifiers: S.control, key: "a"))
        XCTAssertTrue(recorded.key.allSatisfy { $0.isASCII && $0.isLetter }, recorded.key)
        let stored = Data(#"{"keyCode":0,"modifiers":4096,"key":"ㄇ"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(S.self, from: stored), recorded)
    }

    @MainActor
    func testIsStoredRemovedAndIgnoredWhenDamaged() throws {
        let defaults = MemoryDefaults()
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
