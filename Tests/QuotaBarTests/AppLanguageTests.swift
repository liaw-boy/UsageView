import XCTest
@testable import QuotaBarCore

final class AppLanguageTests: XCTestCase {
    func testSystemLanguageDecidesUntilTheUserChooses() {
        XCTAssertFalse(AppLanguage.system.isEnglish(preferred: ["zh-Hant-TW", "en-US"]))
        XCTAssertFalse(AppLanguage.system.isEnglish(preferred: ["zh-Hans-CN"]))
        XCTAssertTrue(AppLanguage.system.isEnglish(preferred: ["en-US", "zh-Hant-TW"]))
        XCTAssertTrue(AppLanguage.system.isEnglish(preferred: ["ja-JP"]))
        XCTAssertTrue(AppLanguage.system.isEnglish(preferred: []))
        XCTAssertFalse(AppLanguage.chinese.isEnglish(preferred: ["en-US"]))
        XCTAssertTrue(AppLanguage.english.isEnglish(preferred: ["zh-Hant-TW"]))
    }

    @MainActor
    func testChoiceTakesEffectAtOnceAndIsRemembered() {
        let before = AppLanguage.isEnglish
        defer { AppLanguage.isEnglish = before }
        let defaults = MemoryDefaults()
        let settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.language, .system)
        XCTAssertEqual(AppLanguage.isEnglish, before, "reading the settings changes nothing")
        settings.language = .english
        XCTAssertEqual(QuotaText.sample, "Settings")
        XCTAssertEqual(ClaudeMapper.expiredTokenMessage, "Token expired. Run claude once to renew it.")
        settings.language = .chinese
        XCTAssertEqual(QuotaText.sample, "設定")
        XCTAssertEqual(ClaudeMapper.expiredTokenMessage, "Token 已過期，執行一次 claude 即可自動更新")
        XCTAssertEqual(SettingsStore(defaults: defaults).language, .chinese)
    }

    /// Errors, the update status and cached amounts were made before the switch and must follow it.
    func testKeptTextsFollowTheLanguage() throws {
        let before = AppLanguage.isEnglish
        defer { AppLanguage.isEnglish = before }
        AppLanguage.isEnglish = false
        var state = ProviderState()
        state.failure = Bilingual(ProviderError.unauthorized(Bilingual(ClaudeMapper.expiredTokenMessage)).localizedDescription)
        let extra = CodexMapper.formatCredits(["credits": ["balance": 320.0]])
        let cached = try JSONEncoder().encode(ProviderSnapshot(provider: .codex, lines: [], extraUsageText: extra))
        let status = UpdateService.Status.failed(Bilingual(UpdateService.failureMessage(for: .signatureInvalid)))
        XCTAssertEqual(state.error, "Token 已過期，執行一次 claude 即可自動更新")
        AppLanguage.isEnglish = true
        XCTAssertEqual(state.error, "Token expired. Run claude once to renew it.")
        XCTAssertEqual(try JSONDecoder().decode(ProviderSnapshot.self, from: cached).extraUsageText?.text, "Credits $12.80 · 320 left")
        guard case .failed(let message) = status else { return XCTFail() }
        XCTAssertEqual(message.text, "The update's signature is not valid, so it was not installed")
    }

    func testTheClockStaysAsTheMacHasItInBothLanguages() {
        let before = AppLanguage.isEnglish
        defer { AppLanguage.isEnglish = before }
        for english in [false, true] {
            AppLanguage.isEnglish = english
            XCTAssertEqual(AppLanguage.locale.hourCycle, Locale.current.hourCycle)
            XCTAssertEqual(AppLanguage.locale(clock: .zeroToTwentyThree).hourCycle, .zeroToTwentyThree)
            XCTAssertEqual(AppLanguage.locale(clock: .oneToTwelve).hourCycle, .oneToTwelve)
        }
    }

    /// An update must not throw away the numbers the last version saved.
    func testACacheFromBeforeTheEnglishInterfaceIsStillRead() throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(
            ProviderSnapshot(provider: .codex, lines: [], extraUsageText: "new"))) as? [String: Any])
        XCTAssertNotNil(json["extraUsageText"] as? [String: String])
        json["extraUsageText"] = "點數餘額 $12.80 · 320 點"
        let old = try JSONDecoder().decode(ProviderSnapshot.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(old.extraUsageText?.text, "點數餘額 $12.80 · 320 點")
    }

    /// A saved OpenCode plan name follows the language, also one saved by a version that kept a single language.
    func testASavedPlanNameFollowsTheLanguage() throws {
        let before = AppLanguage.isEnglish
        defer { AppLanguage.isEnglish = before }
        for mode in OpenCodeQuotaMode.allCases {
            AppLanguage.isEnglish = false
            let chinese = OpenCodeMapper.planName(mode)
            AppLanguage.isEnglish = true
            let english = OpenCodeMapper.planName(mode)
            XCTAssertNotEqual(chinese, english)
            for saved in [chinese, english] {
                let data = try JSONEncoder().encode(ProviderSnapshot(provider: .opencode, lines: [], planName: saved))
                let snapshot = try JSONDecoder().decode(ProviderSnapshot.self, from: data)
                AppLanguage.isEnglish = true
                XCTAssertEqual(snapshot.planTitle, english)
                AppLanguage.isEnglish = false
                XCTAssertEqual(snapshot.planTitle, chinese)
            }
        }
        XCTAssertEqual(ProviderSnapshot(provider: .claude, lines: [], planName: "Max 20x").planTitle, "Max 20x")
        XCTAssertNil(ProviderSnapshot(provider: .opencode, lines: []).planTitle)
    }

    func testTimesFollowTheClockOfTheMac() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let evening = Date(timeIntervalSince1970: 21 * 3600 + 35 * 60)
        func text(_ locale: String) -> String {
            clockText(evening, calendar: calendar, locale: Locale(identifier: locale)).replacingOccurrences(of: "\u{202F}", with: " ")
        }
        XCTAssertEqual(text("en_US@hours=h23"), "21:35")
        XCTAssertEqual(text("en_US@hours=h12"), "9:35 PM")
        XCTAssertEqual(text("zh_TW@hours=h12"), "晚上9:35")
    }

    /// Every Chinese text in the app has its English next to it: L("中文", "English").
    /// A line that must stay Chinese says so with a comment: // untranslated
    func testEveryChineseTextHasAnEnglishOne() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 20)
        for file in files where file.lastPathComponent != "ClaudeStatusLineBridge.swift" { // a comment in an installed script
            for line in Self.untranslated(in: try String(contentsOf: file, encoding: .utf8)) {
                XCTFail("\(file.lastPathComponent):\(line) has Chinese text without English")
            }
        }
    }

    func testTheScanFindsWhatItShould() {
        XCTAssertEqual(Self.untranslated(in: #"Text("設定")"#), [1])
        XCTAssertEqual(Self.untranslated(in: "// \"設定\"\nText(L(\"設定\", \"設定\"))"), [2], "the English is Chinese")
        XCTAssertEqual(Self.untranslated(in: #"Text("\(a ? "已用" : b) %")"#), [1], "inside an interpolation")
        XCTAssertEqual(Self.untranslated(in: "let s = \"\"\"\n\"用量\"\n\"\"\""), [1])
        XCTAssertEqual(Self.untranslated(in: #"Text(L("設定（\(n)）", "Settings (\(n))") + "\(L("是", "yes")) ok")"#), [])
        XCTAssertEqual(Self.untranslated(in: #"L("約 \(a ? "剛剛" : b)", "About \(a ? "now" : b)")"#), [], "part of a translated text")
        XCTAssertEqual(Self.untranslated(in: #"L("約 \(b)", "About \(a ? "剛剛" : b)")"#), [1], "part of the English")
        XCTAssertEqual(Self.untranslated(in: "let s = L(\"\"\"\n  用量\n  \"\"\", \"\"\"\n  Usage\n  \"\"\")"), [])
        XCTAssertEqual(Self.untranslated(in: "case \"專案\" // untranslated"), [])
    }

    /// Lines of the string literals with Chinese characters that are not the first argument of `L`.
    private static func untranslated(in source: String) -> [Int] {
        let c = Array(source)
        var found: [Int] = []
        func has(_ text: String, at i: Int) -> Bool { c[i...].starts(with: text) }

        /// Reads code up to the closing parenthesis of an interpolation, or to the end.
        func code(_ start: Int, translated: Bool) -> Int {
            var i = start, depth = 1
            while i < c.count {
                if has("//", at: i) { while i < c.count, c[i] != "\n" { i += 1 }; continue }
                if has("#\"", at: i) { i += 2; while i < c.count, !has("\"#", at: i) { i += 1 }; i += 2; continue }
                if c[i] == "\"" { i = literal(i, translated: translated); continue }
                if c[i] == "(" { depth += 1 }
                if c[i] == ")" { depth -= 1; if depth == 0, start > 0 { return i + 1 } }
                i += 1
            }
            return i
        }
        func literal(_ start: Int, translated outer: Bool) -> Int {
            let translated = outer || (start >= 2 && c[start - 2] == "L" && c[start - 1] == "(")
            let quote = has("\"\"\"", at: start) ? "\"\"\"" : "\""
            var i = start + quote.count, chinese = false
            while i < c.count, !has(quote, at: i) {
                if has("\\(", at: i) { i = code(i + 2, translated: translated); continue }
                if c[i] == "\\" { i += 2; continue }
                chinese = chinese || c[i].unicodeScalars.contains {
                    (0x3000...0x303F).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value)
                }
                i += 1
            }
            let line = c[..<start].split(separator: "\n", omittingEmptySubsequences: false)
            let rest = String(c[start...].prefix { $0 != "\n" })
            if chinese, !translated, !rest.contains("// untranslated") {
                found.append(line.count)
            }
            return i + quote.count
        }
        _ = code(0, translated: false)
        return found.sorted()
    }
}

private enum QuotaText {
    static var sample: String { L("設定", "Settings") }
}
