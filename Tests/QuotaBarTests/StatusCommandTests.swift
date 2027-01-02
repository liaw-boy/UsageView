import Foundation
import XCTest
@testable import QuotaBarCore

final class StatusCommandTests: XCTestCase {
    override class func setUp() { AppLanguage.isEnglish = false } // the expected texts are the Chinese ones

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func cache() throws -> Data {
        try JSONEncoder().encode([
            ProviderSnapshot(provider: .codex, lines: [
                MetricLine(id: "5h", label: "5H", kind: .session, usedPercent: 62, resetsAt: now.addingTimeInterval(-60)),
            ], fetchedAt: now.addingTimeInterval(-7200)),
            ProviderSnapshot(provider: .claude, lines: [
                MetricLine(id: "5h", label: "5H", kind: .session, usedPercent: 28.126, resetsAt: now.addingTimeInterval(3 * 3600 + 18 * 60)),
                MetricLine(id: "7d-x", label: "7D \u{1B}[31mX", kind: .weekly, usedPercent: 0, resetsAt: nil),
            ], fetchedAt: now, planName: "Max 5x",
               localSpend: LocalSpendSummary(todayCostUSD: 1.5, todayTokens: 10, monthCostUSD: 20, monthTokens: 100,
                                             hourlyAnchorDay: "2020-01-01")),
        ])
    }

    func testTextShowsTrackedProvidersInOrder() throws {
        let out = StatusCommand.status(cache: try cache(), tracked: [.claude, .codex], json: false, now: now)
        XCTAssertEqual(out.exitCode, 0)
        XCTAssertEqual(out.text, """
        Claude (Max 5x)  剛剛更新
          5H        已用  28%  3h 18m 後重置
          7D [31mX  已用   0%
          本機花費（API 等效）近 30 天 $20.00

        Codex  2h 0m 前更新
          5H  已用  62%  已重置，等待 App 更新
        """)
        XCTAssertFalse(StatusCommand.status(cache: try cache(), tracked: [.codex], json: false, now: now).text.contains("Claude"))
    }

    func testJSONIsStable() throws {
        let out = StatusCommand.status(cache: try cache(), tracked: [.claude, .codex], json: true, now: now)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(out.text.utf8)) as? [String: [[String: Any]]])
        let claude = try XCTUnwrap(root["providers"]?.first)
        XCTAssertEqual(claude["id"] as? String, "claude")
        XCTAssertEqual(claude["updatedAt"] as? String, "2027-01-15T08:00:00Z")
        let window = try XCTUnwrap((claude["windows"] as? [[String: Any]])?.first)
        XCTAssertEqual(window["usedPercent"] as? Double, 28.13)
        XCTAssertEqual(window["isOutdated"] as? Bool, false)
        XCTAssertEqual((claude["spend"] as? [String: Double])?["monthUSD"], 20)
        let codex = try XCTUnwrap((root["providers"]?.last?["windows"] as? [[String: Any]])?.first)
        XCTAssertEqual(codex["isOutdated"] as? Bool, true)
    }

    func testUnstartedWindowsSlidingWindowsAndTodaysSpend() throws {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let past = now.addingTimeInterval(-3600)
        let cache = try JSONEncoder().encode([
            ProviderSnapshot(provider: .antigravity, lines: [
                MetricLine(id: "g", label: "G", kind: .session, pool: "gemini", usedPercent: 0, resetsAt: past),
            ], fetchedAt: now),
            ProviderSnapshot(provider: .opencode, lines: [
                MetricLine(id: "5h", label: "5H", kind: .session, usedPercent: 40, resetsAt: past),
            ], fetchedAt: now, localSpend: LocalSpendSummary(todayCostUSD: 1.5, todayTokens: 1, monthCostUSD: 2, monthTokens: 2,
                                                             hourlyAnchorDay: day.string(from: now))),
        ])
        XCTAssertEqual(StatusCommand.status(cache: cache, tracked: [.antigravity, .opencode], json: false, now: now).text, """
        Antigravity  剛剛更新
          G  已用   0%  可用

        OpenCode  剛剛更新
          5H  已用  40%  已重置，等待 App 更新
          本機花費（API 等效）今日 $1.50，近 30 天 $2.00
        """)
    }

    func testMissingOrDamagedCacheFails() {
        for cache in [nil, Data("{".utf8)] {
            XCTAssertEqual(StatusCommand.status(cache: cache, tracked: [.claude], json: false).exitCode, 1)
            XCTAssertTrue(StatusCommand.status(cache: cache, tracked: [.claude], json: true).text.contains("\"providers\""))
        }
    }

    @MainActor
    func testOnlyKnownCommandsStopTheAppFromStarting() {
        let before = AppLanguage.isEnglish
        defer { AppLanguage.isEnglish = before }
        let defaults = MemoryDefaults()
        XCTAssertNil(StatusCommand.run([]))
        XCTAssertNil(StatusCommand.run(["-NSDocumentRevisionsDebugMode", "YES"]))
        for typo in [["status", "--jsn"], ["stauts"], ["--json"], ["--status"], ["version"]] {
            XCTAssertEqual(StatusCommand.run(typo, defaults: defaults)?.exitCode, 64, "\(typo)")
        }
        XCTAssertEqual(StatusCommand.run(["--help"], defaults: defaults)?.exitCode, 0)
    }

    @MainActor
    func testHelpAndMistakesAreInTheChosenLanguage() {
        let before = AppLanguage.isEnglish
        defer { AppLanguage.isEnglish = before }
        let defaults = MemoryDefaults()
        for (language, word) in [(AppLanguage.english, "Usage:"), (.chinese, "用法：")] {
            defaults.set(language.rawValue, forKey: AppLanguage.settingKey)
            for args in [["help"], ["stauts"]] {
                XCTAssertEqual(StatusCommand.run(args, defaults: defaults)?.text.hasPrefix(word), true, "\(language) \(args)")
            }
        }
    }
}
