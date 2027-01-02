import XCTest
@testable import QuotaBarCore

/// The advice on a card is one verdict from both quotas.
final class HeadlinePaceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// A window with half of its time gone, unless `left` says otherwise.
    private func line(_ kind: WindowKind, _ used: Double, left: Double = 0.5, pool: String? = nil) -> MetricLine {
        let period: Double = kind == .session ? 5 * 3600 : 7 * 86400
        return MetricLine(id: "\(kind)\(pool ?? "")", label: "", kind: kind, pool: pool, usedPercent: used, resetsAt: now.addingTimeInterval(period * left))
    }

    private func headline(_ lines: [MetricLine], _ provider: ProviderID = .claude) -> Pace? {
        ProviderSnapshot(provider: provider, lines: lines).headlinePace(now: now)
    }

    /// With half of the time gone: 10% is useFaster, 50% comfortable, 60% slowDown, 75% conserve.
    func testBothQuotasMakeOneVerdict() {
        for (one, other, verdict) in [(10.0, 10.0, Pace.useFaster), (10, 50, .comfortable), (50, 50, .comfortable), (10, 60, .slowDown),
                                      (50, 60, .slowDown), (10, 75, .slowDown), (50, 75, .slowDown), (60, 75, .conserve), (75, 75, .conserve)] {
            XCTAssertEqual(headline([line(.session, one), line(.weekly, other)]), verdict, "5H \(one), 7D \(other)")
            XCTAssertEqual(headline([line(.session, other), line(.weekly, one)]), verdict, "5H \(other), 7D \(one)")
        }
    }

    func testAQuotaThatIsNearlyUsedUpIsNotBalancedAway() {
        for (used, verdict) in [(81.0, Pace.slowDown), (82, .conserve), (92, .almostGone), (100, .almostGone)] {
            XCTAssertEqual(headline([line(.session, used), line(.weekly, 10)]), verdict, "5H \(used)")
            XCTAssertEqual(headline([line(.session, 10), line(.weekly, used)]), verdict, "7D \(used)")
        }
    }

    func testAMissingOrEndedWindowLeavesItToTheOther() {
        XCTAssertNil(headline([]))
        XCTAssertEqual(headline([line(.weekly, 60)]), .slowDown)
        XCTAssertEqual(headline([line(.session, 0), line(.weekly, 60)]), .slowDown)
        XCTAssertEqual(headline([line(.session, 99, left: -0.1), line(.weekly, 50)]), .comfortable)
        XCTAssertEqual(headline([line(.session, 99, left: -0.1), line(.session, 10), line(.weekly, 75)], .codex), .slowDown, "an ended one is not nearly used up")
        XCTAssertEqual(headline([line(.session, 85), line(.session, 99, left: -0.1)], .codex), .conserve, "an ended one does not hide another of its kind")
        XCTAssertEqual(headline([line(.session, 99, left: -0.1)], .opencode), .almostGone, "its usage still counts")
    }

    /// Codex has a main and an extra 5-hour quota, each with its own reset time.
    func testTheTightestOfOneKindDecidesNotTheMostUsed() {
        let main = line(.session, 40, left: 0.9), extra = line(.session, 45, left: 0.05)
        XCTAssertEqual(headline([extra], .codex), .useFaster)
        XCTAssertEqual(headline([main, extra], .codex), .conserve)
        XCTAssertEqual(headline([extra, main], .codex), .conserve)
        XCTAssertEqual(headline([line(.weekly, 40, left: 0.9), line(.weekly, 45, left: 0.05)]), .conserve)
    }

    func testAntigravityLooksAtItsOwnPool() {
        XCTAssertEqual(headline([line(.session, 50, pool: "gemini"), line(.session, 95, pool: "3p"),
                                 line(.weekly, 10, pool: "gemini"), line(.weekly, 95, pool: "3p")], .antigravity), .comfortable)
    }
}
