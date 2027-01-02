import SwiftUI
import XCTest
@testable import QuotaBar
@testable import QuotaBarCore

@MainActor
final class LayoutTests: XCTestCase {
    override class func setUp() { AppLanguage.isEnglish = false } // the expected texts are the Chinese ones

    /// Card widths: the panel, and the narrower share image.
    private let cardWidths: [CGFloat] = [PanelSize.width - 24, PanelSize.shareWidth - 24]

    private func state(today: Double, week: Double, month: Double) -> ProviderState {
        var state = ProviderState()
        state.snapshot = ProviderSnapshot(
            provider: .claude, lines: [], fetchedAt: Date(timeIntervalSince1970: 0),
            localSpend: LocalSpendSummary(
                todayCostUSD: today, todayTokens: 1, weekCostUSD: week, weekTokens: 1, monthCostUSD: month, monthTokens: 1
            )
        )
        return state
    }

    private func render(today: Double, week: Double, month: Double, width: CGFloat) throws -> Data {
        let state = self.state(today: today, week: week, month: month)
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
            (999_999, 999_999, 999_999, 999_999_000), // the widest label: $1000.00K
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

    /// The pill's inner ring is the weekly quota, not a dot; with the 5-hour quota alone there is no inner ring.
    func testPillInnerRingShowsTheWeeklyQuota() throws {
        func image(weekly: Double?, showWeekly: Bool) throws -> Data {
            let ring = PillRingGauge(sessionUsed: 40, weeklyUsed: weekly, showWeekly: showWeekly, showRemaining: true, color: .orange)
            let renderer = ImageRenderer(content: ring)
            renderer.scale = 2
            return try XCTUnwrap(renderer.nsImage?.tiffRepresentation)
        }
        XCTAssertNotEqual(try image(weekly: 20, showWeekly: true), try image(weekly: 70, showWeekly: true))
        XCTAssertEqual(try image(weekly: 20, showWeekly: false), try image(weekly: 70, showWeekly: false))
        let single = try XCTUnwrap(NSBitmapImageRep(data: image(weekly: 20, showWeekly: false)))
        XCTAssertEqual(single.colorAt(x: single.pixelsWide / 2, y: single.pixelsHigh / 2)?.alphaComponent ?? 1, 0, accuracy: 0.01)
    }

    /// The floating pill has the larger ring, the menu bar keeps its own, and neither changes width from service to service.
    func testPillRingIsLargerAndKeepsItsWidthInTheCarousel() {
        let settings = SettingsStore(defaults: MemoryDefaults())
        let store = SnapshotStore(settings: settings, cacheURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("layout-\(UUID().uuidString).json"))
        store.populateShowcaseData()
        for id in ProviderID.allCases {
            settings.setTracked(id, true)
            settings.setShownInMenuBar(id, true)
        }
        settings.floatingBallProviders = Set(ProviderID.allCases)
        (settings.menuBarIconStyle, settings.floatingBallIconStyle) = (.ring, .ring)
        (settings.menuBarDisplayMode, settings.floatingBallDisplayMode) = (.single, .single)
        for mode in MenuBarMetricMode.allCases {
            (settings.menuBarMetricMode, settings.floatingBallMetricMode) = (mode, mode)
            func widths(_ target: StripTarget) -> Set<CGFloat> {
                Set(ProviderID.allCases.map { id in
                    (settings.selectedSingleProvider, settings.floatingBallSingleProvider) = (id, id)
                    return NSHostingView(rootView: MenuBarStripView(store: store, settings: settings, target: target)).fittingSize.width.rounded()
                })
            }
            let pill = widths(.floatingBall), bar = widths(.menuBar)
            XCTAssertEqual(pill.count, 1, "\(mode): \(pill)")
            XCTAssertEqual(bar.count, 1, "\(mode): \(bar)")
            XCTAssertGreaterThan(pill.first ?? 0, (bar.first ?? 0) + 8, "\(mode)")
        }
    }

    /// Large amounts must not squeeze the link beside them into a second line.
    func testLargeAmountsKeepTheCardHeight() throws {
        for width in cardWidths {
            func height(_ cost: Double) throws -> CGFloat {
                try XCTUnwrap(NSBitmapImageRep(data: render(today: cost, week: cost, month: cost, width: width))).size.height
            }
            XCTAssertEqual(try height(888.88), try height(1), "\(width) pt")
        }
    }

    /// The card's title is one line for every plan, advice and language, also with the "Cached" mark.
    func testTheTitleStaysOnOneLine() {
        defer { AppLanguage.isEnglish = false }
        let now = Date()
        // A line too long for the card makes the card wider; a wrapped one makes it higher.
        func size(_ provider: ProviderID, plan: String?, session: Double, weekly: Double, offline: Bool, width: CGFloat) -> CGSize {
            var state = ProviderState()
            state.snapshot = ProviderSnapshot(provider: provider, lines: [
                MetricLine(id: "5h", label: "5H", kind: .session, usedPercent: session, resetsAt: now.addingTimeInterval(2.5 * 3600)),
                MetricLine(id: "7d", label: "7D", kind: .weekly, usedPercent: weekly, resetsAt: now.addingTimeInterval(3.5 * 86400)),
            ], planName: plan)
            let card = ProviderCardView(provider: provider, state: state, showRemaining: true, onToggleMode: {}, isOffline: offline)
            return NSHostingController(rootView: card).sizeThatFits(in: CGSize(width: width, height: 1000))
        }
        let plans: [(ProviderID, String)] = [(.claude, "Max 20x"), (.codex, "Enterprise"), (.antigravity, "Ultra Lite"), (.opencode, "Go Plus · 估算"), (.opencode, "自訂預算")]
        for english in [false, true] {
            AppLanguage.isEnglish = english
            for width in cardWidths {
                let oneLine = size(.claude, plan: nil, session: 0, weekly: 0, offline: false, width: width)
                XCTAssertEqual(oneLine.width, width)
                for (provider, plan) in plans {
                    for offline in [false, true] {
                        for weekly in [10.0, 50, 75, 85, 95] { // one for each advice
                            XCTAssertEqual(size(provider, plan: plan, session: 10, weekly: weekly, offline: offline, width: width), oneLine,
                                           "\(provider) \(plan) \(weekly)% offline \(offline) english \(english) \(width) pt")
                        }
                    }
                }
            }
        }
    }

    /// When the plan name has to be cut, it still uses the free width: its second word can be read.
    func testACutPlanNameUsesTheFreeWidth() throws {
        defer { AppLanguage.isEnglish = false }
        func image(_ plan: String, _ width: CGFloat) throws -> NSBitmapImageRep {
            var state = ProviderState()
            state.snapshot = ProviderSnapshot(provider: .opencode, lines: [
                MetricLine(id: "5h", label: "5H", kind: .session, usedPercent: 95, resetsAt: nil),
            ], planName: plan)
            let renderer = ImageRenderer(content: ProviderCardView(provider: .opencode, state: state, showRemaining: true, onToggleMode: {}, isOffline: true).frame(width: width))
            renderer.scale = 2
            return try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(renderer.nsImage?.tiffRepresentation)))
        }
        // Two drawings of the same card can differ by 1/255 along the edges, so only a visible difference counts.
        func looksTheSame(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Bool {
            !(0..<a.pixelsWide).contains { x in (0..<a.pixelsHigh).contains { y in
                guard let p = a.colorAt(x: x, y: y), let q = b.colorAt(x: x, y: y) else { return true }
                return abs(p.redComponent - q.redComponent) > 0.1 || abs(p.greenComponent - q.greenComponent) > 0.1 || abs(p.alphaComponent - q.alphaComponent) > 0.1
            } }
        }
        for (width, english) in [(cardWidths[0], true), (cardWidths[1], false)] {
            AppLanguage.isEnglish = english
            let end = String(repeating: "m", count: 20)
            XCTAssertTrue(looksTheSame(try image("Go Plus \(end)m", width), try image("Go Plus \(end)n", width)), "not cut at \(width) pt")
            XCTAssertFalse(looksTheSame(try image("Go Plus \(end)", width), try image("Go Plan \(end)", width)), "\(width) pt")
        }
    }

