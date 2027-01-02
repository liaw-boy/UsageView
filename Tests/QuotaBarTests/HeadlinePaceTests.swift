import XCTest
@testable import QuotaBarCore

/// The advice on a card looks at both quotas and names the tighter one.
final class HeadlinePaceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// A window with half of its time gone, unless `left` says otherwise.
    private func line(_ kind: WindowKind, _ used: Double, left: Double = 0.5, pool: String? = nil) -> MetricLine {
        let period: Double = kind == .session ? 5 * 3600 : 7 * 86400
        return MetricLine(id: "\(kind)\(pool ?? "")", label: "", kind: kind, pool: pool, usedPercent: used, resetsAt: now.addingTimeInterval(period * left))
    }

    private func headline(_ lines: [MetricLine], _ provider: ProviderID = .claude) -> String {
        ProviderSnapshot(provider: provider, lines: lines).headlinePace(now: now).map { "\($0.kind) \($0.pace)" } ?? "none"
    }

    func testTheTighterQuotaDecides() {
        XCTAssertEqual(headline([line(.session, 10), line(.weekly, 95)]), "weekly almostGone")
        XCTAssertEqual(headline([line(.session, 95), line(.weekly, 10)]), "session almostGone")
        XCTAssertEqual(headline([line(.session, 10), line(.weekly, 50)]), "weekly comfortable")
        XCTAssertEqual(headline([line(.session, 93), line(.weekly, 99)]), "weekly almostGone", "same advice: the one used more")
        XCTAssertEqual(headline([line(.weekly, 50), line(.session, 50)]), "session comfortable", "a full tie names the one that ends first")
    }

    func testAMissingOrEndedWindowLeavesItToTheOther() {
        XCTAssertEqual(headline([]), "none")
        XCTAssertEqual(headline([line(.weekly, 60)]), "weekly slowDown")
        XCTAssertEqual(headline([line(.session, 0), line(.weekly, 60)]), "weekly slowDown")
        XCTAssertEqual(headline([line(.session, 99, left: -0.1), line(.weekly, 50)]), "weekly comfortable")
        XCTAssertEqual(headline([line(.session, 85), line(.session, 99, left: -0.1)], .codex), "session conserve", "an ended one does not hide another of its kind")
        XCTAssertEqual(headline([line(.session, 99, left: -0.1)], .opencode), "session almostGone", "its usage still counts")
    }

    /// Codex has a main and an extra 5-hour quota, each with its own reset time.
    func testTheTightestOfOneKindDecidesNotTheMostUsed() {
        let main = line(.session, 40, left: 0.9), extra = line(.session, 45, left: 0.05)
        XCTAssertEqual(headline([extra], .codex), "session useFaster")
        XCTAssertEqual(headline([main, extra], .codex), "session conserve")
        XCTAssertEqual(headline([extra, main], .codex), "session conserve")
        XCTAssertEqual(headline([line(.weekly, 40, left: 0.9), line(.weekly, 45, left: 0.05)]), "weekly conserve")
    }

    func testAntigravityLooksAtItsOwnPool() {
        XCTAssertEqual(headline([line(.session, 50, pool: "gemini"), line(.session, 95, pool: "3p"),
                                 line(.weekly, 10, pool: "gemini"), line(.weekly, 95, pool: "3p")], .antigravity), "session comfortable")
    }
}
