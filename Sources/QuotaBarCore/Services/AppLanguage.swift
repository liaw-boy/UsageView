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

    /// Lets `Bilingual` read a text in both languages without changing the interface.
    @TaskLocal fileprivate static var reading: Bool?

    public static var isEnglish: Bool {
        get { reading ?? state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }

    /// For dates and charts: the words follow the interface, the 12- or 24-hour clock stays as the Mac has it.
    public static var locale: Locale { locale(clock: Locale.current.hourCycle) }

    static func locale(clock: Locale.HourCycle) -> Locale {
        var parts = Locale.Components(identifier: isEnglish ? "en_US" : "zh_TW")
        parts.hourCycle = clock
        return Locale(components: parts)
    }
}

/// A time such as "21:35" or "9:35 PM", in the words of the interface and with the Mac's own clock.
/// `template` takes date fields too ("MMddjmm"); their order follows the language.
public func clockText(_ date: Date, _ template: String = "jmm", calendar: Calendar = .current, locale: Locale = AppLanguage.locale) -> String {
    let f = DateFormatter()
    f.locale = locale
    f.calendar = calendar
    f.timeZone = calendar.timeZone
    f.setLocalizedDateFormatFromTemplate(template)
    return f.string(from: date)
}

/// The string in the language of the interface.
public func L(_ chinese: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
    AppLanguage.isEnglish ? english() : chinese()
}

/// A text that is kept after it was made (an error, a status, a cached amount), so a change of language reaches it too:
/// `Bilingual(L("中文", "English"))`.
public struct Bilingual: Codable, Equatable, Sendable, ExpressibleByStringLiteral {
    private let chinese: String
    private let english: String

    private init(chinese: String, english: String) {
        self.chinese = chinese
        self.english = english
    }

    public init(_ text: @autoclosure () -> String) {
        self.init(chinese: AppLanguage.$reading.withValue(false) { text() },
                  english: AppLanguage.$reading.withValue(true) { text() })
    }

    public init(stringLiteral text: String) { self.init(text) }

    /// Older caches hold a plain text.
    public init(from decoder: Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) { self.init(text); return }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(chinese: try c.decode(String.self, forKey: .chinese), english: try c.decode(String.self, forKey: .english))
    }

    public var text: String { AppLanguage.isEnglish ? english : chinese }

    func holds(_ text: String) -> Bool { text == chinese || text == english }
}
