import Foundation
import XCTest
@testable import QuotaBarCore

final class QuotaAlertTests: XCTestCase {
    override class func setUp() { AppLanguage.isEnglish = false } // the expected texts are the Chinese ones

    private let now = Date(timeIntervalSince1970: 1_907_335_800)

    /// A 5-hour meter `elapsed` hours into its window.
    private func line(_ used: Double, elapsed: Double) -> MetricLine {
        MetricLine(id: "5h", label: "5 小時", kind: .session, usedPercent: used,
                   resetsAt: now.addingTimeInterval((5 - elapsed) * 3600))
    }

    func testAlertsOnlyWhenWorthInterrupting() {
        XCTAssertNil(line(40, elapsed: 1.5).alert(now: now), "less than half used")
        XCTAssertNil(line(60, elapsed: 0.5).alert(now: now), "early burst")
        XCTAssertNil(line(60, elapsed: 3.2).alert(now: now), "lasts until the reset")
        XCTAssertNil(line(60, elapsed: 2.9).alert(now: now), "runs out only minutes early")
        XCTAssertEqual(line(60, elapsed: 1.5).alert(now: now), .runningOutEarly(seconds: 3600))
        XCTAssertEqual(line(80, elapsed: 1.5).alert(now: now), .nearLimit(80), "one alert, not two")
        XCTAssertEqual(line(100, elapsed: 4).alert(now: now), .nearLimit(95))
        XCTAssertNil(line(90, elapsed: 5).alert(now: now), "window already reset")
        XCTAssertNil(MetricLine(id: "5h", label: "", kind: .session, usedPercent: 70, resetsAt: nil).alert(now: now))
    }

    func testEachAlertIsSentOncePerWindowEvenAfterRestart() {
        var log = QuotaAlertLog()
        let l = line(85, elapsed: 2)
        XCTAssertTrue(log.claim(.nearLimit(80), provider: .claude, line: l, now: now))
        XCTAssertFalse(log.claim(.nearLimit(80), provider: .claude, line: l, now: now))
        XCTAssertTrue(log.claim(.nearLimit(95), provider: .claude, line: l, now: now))
        XCTAssertTrue(log.claim(.nearLimit(80), provider: .codex, line: l, now: now))

        var restarted = QuotaAlertLog(sent: log.sent)
        let drifted = line(85, elapsed: 2 - 5.0 / 3600)
        XCTAssertFalse(restarted.claim(.nearLimit(80), provider: .claude, line: drifted, now: now), "reset time drifts by seconds")
        let later = now.addingTimeInterval(4 * 3600)
        let next = MetricLine(id: "5h", label: "", kind: .session, usedPercent: 85, resetsAt: later.addingTimeInterval(3600))
        XCTAssertTrue(restarted.claim(.nearLimit(80), provider: .claude, line: next, now: later), "next window")
    }

    func testDriftAroundTheResetMomentIsStillTheSameWindow() {
        var log = QuotaAlertLog()
        XCTAssertTrue(log.claim(.nearLimit(80), provider: .codex, line: line(85, elapsed: 2), now: now))
        let reset = now.addingTimeInterval(3 * 3600)
        let late = MetricLine(id: "5h", label: "", kind: .session, usedPercent: 85, resetsAt: reset.addingTimeInterval(5))
        XCTAssertFalse(log.claim(.nearLimit(80), provider: .codex, line: late, now: reset.addingTimeInterval(2)))
    }

    func testSlidingOpenCodeWindowDoesNotRepeatOnEveryExpiredRecord() {
        var log = QuotaAlertLog()
        func sliding(_ minutes: Double) -> MetricLine {
            MetricLine(id: "7d", label: "", kind: .weekly, usedPercent: 85, resetsAt: now.addingTimeInterval(minutes * 60))
        }
        XCTAssertTrue(log.claim(.nearLimit(80), provider: .opencode, line: sliding(3), now: now))
        for step in 1...20 {
            let t = Double(step) * 15
            XCTAssertFalse(log.claim(.nearLimit(80), provider: .opencode, line: sliding(t + 14), now: now.addingTimeInterval(t * 60)))
        }
    }

