import SwiftUI
import XCTest
@testable import QuotaBar
@testable import QuotaBarCore

@MainActor
final class LayoutTests: XCTestCase {
    /// Card widths: the panel, and the narrower share image.
    private let cardWidths: [CGFloat] = [368, 344]

    private func render(today: Double, week: Double, month: Double, width: CGFloat) throws -> Data {
        var state = ProviderState()
        state.snapshot = ProviderSnapshot(
            provider: .claude, lines: [], fetchedAt: Date(timeIntervalSince1970: 0),
            localSpend: LocalSpendSummary(
                todayCostUSD: today, todayTokens: 1, weekCostUSD: week, weekTokens: 1, monthCostUSD: month, monthTokens: 1
            )
        )
        let card = ProviderCardView(provider: .claude, state: state, showRemaining: true, onToggleMode: {})
        let renderer = ImageRenderer(content: card.frame(width: width))
        renderer.scale = 2
        return try XCTUnwrap(renderer.nsImage?.tiffRepresentation)
    }

    /// A cut-off amount draws the same picture whatever its last character is.
    func testMonthCostIsNeverCutOff() throws {
        let pairs: [(today: Double, week: Double, month: Double, other: Double)] = [
            (24.60, 104.40, 412.91, 412.98),
            (888.88, 888.88, 888.81, 888.88),
            (1_234, 4_321, 4_120, 4_120_000),
            (888_880, 888_880, 888_880, 888_880_000),
        ]
        for width in cardWidths {
            for p in pairs {
                let image = try render(today: p.today, week: p.week, month: p.month, width: width)
                XCTAssertEqual(image, try render(today: p.today, week: p.week, month: p.month, width: width))
                XCTAssertNotEqual(image, try render(today: p.today, week: p.week, month: p.other, width: width),
                                  "30D \(p.month) is cut off at \(width) pt")
            }
        }
    }
}
