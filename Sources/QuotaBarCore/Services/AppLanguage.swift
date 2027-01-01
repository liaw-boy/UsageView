import Foundation
import os

/// The language of the interface. Every visible string is written in both languages where it is used: `L("設定", "Settings")`.
public enum AppLanguage: String, CaseIterable, Sendable {
    case system, chinese, english

    public static let settingKey = "language"

    /// The language names are not translated, so that anyone can find their own.
    public var title: String {
        switch self {
        case .system: L("跟隨系統", "System")
        case .chinese: "中文" // untranslated
        case .english: "English"
        }
    }

    /// Chinese for a Mac set to any kind of Chinese, English for every other language.
    func isEnglish(preferred: [String] = Locale.preferredLanguages) -> Bool {
        switch self {
        case .system: !(preferred.first ?? "").hasPrefix("zh")
        case .chinese: false
        case .english: true
        }
    }

    // Read from background work too, hence the lock.
    private static let state = OSAllocatedUnfairLock(
        initialState: (AppLanguage(rawValue: UserDefaults.standard.string(forKey: settingKey) ?? "") ?? .system).isEnglish())

    public static var isEnglish: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }

    /// For dates and charts, which follow the interface and not the region of the Mac.
    public static var locale: Locale { Locale(identifier: isEnglish ? "en_US" : "zh_TW") }
}

/// The string in the language of the interface.
public func L(_ chinese: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
    AppLanguage.isEnglish ? english() : chinese()
}
