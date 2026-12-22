import Foundation
import XCTest
@testable import QuotaBarCore

final class QuotaAlertTests: XCTestCase {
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
}
