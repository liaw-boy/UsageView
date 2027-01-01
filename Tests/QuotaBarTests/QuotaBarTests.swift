import Foundation
import XCTest
@testable import QuotaBarCore

final class QuotaBarTests: XCTestCase {
    override class func setUp() { AppLanguage.isEnglish = false } // the expected texts are the Chinese ones


    // MARK: - 1. EndpointGuard (Zero-Quota Safety Guarantee)

    func testAllowlistPermitsReadOnlyUsageEndpoints() throws {
        let allowed: [(String, String)] = [
            ("GET", "https://api.anthropic.com/api/oauth/usage"),
            ("GET", "https://chatgpt.com/backend-api/wham/usage"),
            ("POST", "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary"),
            ("POST", "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary"),
            ("POST", "https://oauth2.googleapis.com/token"),
            ("GET", "https://api.github.com/repos/liaw-boy/UsageView/releases/latest"),
            ("GET", "https://status.claude.com/api/v2/components.json"),
            ("GET", "https://status.openai.com/api/v2/components.json"),
        ]
        for (method, urlString) in allowed {
            var req = URLRequest(url: URL(string: urlString)!)
            req.httpMethod = method
            XCTAssertNoThrow(try EndpointGuard.validate(req), "Should allow \(method) \(urlString)")
        }
    }

    func testAllowlistBlocksInferenceResetAndTokenRotationEndpoints() {
        let forbidden: [(String, String)] = [
            // Model inference (consumes quota!)
            ("POST", "https://api.anthropic.com/v1/messages"),
            ("POST", "https://api.openai.com/v1/responses"),
            ("POST", "https://cloudcode-pa.googleapis.com/v1internal:generateContent"),
            // Rate-limit reset / credit consumption
            ("GET", "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1"),
            ("POST", "https://api.anthropic.com/api/organizations/123/reset_rate_limits"),
            ("POST", "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits/consume"),
            // Rotating OAuth token refresh (would log out user's CLI!)
            ("POST", "https://platform.claude.com/v1/oauth/token"),
            ("POST", "https://auth.openai.com/oauth/token"),
            // Status pages: only the one read-only document
            ("POST", "https://status.claude.com/api/v2/components.json"),
            ("GET", "https://status.openai.com/api/v2/subscribers.json"),
            // Wrong method or plain HTTP
            ("POST", "https://api.anthropic.com/api/oauth/usage"),
            ("GET", "http://api.anthropic.com/api/oauth/usage"),
        ]
        for (method, urlString) in forbidden {
            var req = URLRequest(url: URL(string: urlString)!)
            req.httpMethod = method
            XCTAssertThrowsError(try EndpointGuard.validate(req), "Must block \(method) \(urlString)")
        }
    }

    // MARK: - 2. Provider Mappers