    func testAlertWithoutResetTimeWaitsOnePeriod() {
        var log = QuotaAlertLog()
        let l = MetricLine(id: "5h", label: "", kind: .session, usedPercent: 85, resetsAt: nil)
        XCTAssertTrue(log.claim(.nearLimit(80), provider: .claude, line: l, now: now))
        XCTAssertFalse(log.claim(.nearLimit(80), provider: .claude, line: l, now: now.addingTimeInterval(3600)))
        XCTAssertTrue(log.claim(.nearLimit(80), provider: .claude, line: l, now: now.addingTimeInterval(6 * 3600)))
    }

    func testUnusedWeeklyReminder() {
        func snapshot(_ provider: ProviderID = .claude, used: Double = 30, hoursLeft: Double = 20, ageMinutes: Double = 5) -> ProviderSnapshot {
            ProviderSnapshot(provider: provider, lines: [
                MetricLine(id: "5h", label: "", kind: .session, usedPercent: 5, resetsAt: now.addingTimeInterval(3600)),
                MetricLine(id: "7d", label: "", kind: .weekly, usedPercent: used, resetsAt: now.addingTimeInterval(hoursLeft * 3600)),
            ], fetchedAt: now.addingTimeInterval(-ageMinutes * 60))
        }
        let hit = snapshot().unusedWeekly(now: now)
        XCTAssertEqual(hit?.line.id, "7d")
        XCTAssertEqual(hit?.alert, .weeklyUnused(seconds: 20 * 3600))
        XCTAssertNil(snapshot(used: 51).unusedWeekly(now: now), "mostly used")
        XCTAssertNil(snapshot(hoursLeft: 25).unusedWeekly(now: now), "too early")
        XCTAssertNil(snapshot(hoursLeft: -1).unusedWeekly(now: now), "already reset")
        XCTAssertNil(snapshot(ageMinutes: 61).unusedWeekly(now: now), "stale reading")
        XCTAssertNil(snapshot(.opencode).unusedWeekly(now: now), "sliding window")
    }

    func testUnusedWeeklyReminderIsSentOnceEvenWhenTheMainLineChanges() {
        var log = QuotaAlertLog()
        func weekly(_ id: String, _ hours: Double) -> MetricLine {
            MetricLine(id: id, label: "", kind: .weekly, usedPercent: 30, resetsAt: now.addingTimeInterval(hours * 3600))
        }
        XCTAssertTrue(log.claim(.weeklyUnused(seconds: 1), provider: .claude, line: weekly("seven_day", 20), now: now))
        XCTAssertFalse(log.claim(.weeklyUnused(seconds: 1), provider: .claude, line: weekly("seven_day_sonnet", 23), now: now))
        XCTAssertTrue(log.claim(.weeklyUnused(seconds: 1), provider: .claude, line: weekly("seven_day", 20 + 168), now: now))
    }

    func testFallingBackBelow95DoesNotAnnounce80() {
        var log = QuotaAlertLog()
        XCTAssertTrue(log.claim(.nearLimit(95), provider: .codex, line: line(96, elapsed: 2), now: now))
        XCTAssertFalse(log.claim(.nearLimit(80), provider: .codex, line: line(94, elapsed: 2), now: now))
    }

    func testOneRefillPerWindowHoweverItIsNoticed() {
        var log = QuotaAlertLog()
        let old = MetricLine(id: "5h", label: "", kind: .session, usedPercent: 60, resetsAt: now.addingTimeInterval(-10))
        let fresh = MetricLine(id: "5h", label: "", kind: .session, usedPercent: 2, resetsAt: now.addingTimeInterval(5 * 3600))
        XCTAssertTrue(old.isElapsed(provider: .claude, now: now))
        XCTAssertTrue(log.claim(.refilled, provider: .claude, line: old, now: now), "the timer saw the reset time pass")
        XCTAssertTrue(old.refilled(by: fresh, provider: .claude, now: now))
        XCTAssertFalse(log.claim(.refilled, provider: .claude, line: old, now: now), "then the new reading arrived")
        XCTAssertFalse(fresh.isElapsed(provider: .claude, now: now))
    }

    func testSlidingWindowExpiryIsNotARefill() {
        let old = MetricLine(id: "5h", label: "", kind: .session, usedPercent: 60, resetsAt: now.addingTimeInterval(-10))
        let next = MetricLine(id: "5h", label: "", kind: .session, usedPercent: 58, resetsAt: now.addingTimeInterval(60))
        XCTAssertFalse(old.isElapsed(provider: .opencode, now: now))
        XCTAssertFalse(old.refilled(by: next, provider: .opencode, now: now))
    }
}
