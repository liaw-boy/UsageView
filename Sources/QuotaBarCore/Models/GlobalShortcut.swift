import Carbon
import Foundation

/// A system-wide key combination. Modifiers use Carbon's bit mask, the form `RegisterEventHotKey` takes.
public struct GlobalShortcut: Codable, Equatable, Sendable {
    public static let command: UInt32 = 1 << 8
    public static let shift: UInt32 = 1 << 9
    public static let option: UInt32 = 1 << 11
    public static let control: UInt32 = 1 << 12

    public let keyCode: UInt32
    public let modifiers: UInt32
    /// The key's name as shown to the user, e.g. "U" or "Space".
    public let key: String

    /// `key` is what the current input source typed, used only when the English layout has no name for the key.
    /// nil without Command, Option or Control: such a shortcut would swallow ordinary typing in every app.
    public init?(keyCode: UInt32, modifiers: UInt32, key: String) {
        let known = modifiers & (Self.command | Self.shift | Self.option | Self.control)
        let name = Self.specialKeys[keyCode] ?? Self.englishName(keyCode) ?? key.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)).uppercased()
        guard keyCode <= 127, known & ~Self.shift != 0, (1...6).contains(name.count) else { return nil }
        self.keyCode = keyCode
        self.modifiers = known
        self.key = name
    }

    /// Settings can be edited or damaged from outside, so stored values pass the same checks.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let valid = Self(keyCode: try c.decode(UInt32.self, forKey: .keyCode),
                               modifiers: try c.decode(UInt32.self, forKey: .modifiers),
                               key: try c.decode(String.self, forKey: .key))
        else { throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "invalid shortcut")) }
        self = valid
    }

    public var displayText: String {
        [(Self.control, "⌃"), (Self.option, "⌥"), (Self.shift, "⇧"), (Self.command, "⌘")]
            .filter { modifiers & $0.0 != 0 }.map(\.1).joined() + key
    }

    /// The letter on the English layout, so the name is "A" and not "ㄇ" while an input method such as Zhuyin is on.
    private static func englishName(_ keyCode: UInt32) -> String? {
        // The input source calls abort the app off the main thread.
        guard keyCode <= 127, Thread.isMainThread,
              let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let data = withExtendedLifetime(source, {
                  TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
                      .map { Unmanaged<CFData>.fromOpaque($0).takeUnretainedValue() as Data }
              }) else { return nil }
        var deadKeys: UInt32 = 0, length = 0, chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { layout in
            UCKeyTranslate(layout.bindMemory(to: UCKeyboardLayout.self).baseAddress!, UInt16(keyCode), UInt16(kUCKeyActionDisplay),
                           0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, chars.count, &length, &chars)
        }
        let name = String(utf16CodeUnits: chars, count: length).trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        return status == noErr && !name.isEmpty ? name.uppercased() : nil
    }

    /// Keys whose typed character is invisible or a private-use code.
    private static let specialKeys: [UInt32: String] = [
        36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Esc", 76: "Enter", 117: "Del",
        115: "Home", 119: "End", 116: "PgUp", 121: "PgDn", 123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9",
        109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17",
        79: "F18", 80: "F19", 90: "F20",
    ]
}