    func testClaudeMapper() throws {
        let body: [String: Any] = [
            "five_hour": ["utilization": 42.5, "resets_at": "2026-10-22T08:00:00Z"],
            "seven_day": ["utilization": 18.0, "resets_at": "2026-10-27T00:00:00Z"],
        ]
        let lines = try ClaudeMapper.map(body)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].kind, .session)
        XCTAssertEqual(lines[0].usedPercent, 42.5)
        XCTAssertEqual(lines[1].kind, .weekly)
        XCTAssertEqual(lines[1].usedPercent, 18.0)
    }

    func testCodexMapperClassifiesByDurationNotSlot() throws {
        // Codex sometimes puts the weekly window into primary_window when 5h is absent.
        let body: [String: Any] = [
            "rate_limit": [
                "primary_window": [
                    "used_percent": 65,
                    "limit_window_seconds": 604800,
                    "reset_at": 1_792_700_000,
                ],
                "secondary_window": [
                    "used_percent": 12,
                    "limit_window_seconds": 18000,
                    "reset_at": 1_792_650_000,
                ],
            ]
        ]
        let lines = try CodexMapper.map(body)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].kind, .session)
        XCTAssertEqual(lines[0].usedPercent, 12)
        XCTAssertEqual(lines[1].kind, .weekly)
        XCTAssertEqual(lines[1].usedPercent, 65)
    }

    func testAntigravityMapperMergesHostsAndDetectsNotStarted() {
        // Host 1 (e.g. cloudcode-pa) has untouched Gemini (1.0) and 3p buckets;
        // Host 2 (e.g. daily-cloudcode-pa) has real Gemini usage + optional Gemini 4 Argon group.
        // Higher usedPercent (lower remainingFraction) wins across hosts.
        let host1: [String: Any] = [
            "groups": [[
                "buckets": [
                    ["bucketId": "gemini-5h", "remainingFraction": 1.0], // no resetTime -> Not started
                    ["bucketId": "gemini-weekly", "remainingFraction": 1.0],
                    ["bucketId": "3p-5h", "remainingFraction": 0.60, "resetTime": "2026-10-22T09:00:00Z"],
                    ["bucketId": "3p-weekly", "remainingFraction": 0.80, "resetTime": "2026-10-28T00:00:00Z"],
                ]
            ]]
        ]
        let host2: [String: Any] = [
            "response": ["groups": [
                [
                    "buckets": [
                        ["bucketId": "gemini-weekly", "remainingFraction": 0.75, "resetTime": "2026-10-28T00:00:00Z"],
                    ]
                ],
                [
                    "displayName": "Gemini 4 Argon",
                    "buckets": [
                        ["window": "weekly", "remainingFraction": 0.50, "resetTime": "2026-10-28T00:00:00Z"],
                    ]
                ]
            ]]
        ]
        let lines = AntigravityMapper.map([host1, host2])
        XCTAssertEqual(lines.count, 5)
        XCTAssertTrue(lines[0].isNotStarted)
        XCTAssertEqual(lines[1].usedPercent, 25, accuracy: 0.01) // 0.75 from host2 beats 1.0 from host1
        XCTAssertEqual(lines[2].usedPercent, 40, accuracy: 0.01)
        XCTAssertEqual(lines[3].usedPercent, 20, accuracy: 0.01)
        XCTAssertEqual(lines[4].id, "argon-weekly")
        XCTAssertEqual(lines[4].usedPercent, 50, accuracy: 0.01)

        // Verify Antigravity's headline sessionPercent & weeklyPercent always use Gemini pool, not Claude/GPT (3p)
        let snap = ProviderSnapshot(provider: .antigravity, lines: lines)
        XCTAssertEqual(snap.sessionPercent ?? -1, 0, accuracy: 0.01)   // Gemini 5h is 0% (not 3p's 40%)
        XCTAssertEqual(snap.weeklyPercent ?? -1, 25, accuracy: 0.01)   // Gemini weekly is 25%
    }

    func testAntigravityMapperKeepsHigherNonZeroUsageAcrossHosts() {
        let host1: [String: Any] = [
            "groups": [[
                "buckets": [
                    ["bucketId": "gemini-5h", "remainingFraction": 0.90, "resetTime": "2026-10-22T09:00:00Z"],
                    ["bucketId": "gemini-weekly", "remainingFraction": 0.80, "resetTime": "2026-10-28T00:00:00Z"],
                ]
            ]]
        ]
        let host2: [String: Any] = [
            "groups": [[
                "buckets": [
                    ["bucketId": "gemini-5h", "remainingFraction": 0.40, "resetTime": "2026-10-22T09:00:00Z"],
                    ["bucketId": "gemini-weekly", "remainingFraction": 0.95, "resetTime": "2026-10-28T00:00:00Z"],
                ]
            ]]
        ]
        let lines = AntigravityMapper.map([host1, host2])
        XCTAssertEqual(lines.first { $0.id == "gemini-5h" }?.usedPercent ?? -1, 60, accuracy: 0.01)
        XCTAssertEqual(lines.first { $0.id == "gemini-weekly" }?.usedPercent ?? -1, 20, accuracy: 0.01)
    }

    func testAntigravityExtractOAuthClientsAndFileFallback() {
        // Synthetic binary blob with one client ID and two concatenated Go-style 35-char secrets (built dynamically to avoid secret-scanner false positives).
        let fakeID = ["1071006060591", "-fakeclientid123456", ".apps.googleusercontent.com"].joined()
        let fakeSec1 = ["GOCSPX", String(repeating: "a", count: 28)].joined(separator: "-")
        let fakeSec2 = ["GOCSPX", String(repeating: "b", count: 28)].joined(separator: "-")
        let blob = Data("junk\(fakeID)morejunk\(fakeSec1)TrailingGoString\(fakeSec2)End".utf8)
        let pairs = AntigravityAuthStore.extractOAuthClients(from: blob)
        XCTAssertEqual(pairs.count, 2)
        XCTAssertEqual(pairs[0].id, fakeID)
        XCTAssertEqual(pairs[0].secret, fakeSec1)
        XCTAssertEqual(pairs[1].secret, fakeSec2)

        // When keychain is absent, AntigravityAuthStore falls back to ~/.gemini/jetski-standalone-oauth-token.
        struct FakeCreds: CredentialSource {
            func keychain(service: String, account: String?) -> String? { nil }
            func file(_ path: String) -> Data? {
                guard path == "~/.gemini/jetski-standalone-oauth-token" else { return nil }
                return Data(#"{"token":{"access_token":"at-file","refresh_token":"rt-file"}}"#.utf8)
            }
            func env(_ key: String) -> String? { nil }
        }
        let loaded = AntigravityAuthStore(credentials: FakeCreds()).load()
        XCTAssertEqual(loaded?.access, "at-file")
        XCTAssertEqual(loaded?.refresh, "rt-file")
    }

    // MARK: - 3. Store: Stale-While-Revalidate & 429 Backoff

    @MainActor
    func testFailedRefreshPreservesPreviousSnapshotAndApplies429Backoff() async {
        struct MockRuntime: ProviderRuntime {
            let id = ProviderID.claude
            let handler: @Sendable () throws -> [MetricLine]
            func fetch() async throws -> [MetricLine] { try handler() }
        }

        let box = LockedBox(shouldFail: false)
        let runtime = MockRuntime {
            if box.shouldFail {
                throw ProviderError.rateLimited(retryAfter: 600)
            }
            return [MetricLine(id: "5h", label: "5 小時", kind: .session, usedPercent: 33, resetsAt: nil)]
        }

        let tmpCache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let settings = SettingsStore(defaults: MemoryDefaults())
        let store = SnapshotStore(runtimes: [runtime], settings: settings, cacheURL: tmpCache)

        await store.refresh()
        XCTAssertEqual(store.states[.claude]?.snapshot?.sessionPercent, 33)
        XCTAssertNil(store.states[.claude]?.error)

        box.shouldFail = true
        // 1. Restarting the store (or calling automatic refresh before `refreshMinutes` elapses)
        // must NOT re-call the API when the persisted cache is still fresh!
        let restartedStore = SnapshotStore(runtimes: [runtime], settings: settings, cacheURL: tmpCache)
        await restartedStore.refresh(manual: false)
        XCTAssertEqual(restartedStore.states[.claude]?.snapshot?.sessionPercent, 33)
        XCTAssertNil(restartedStore.states[.claude]?.error)

        // 2. When the cached snapshot is older than `refreshMinutes` (e.g. 10m ago), automatic refresh runs,
        // and on 429 failure it preserves the previous snapshot ("stale-while-revalidate") and schedules backoff.
        let expiredSnap = [ProviderSnapshot(
            provider: .claude,
            lines: [MetricLine(id: "5h", label: "5 小時", kind: .session, usedPercent: 33, resetsAt: nil)],
            fetchedAt: Date().addingTimeInterval(-600)
        )]
        try? JSONEncoder().encode(expiredSnap).write(to: tmpCache)
        let dueStore = SnapshotStore(runtimes: [runtime], settings: settings, cacheURL: tmpCache)
        await dueStore.refresh(manual: false)
        XCTAssertEqual(dueStore.states[.claude]?.snapshot?.sessionPercent, 33)
        XCTAssertNotNil(dueStore.states[.claude]?.error)
        XCTAssertEqual(dueStore.states[.claude]?.isStale, true)
        XCTAssertNotNil(dueStore.backoffUntil(.claude))
    }

    @MainActor
    func testIndependentTrackingPanelAndMenuBarSettings() {
        let settings = SettingsStore(defaults: MemoryDefaults())
        // Initially all 3 are tracked, shown in panel, and shown in menu bar.
        XCTAssertTrue(settings.isTracked(.claude))
        XCTAssertTrue(settings.isShownInPanel(.claude))
        XCTAssertTrue(settings.isShownInMenuBar(.claude))

        // Hide Codex from menu bar only -> still tracked and shown in panel.
        settings.setShownInMenuBar(.codex, false)
        XCTAssertTrue(settings.isTracked(.codex))
        XCTAssertTrue(settings.isShownInPanel(.codex))
        XCTAssertFalse(settings.isShownInMenuBar(.codex))

        // Disable tracking for Antigravity -> cascades off in panel and menu bar.
        settings.setTracked(.antigravity, false)
        XCTAssertFalse(settings.isTracked(.antigravity))
        XCTAssertFalse(settings.isShownInPanel(.antigravity))
        XCTAssertFalse(settings.isShownInMenuBar(.antigravity))

        // Re-enabling menu bar for Antigravity automatically turns tracking back on.
        settings.setShownInMenuBar(.antigravity, true)
        XCTAssertTrue(settings.isTracked(.antigravity))
        XCTAssertTrue(settings.isShownInMenuBar(.antigravity))
    }

    @MainActor
    func testFloatingBallSettingsPersistAndRestoreMenuBarOnDisable() {
        let defaults = MemoryDefaults()
        let s = SettingsStore(defaults: defaults)
        XCTAssertFalse(s.floatingBallEnabled)
        XCTAssertEqual(s.floatingBallStyle, .pill)
        XCTAssertTrue(s.menuBarIconEnabled)

        s.floatingBallEnabled = true
        s.floatingBallStyle = .orb
        s.floatingBallOpacity = 0.80
        s.menuBarIconEnabled = false
        s.saveFloatingBallOrigin(CGPoint(x: 120, y: 240))

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertTrue(reloaded.floatingBallEnabled)
        XCTAssertEqual(reloaded.floatingBallStyle, .orb)
        XCTAssertEqual(reloaded.floatingBallOpacity, 0.80, accuracy: 0.001)
        XCTAssertFalse(reloaded.menuBarIconEnabled)
        XCTAssertEqual(reloaded.savedFloatingBallOrigin(), CGPoint(x: 120, y: 240))

        // At least one of the two stays on, whichever is turned off last.
        reloaded.floatingBallEnabled = false
        XCTAssertTrue(reloaded.menuBarIconEnabled)
        reloaded.menuBarIconEnabled = false
        XCTAssertTrue(reloaded.floatingBallEnabled)
    }

    @MainActor
    func testCarouselOnlyRunsWhenSomethingOnScreenRotates() {
        let s = SettingsStore(defaults: MemoryDefaults())
        s.menuBarDisplayMode = .all
        s.floatingBallDisplayMode = .carousel
        XCTAssertFalse(s.showsCarousel, "the ball is off")
        s.floatingBallEnabled = true
        XCTAssertTrue(s.showsCarousel)
        s.floatingBallEdgeHide = true
        XCTAssertFalse(s.showsCarousel, "only the edge handle is visible")
        s.menuBarDisplayMode = .carousel
        XCTAssertTrue(s.showsCarousel)
        for id in ProviderID.allCases where id != .claude { s.setShownInMenuBar(id, false) }
        XCTAssertFalse(s.showsCarousel, "a single provider has nothing to rotate to")
        s.setShownInMenuBar(.codex, true)
        s.menuBarIconEnabled = false
        XCTAssertFalse(s.showsCarousel, "the menu bar icon is hidden")
    }

    @MainActor
    func testFloatingBallHasItsOwnDisplaySettings() {
        let defaults = MemoryDefaults()
        defaults.set("carousel", forKey: "menuBarDisplayMode")
        defaults.set(["claude", "codex"], forKey: "menuBarProviders")
        let s = SettingsStore(defaults: defaults)
        // First launch copies the menu bar's choices so the ball starts out looking the same.
        XCTAssertEqual(s.strip(.floatingBall), s.strip(.menuBar))
        XCTAssertEqual(s.floatingBallProviders, [.claude, .codex])

        s.floatingBallDisplayMode = .all
        s.floatingBallMetricMode = .sessionOnly
        s.setShownInFloatingBall(.antigravity, true)
        s.setShownInFloatingBall(.claude, false)
        XCTAssertEqual(s.menuBarDisplayMode, .carousel)
        XCTAssertFalse(s.isShownInMenuBar(.antigravity))
        XCTAssertTrue(s.isShownInMenuBar(.claude))

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.strip(.floatingBall).displayMode, .all)
        XCTAssertEqual(reloaded.strip(.floatingBall).metricMode, .sessionOnly)
        XCTAssertTrue(reloaded.isShownInFloatingBall(.antigravity))
        XCTAssertFalse(reloaded.isShownInFloatingBall(.claude))
        XCTAssertFalse(reloaded.availableProviders(for: .floatingBall).contains(.claude))

        reloaded.setTracked(.codex, false)
        XCTAssertFalse(reloaded.isShownInFloatingBall(.codex))
    }

    @MainActor
    func testOldHideMenuBarOptionMigrates() {
        func load(_ values: [String: Bool]) -> SettingsStore {
            let defaults = MemoryDefaults()
            values.forEach { defaults.set($1, forKey: $0) }
            return SettingsStore(defaults: defaults)
        }
        XCTAssertFalse(load(["floatingBallEnabled": true, "hideMenuBarWhenFloating": true]).menuBarIconEnabled)
        XCTAssertTrue(load(["floatingBallEnabled": true]).menuBarIconEnabled)
        XCTAssertTrue(load(["hideMenuBarWhenFloating": true]).menuBarIconEnabled) // ball off: icon must stay
        XCTAssertTrue(load(["menuBarIconEnabled": false]).menuBarIconEnabled)      // never both off
    }

    func testPlanAndExtraUsageFormatting() {
        XCTAssertEqual(ClaudeMapper.formatPlan(subscriptionType: "max", rateLimitTier: "default_claude_max_5x"), "Max 5x")
        XCTAssertEqual(ClaudeMapper.formatPlan(subscriptionType: "max", rateLimitTier: "default_claude_max_20x"), "Max 20x")
        XCTAssertEqual(ClaudeMapper.formatPlan(subscriptionType: "pro", rateLimitTier: nil), "Pro")

        let claudeExtra: [String: Any] = ["extra_usage": ["is_enabled": true, "used_credits": 1250, "monthly_limit": 5000]]
        XCTAssertEqual(ClaudeMapper.formatExtraUsage(claudeExtra)?.text, "額外用量 $12.50 / $50")

        XCTAssertEqual(CodexMapper.formatPlan("plus"), "Plus")
        XCTAssertEqual(CodexMapper.formatPlan("pro"), "Pro 200")
        XCTAssertEqual(CodexMapper.formatPlan("promax"), "Pro 500")
        XCTAssertEqual(CodexMapper.formatCredits(["credits": ["balance": 320.0]])?.text, "點數餘額 $12.80 · 320 點")

        XCTAssertEqual(AntigravityMapper.parsePlan(from: ["paidTier": ["id": "g1-ultra-tier"]]), "Ultra")
        XCTAssertEqual(AntigravityMapper.parsePlan(from: ["paidTier": ["id": "g1-pro-tier"]]), "Pro")
    }

    func testTimeElapsedTickAndBurnRateProjection() {
        let now = Date()
        // 50% of 5-hour window elapsed (2.5h left), 25% used -> projected 50% at reset (~50% spare)
        let comfortableLine = MetricLine(
            id: "5h",
            label: "5 小時",
            kind: .session,
            usedPercent: 25,
            resetsAt: now.addingTimeInterval(2.5 * 3600),
            periodSeconds: 5 * 3600
        )
        XCTAssertEqual(comfortableLine.timeElapsedFraction(now: now) ?? 0, 0.50, accuracy: 0.01)
        let proj1 = comfortableLine.projectionText(now: now)
        XCTAssertEqual(proj1?.isWarning, false)
        XCTAssertEqual(proj1?.text, "預計剩 ~50%")

        // 50% of 5-hour window elapsed (2.5h left), 80% used -> projected 160% -> runs out early!
        let fastBurnLine = MetricLine(
            id: "5h",
            label: "5 小時",
            kind: .session,
            usedPercent: 80,
            resetsAt: now.addingTimeInterval(2.5 * 3600),
            periodSeconds: 5 * 3600
        )
        let proj2 = fastBurnLine.projectionText(now: now)
        XCTAssertEqual(proj2?.isWarning, true)
        XCTAssertEqual(proj2?.text, "~37m 後耗盡")
    }
    func testAntigravityRefreshTriesAtMostFourClientPairs() {
        let pairs = (0..<9).map { (id: "id-\($0)", secret: "sec-\($0)") }
        let cached = (id: "id-5", secret: "sec-5")
        let ordered = AntigravityRuntime.refreshCandidates(cached: cached, clients: pairs)
        XCTAssertEqual(ordered.map(\.id), ["id-5", "id-0", "id-1", "id-2"])
        XCTAssertTrue(AntigravityRuntime.refreshCandidates(cached: nil, clients: []).isEmpty)
    }

    func testSummarySaysWhatTheMenuBarShows() {
        let both = ProviderSnapshot(provider: .claude, lines: [
            MetricLine(id: "s", label: "5 小時", kind: .session, usedPercent: 28, resetsAt: nil),
            MetricLine(id: "w", label: "每週", kind: .weekly, usedPercent: 14, resetsAt: nil),
        ])
        XCTAssertEqual(both.summary(showRemaining: true), "Claude：5 小時剩餘 72%，每週剩餘 86%")
        XCTAssertEqual(both.summary(showRemaining: false), "Claude：5 小時已用 28%，每週已用 14%")

        // A window that has ended is not read with its old percentage.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ended = ProviderSnapshot(provider: .claude, lines: [
            MetricLine(id: "s", label: "5 小時", kind: .session, usedPercent: 96, resetsAt: now),
            MetricLine(id: "w", label: "每週", kind: .weekly, usedPercent: 14, resetsAt: now.addingTimeInterval(60)),
        ])
        XCTAssertEqual(ended.summary(showRemaining: true, now: now), "Claude：5 小時已重置、待更新，每週剩餘 86%")
        let rolling = ProviderSnapshot(provider: .opencode, lines: ended.lines)
        XCTAssertTrue(rolling.summary(showRemaining: true, now: now).hasSuffix("5 小時剩餘 4%，每週剩餘 86%"))

        // A missing window is left out, never read as 0% or 100%.
        let weekly = ProviderSnapshot(provider: .codex, lines: [MetricLine(id: "w", label: "每週", kind: .weekly, usedPercent: 14, resetsAt: nil)])
        XCTAssertEqual(weekly.summary(showRemaining: true), "Codex：每週剩餘 86%")
        XCTAssertEqual(ProviderSnapshot(provider: .codex, lines: []).summary(showRemaining: true), "Codex：尚無資料")
    }
}

private final class LockedBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _shouldFail: Bool
    init(shouldFail: Bool) { _shouldFail = shouldFail }
    var shouldFail: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _shouldFail }
        set { lock.lock(); defer { lock.unlock() }; _shouldFail = newValue }
    }
}