    /// Amounts that almost fit shrink a little and use the width up to the link, not drop to the smallest size.
    /// Drawn in the real share image: a card on its own does not show the problem.
    func testAmountsThatAlmostFitUseTheFreeWidthInTheShareImage() throws {
        _ = NSApplication.shared // the share view asks the app for its light or dark appearance
        func image(month: Double) throws -> NSBitmapImageRep {
            let share = ShareAllCardsSnapshotView(
                providers: [.claude], states: [.claude: state(today: 5.11, week: 12.40, month: month)], showRemaining: true
            )
            let renderer = ImageRenderer(content: share)
            renderer.scale = 2
            return try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(renderer.nsImage?.tiffRepresentation)))
        }
        let a = try image(month: 38.20), b = try image(month: 38.28)
        let end = try XCTUnwrap((0..<a.pixelsWide).last { x in
            (0..<a.pixelsHigh).contains { a.colorAt(x: x, y: $0) != b.colorAt(x: x, y: $0) }
        })
        // 12 margin, then card padding, gaps, the link, and one size step
        XCTAssertGreaterThan(CGFloat(end) / 2, CGFloat(a.pixelsWide) / 2 - 12 - 80)
    }

    /// The language setting is near the end of the page: choosing one must not jump back to the top.
    func testChangingTheLanguageKeepsTheSettingsPageWhereItIs() throws {
        let settings = SettingsStore(defaults: MemoryDefaults())
        defer { AppLanguage.isEnglish = false }
        settings.language = .chinese
        let store = SnapshotStore(settings: settings, cacheURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("layout-\(UUID().uuidString).json"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: MainWindowView(
            model: MainWindowModel(), store: store, settings: settings, updater: UpdateService(defaults: MemoryDefaults())))
        func scroll(_ view: NSView) -> NSScrollView? {
            view as? NSScrollView ?? view.subviews.lazy.compactMap { scroll($0) }.first
        }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }
        settle()
        let clip = try XCTUnwrap(scroll(XCTUnwrap(window.contentView))).contentView
        clip.scroll(to: NSPoint(x: 0, y: 500))
        settle()
        XCTAssertEqual(clip.bounds.minY, 500, accuracy: 1)
        settings.language = .english
        settle()
        XCTAssertEqual(try XCTUnwrap(scroll(XCTUnwrap(window.contentView))).contentView.bounds.minY, 500, accuracy: 40)
    }

    func testSettingsCardsFitTheSmallestWindowInEveryDisplayMode() {
        let column: CGFloat = 760 - 188 - 2 * 28 // smallest window, minus sidebar and gutters
        let settings = SettingsStore(defaults: MemoryDefaults())
        let updater = UpdateService(defaults: MemoryDefaults())
        let store = SnapshotStore(settings: settings, cacheURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("layout-\(UUID().uuidString).json"))
        settings.floatingBallEnabled = true
        for id in ProviderID.allCases {
            settings.setTracked(id, true)
            settings.setShownInMenuBar(id, true)
            settings.setShownInFloatingBall(id, true)
        }
        store.populateShowcaseData()
        XCTAssertEqual(settings.availableProviders(for: .menuBar), ProviderID.allCases)
        XCTAssertEqual(settings.availableProviders(for: .floatingBall), ProviderID.allCases)

        func width() -> CGFloat {
            NSHostingController(rootView: SettingsView(store: store, settings: settings, updater: updater))
                .sizeThatFits(in: CGSize(width: column, height: 10_000)).width
        }
        defer { AppLanguage.isEnglish = false }
        for (mode, english) in MultiProviderDisplayMode.allCases.flatMap({ [($0, false), ($0, true)] }) {
            AppLanguage.isEnglish = english
            settings.menuBarDisplayMode = mode
            settings.floatingBallDisplayMode = .all
            XCTAssertLessThanOrEqual(width(), column, "menu bar card, \(mode), English: \(english)")
            settings.menuBarDisplayMode = .all
            settings.floatingBallDisplayMode = mode
            XCTAssertLessThanOrEqual(width(), column, "floating ball card, \(mode), English: \(english)")
        }
    }

    /// The two notes differ in width; the buttons must not jump to another row when the window is switched.
    func testQuotaHistoryButtonsStayOnTheirRowWhenTheWindowIsSwitched() {
        let history = QuotaHistoryStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("history-\(UUID().uuidString).json"))
        func height(_ kind: WindowKind, _ width: CGFloat) -> CGFloat {
            NSHostingController(rootView: UsageInsightsSections(
                daily: [], hourly: [], hourlyRequests: [], monthTokens: 0, sidechainTokens: 0, cacheSavedUSD: 0, projects: [],
                perProvider: [], quotaProviders: ProviderID.allCases, history: history, historyKind: kind
            )).sizeThatFits(in: CGSize(width: width, height: 10_000)).height
        }
        let widths = Array(stride(from: CGFloat(480), through: 1000, by: 2))
        let session = widths.map { height(.session, $0) }
        XCTAssertEqual(session, widths.map { height(.weekly, $0) })
        XCTAssertGreaterThan(Set(session).count, 1, "the widths must cover both layouts")
    }

    func testProviderStatusShowsTheProblemFirst() {
        var state = ProviderState()
        func text(tracked: Bool = true) -> String { SettingsView.providerStatus(state, tracked: tracked, showRemaining: true).text }
        XCTAssertEqual(text(), "尚無資料")
        state.snapshot = ProviderSnapshot(provider: .claude, lines: [
            MetricLine(id: "5h", label: "5H", kind: .session, usedPercent: 28, resetsAt: nil)
        ], fetchedAt: Date(timeIntervalSince1970: 0), planName: "Max")
        XCTAssertEqual(text(), "Max · 5H 剩 72%")
        state.failure = "登入已過期"
        XCTAssertEqual(text(), "登入已過期")
        XCTAssertTrue(SettingsView.providerStatus(state, tracked: true, showRemaining: true).isProblem)
        XCTAssertEqual(text(tracked: false), "未追蹤")
    }

    /// Every text and icon size written in the main window's files. The menu-bar panel is compact on purpose and not listed.
    func testMainWindowHasNoTextBelow12Points() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/QuotaBar")
        let files = ["App/MainWindow", "App/ToolManagerWindow", "Views/MainWindowStyle", "Views/SettingsView", "Views/UsageStatisticsView",
                     "Views/UsageInsightsSections", "Views/ConversationManagerView", "Views/ShortcutRecorder", "Views/Toast"]
        let sized = #/\.system\(size: ([0-9.]+)/#
        let small = #/\.(?:caption2?|footnote|subheadline)\b/#
        let heavy = #/weight: \.(?:bold|heavy|black)\b|\.bold\(\)/# // Chinese strokes clog above semibold
        for file in files {
            let text = try String(contentsOf: sources.appendingPathComponent(file + ".swift"), encoding: .utf8)
            for (n, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                for match in line.matches(of: sized) {
                    XCTAssertGreaterThanOrEqual(try XCTUnwrap(Double(match.1)), 12, "\(file):\(n + 1)")
                }
                XCTAssertFalse(line.contains(small) || line.contains(heavy), "\(file):\(n + 1)")
            }
        }
    }
}
