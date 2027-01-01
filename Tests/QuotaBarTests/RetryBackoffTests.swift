import Foundation
import XCTest
@testable import QuotaBarCore

private final class Attempts: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return _count }
    func bump() { lock.lock(); _count += 1; lock.unlock() }
}

private struct FailingRuntime: ProviderRuntime {
    let id = ProviderID.claude
    let attempts: Attempts
    let error: ProviderError
    func fetch() async throws -> [MetricLine] {
        attempts.bump()
        throw error
    }
}

final class RetryBackoffTests: XCTestCase {
    override class func setUp() { AppLanguage.isEnglish = false } // the expected texts are the Chinese ones

    @MainActor
    private func makeStore(_ attempts: Attempts, error: ProviderError, restoreDelay: TimeInterval = 2) -> SnapshotStore {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        addTeardownBlock { try? FileManager.default.removeItem(at: cache) }
        let settings = SettingsStore(defaults: MemoryDefaults())
        return SnapshotStore(
            runtimes: [FailingRuntime(attempts: attempts, error: error)],
            settings: settings,
            cacheURL: cache,
            networkRestoreDelay: restoreDelay
        )
    }

    /// Correcting a Mac clock that ran ahead leaves "future" times behind; waiting for them would freeze the card.
    @MainActor
    func testClockSetBackDoesNotStopAutomaticRefresh() async {
        let store = makeStore(Attempts(), error: .timeout)
        var state = ProviderState()
        state.snapshot = ProviderSnapshot(provider: .claude, lines: [], fetchedAt: Date().addingTimeInterval(86_400))
        XCTAssertTrue(store.shouldFetch(.claude, state: state, manual: false, now: Date()))
    }

    @MainActor
    func testClockSetBackEndsAPause() async throws {
        for error in [ProviderError.timeout, .rateLimited(retryAfter: nil)] {
            let store = makeStore(Attempts(), error: error)
            await store.refresh(manual: false)
            let state = try XCTUnwrap(store.states[.claude])
            XCTAssertFalse(store.shouldFetch(.claude, state: state, manual: false, now: Date()))
            XCTAssertTrue(store.shouldFetch(.claude, state: state, manual: false, now: Date().addingTimeInterval(-3600)), "\(error)")
        }
    }

    @MainActor
    func testManualRefreshIsThrottledEvenWhenAProviderHasAnError() async {
        let attempts = Attempts()
        let store = makeStore(attempts, error: .timeout)

        let first = await store.refresh(manual: true)
        let second = await store.refresh(manual: true)

        XCTAssertEqual(attempts.count, 1)
        XCTAssertTrue(first)
        XCTAssertFalse(second, "a skipped refresh must not be shown as done")
    }

    @MainActor
    func testReconnectClearsTheShortFailurePause() async throws {
        let attempts = Attempts()
        let store = makeStore(attempts, error: .timeout, restoreDelay: 0.05)

        await store.refresh(manual: false)
        await store.refresh(manual: false)
        XCTAssertEqual(attempts.count, 1)

        store.networkChanged(online: false)
        store.networkChanged(online: true)
        try await Task.sleep(for: .milliseconds(400))

        XCTAssertEqual(attempts.count, 2)
    }

    @MainActor
    func testReconnectDoesNotClearARateLimitCooldown() async throws {
        let attempts = Attempts()
        let store = makeStore(attempts, error: .rateLimited(retryAfter: 600), restoreDelay: 0.05)

        await store.refresh(manual: false)
        store.networkChanged(online: false)
        store.networkChanged(online: true)
        try await Task.sleep(for: .milliseconds(400))

        XCTAssertEqual(attempts.count, 1)
    }

    @MainActor
    func testAutomaticRetriesPauseAfterAnyFailure() async {
        let attempts = Attempts()
        let store = makeStore(attempts, error: .timeout)

        await store.refresh(manual: false)
        await store.refresh(manual: false)
        await store.refresh(manual: false)

        XCTAssertEqual(attempts.count, 1)
    }

    @MainActor
    func testManualRefreshOverridesShortFailureBackoff() async {
        let attempts = Attempts()
        let store = makeStore(attempts, error: .timeout)

        await store.refresh(manual: false)
        await store.refresh(manual: true)

        XCTAssertEqual(attempts.count, 2)
    }

    @MainActor
    func testManualRefreshBypassesARateLimitPause() async {
        let attempts = Attempts()
        let store = makeStore(attempts, error: .rateLimited(retryAfter: 600))

        await store.refresh(manual: false)
        await store.refresh(manual: false)
        XCTAssertEqual(attempts.count, 1)
        XCTAssertNotNil(store.backoffUntil(.claude))

        await store.refresh(manual: true)
        XCTAssertEqual(attempts.count, 2)
    }

    @MainActor
    private func storeSharing(cache: URL, _ attempts: Attempts, error: ProviderError) -> SnapshotStore {
        let settings = SettingsStore(defaults: MemoryDefaults())
        return SnapshotStore(runtimes: [FailingRuntime(attempts: attempts, error: error)], settings: settings, cacheURL: cache)
    }

    private func tempCache() -> URL {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        addTeardownBlock {
            try? FileManager.default.removeItem(at: cache)
            try? FileManager.default.removeItem(at: cache.deletingPathExtension().appendingPathExtension("cooldowns.json"))
        }
        return cache
    }

    @MainActor
    func testRateLimitPauseDoesNotSurviveARestart() async {
        let cache = tempCache()
        let first = Attempts()
        await storeSharing(cache: cache, first, error: .rateLimited(retryAfter: 600)).refresh(manual: false)
        XCTAssertEqual(first.count, 1)

        let second = Attempts()
        await storeSharing(cache: cache, second, error: .rateLimited(retryAfter: 600)).refresh(manual: false)
        XCTAssertEqual(second.count, 1)
    }

    @MainActor
    func testLegacyPersistedCooldownIsIgnoredAndRemoved() async throws {
        let cache = tempCache()
        let legacy = cache.deletingPathExtension().appendingPathExtension("cooldowns.json")
        let future = ["claude": ["until": Date().addingTimeInterval(3600).timeIntervalSinceReferenceDate, "step": 4, "serverRequested": true] as [String: Any]]
        try JSONSerialization.data(withJSONObject: future).write(to: legacy)

        let attempts = Attempts()
        await storeSharing(cache: cache, attempts, error: .timeout).refresh(manual: false)

        XCTAssertEqual(attempts.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
    }

    @MainActor
    func testRateLimitWithoutUsableRetryAfterWaitsFiveMinutes() async throws {
        for retryAfter in [nil, 0] as [TimeInterval?] {
            let store = makeStore(Attempts(), error: .rateLimited(retryAfter: retryAfter))
            let before = Date()
            await store.refresh(manual: true)

            let until = try XCTUnwrap(store.backoffUntil(.claude))
            XCTAssertEqual(until.timeIntervalSince(before), 300, accuracy: 5)
            let message = store.states[.claude]?.error ?? ""
            XCTAssertNotNil(message.range(of: #"^官方暫時限流，約 \d{2}:\d{2} 自動重試$"#, options: .regularExpression), message)
        }
    }

    @MainActor
    func testWakeDoesNotClearARateLimitPause() async throws {
        let attempts = Attempts()
        let store = makeStore(attempts, error: .rateLimited(retryAfter: 600))

        await store.refresh(manual: false)
        store.systemDidWake(delay: 0.05)
        try await Task.sleep(for: .milliseconds(400))

        XCTAssertEqual(attempts.count, 1)
        XCTAssertEqual(store.states[.claude]?.isRateLimited, true)
    }

    @MainActor
    func testAbsurdRetryAfterIsCapped() async throws {
        for retryAfter in [TimeInterval.infinity, 1e12, -30] {
            let store = makeStore(Attempts(), error: .rateLimited(retryAfter: retryAfter))
            let before = Date()
            await store.refresh(manual: true)
            let wait = try XCTUnwrap(store.backoffUntil(.claude)).timeIntervalSince(before)
            XCTAssertTrue(wait > 0 && wait <= 6 * 3600 + 5, "\(retryAfter) -> \(wait)")
        }
    }

    @MainActor
    func testNoUsageDataIsNotRetriedEveryMinute() async throws {
        let attempts = Attempts()
        let store = makeStore(attempts, error: .notAvailable("demo"), restoreDelay: 0.05)

        await store.refresh(manual: false)
        store.networkChanged(online: false)
        store.networkChanged(online: true)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(attempts.count, 1)
        XCTAssertEqual(store.states[.claude]?.isRateLimited, false)
        XCTAssertEqual(store.states[.claude]?.error, "demo")

        await store.refresh(manual: true)
        XCTAssertEqual(attempts.count, 2)
    }

    @MainActor
    func testServerRetryAfterIsHonoured() async throws {
        let store = makeStore(Attempts(), error: .rateLimited(retryAfter: 7200))
        let before = Date()
        await store.refresh(manual: true)

        let until = try XCTUnwrap(store.backoffUntil(.claude))
        XCTAssertEqual(until.timeIntervalSince(before), 7200, accuracy: 5)
    }
}

private struct OkRuntime: ProviderRuntime {
    let id: ProviderID
    let attempts: Attempts
    func fetch() async throws -> [MetricLine] {
        attempts.bump()
        return [MetricLine(id: "5h", label: "5 小時", kind: .session, usedPercent: 10, resetsAt: nil)]
    }
}

final class RefreshIntervalTests: XCTestCase {
    override class func setUp() { AppLanguage.isEnglish = false } // the expected texts are the Chinese ones

    @MainActor
    private func attempts(for id: ProviderID, snapshotAgeMinutes: Double, manual: Bool = false) async -> Int {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        addTeardownBlock { try? FileManager.default.removeItem(at: cache) }
        let cached = [ProviderSnapshot(
            provider: id,
            lines: [MetricLine(id: "5h", label: "5 小時", kind: .session, usedPercent: 10, resetsAt: nil)],
            fetchedAt: Date().addingTimeInterval(-snapshotAgeMinutes * 60)
        )]
        try? JSONEncoder().encode(cached).write(to: cache)
        let counter = Attempts()
        let settings = SettingsStore(defaults: MemoryDefaults())
        settings.refreshMinutes = 5
        let store = SnapshotStore(runtimes: [OkRuntime(id: id, attempts: counter)], settings: settings, cacheURL: cache)
        await store.refresh(manual: manual)
        return counter.count
    }

    @MainActor
    func testClaudeFollowsTheConfiguredInterval() async {
        let tooSoon = await attempts(for: .claude, snapshotAgeMinutes: 3)
        let due = await attempts(for: .claude, snapshotAgeMinutes: 6)
        XCTAssertEqual(tooSoon, 0)
        XCTAssertEqual(due, 1)
    }

    @MainActor
    func testManualRefreshIsNotGatedByCacheAge() async {
        let claude = await attempts(for: .claude, snapshotAgeMinutes: 0.5, manual: true)
        let codex = await attempts(for: .codex, snapshotAgeMinutes: 0.5, manual: true)
        XCTAssertEqual(claude, 1)
        XCTAssertEqual(codex, 1)
    }
}

final class ClaudeStatusLineLimitsTests: XCTestCase {
    override class func setUp() { AppLanguage.isEnglish = false } // the expected texts are the Chinese ones

    func testMapperReadsStatusLineFile() throws {
        let body: [String: Any] = [
            "written_at": 1_800_000_000,
            "rate_limits": [
                "five_hour": ["used_percentage": 23.5, "resets_at": 1_800_010_000],
                "seven_day": ["used_percentage": 140, "resets_at": 1_800_500_000],
            ],
        ]
        let (writtenAt, lines) = try XCTUnwrap(ClaudeMapper.statusLineLimits(body))
        XCTAssertEqual(writtenAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(lines.map(\.id), ["five_hour", "seven_day"])
        XCTAssertEqual(lines[0].usedPercent, 23.5)
        XCTAssertEqual(lines[0].resetsAt, Date(timeIntervalSince1970: 1_800_010_000))
        XCTAssertEqual(lines[1].usedPercent, 100) // clamped
        XCTAssertNil(ClaudeMapper.statusLineLimits(["written_at": 1, "rate_limits": [String: Any]()]))
        XCTAssertNil(ClaudeMapper.statusLineLimits(["rate_limits": body["rate_limits"]!]))
        // Forged values must not reach Int conversions: NaN is dropped, an absurd reset time is ignored.
        let forged = ClaudeMapper.statusLineLimits(["written_at": 1_800_000_000, "rate_limits": [
            "five_hour": ["used_percentage": "nan"],
            "seven_day": ["used_percentage": 3, "resets_at": "1e300"],
        ]])
        XCTAssertEqual(forged?.lines.map(\.id), ["seven_day"])
        XCTAssertNil(forged?.lines.first?.resetsAt)
        XCTAssertNil(ClaudeMapper.statusLineLimits(["written_at": "1e300", "rate_limits": body["rate_limits"]!]))
    }

    @MainActor
    func testNewerFileUpdatesClaudeWithoutCallingTheAPI() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let cache = dir.appendingPathComponent("snapshots.json")
        let limits = dir.appendingPathComponent("limits.json")
        let old = Date().addingTimeInterval(-20 * 60)
        try JSONEncoder().encode([ProviderSnapshot(provider: .claude, lines: [
            MetricLine(id: "five_hour", label: "5H", kind: .session, usedPercent: 90, resetsAt: nil),
            MetricLine(id: "weekly_fable", label: "Fable · 7D", kind: .weekly, usedPercent: 5, resetsAt: nil),
        ], fetchedAt: old)]).write(to: cache)
        let written = Date().addingTimeInterval(-30).timeIntervalSince1970
        try JSONSerialization.data(withJSONObject: [
            "written_at": written,
            "rate_limits": ["five_hour": ["used_percentage": 12, "resets_at": written + 3600]],
        ]).write(to: limits)

        let counter = Attempts()
        let settings = SettingsStore(defaults: MemoryDefaults())
        settings.refreshMinutes = 5
        let store = SnapshotStore(runtimes: [OkRuntime(id: .claude, attempts: counter)], settings: settings,
                                  cacheURL: cache, claudeLimitsURL: limits)
        await store.refresh(manual: false)

        XCTAssertEqual(counter.count, 0)
        let snap = try XCTUnwrap(store.states[.claude]?.snapshot)
        XCTAssertEqual(snap.lines.map(\.id), ["five_hour", "weekly_fable"])
        XCTAssertEqual(snap.lines[0].usedPercent, 12)
        XCTAssertEqual(snap.lines[1].usedPercent, 5)
        XCTAssertEqual(snap.fetchedAt.timeIntervalSince1970, written, accuracy: 0.001)
        XCTAssertEqual(snap.lastAPIFetch.timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 0.001)

        // A current file stretches the API interval from 5 to 30 min: 20 min since the last API read (above) was
        // not due, 60 min is.
        var stale = try XCTUnwrap(store.states[.claude])
        stale.snapshot?.apiFetchedAt = Date().addingTimeInterval(-60 * 60)
        XCTAssertTrue(store.shouldFetch(.claude, state: stale, manual: false, now: Date()))
    }

    func testStaleStatusLineWindowsAreIgnored() {
        let now = Date()
        func line(_ used: Double, resetIn: TimeInterval?) -> MetricLine {
            MetricLine(id: "seven_day", label: "7D", kind: .weekly, usedPercent: used, resetsAt: resetIn.map { now.addingTimeInterval($0) })
        }
        let current = [line(3, resetIn: 7 * 86400)]
        let pick = { (f: MetricLine) in SnapshotStore.currentStatusLineWindows([f], over: current, now: now).first?.usedPercent }

        XCTAssertNil(pick(line(94, resetIn: -120)))                 // window already reset
        XCTAssertNil(pick(line(94, resetIn: 3 * 86400)))            // older window than the API's
        XCTAssertEqual(pick(line(1, resetIn: 7 * 86400 + 30)), 3)   // same window, idle session lags: keep higher
        XCTAssertEqual(pick(line(8, resetIn: 7 * 86400 - 30)), 8)   // same window, newer usage
        XCTAssertEqual(SnapshotStore.currentStatusLineWindows([line(5, resetIn: 3600)], over: [], now: now).first?.usedPercent, 5)
    }

    @MainActor
    func testStaleFileDoesNotOverwriteFreshAPIData() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let cache = dir.appendingPathComponent("snapshots.json")
        let limits = dir.appendingPathComponent("limits.json")
        let reset = Date().addingTimeInterval(7 * 86400)
        try JSONEncoder().encode([ProviderSnapshot(provider: .claude, lines: [
            MetricLine(id: "seven_day", label: "7D", kind: .weekly, usedPercent: 2, resetsAt: reset),
        ], fetchedAt: Date().addingTimeInterval(-60))]).write(to: cache)
        let now = Date().timeIntervalSince1970
        try JSONSerialization.data(withJSONObject: [
            "written_at": now,
            "rate_limits": ["seven_day": ["used_percentage": 94, "resets_at": now - 300]],
        ]).write(to: limits)

        let settings = SettingsStore(defaults: MemoryDefaults())
        let store = SnapshotStore(runtimes: [OkRuntime(id: .claude, attempts: Attempts())], settings: settings,
                                  cacheURL: cache, claudeLimitsURL: limits)
        store.applyClaudeStatusLineLimits()

        XCTAssertEqual(store.states[.claude]?.snapshot?.lines.first?.usedPercent, 2)
    }
}

private final class ScriptedRuntime: ProviderRuntime, @unchecked Sendable {
    let id = ProviderID.claude
    var next: ProviderError?
    init(_ first: ProviderError?) { next = first }
    func fetch() async throws -> [MetricLine] {
        if let next { throw next }
        return [MetricLine(id: "5h", label: "5 小時", kind: .session, usedPercent: 10, resetsAt: nil)]
    }
}

final class ExpiredLoginTests: XCTestCase {
    override class func setUp() { AppLanguage.isEnglish = false } // the expected texts are the Chinese ones

    /// Learning that the login expired during a 429 pause must not leave the renewed login waiting for that pause.
    @MainActor
    func testAnExpiredLoginEndsTheRateLimitPause() async throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        addTeardownBlock { try? FileManager.default.removeItem(at: cache) }
        let runtime = ScriptedRuntime(.rateLimited(retryAfter: 7200))
        let store = SnapshotStore(runtimes: [runtime], settings: SettingsStore(defaults: MemoryDefaults()), cacheURL: cache)
        await store.refresh(manual: false)
        XCTAssertEqual(store.states[.claude]?.isRateLimited, true)
        XCTAssertEqual(store.states[.claude]?.loginExpired, false)

        runtime.next = .unauthorized("demo")
        await store.refresh(manual: true)
        let expired = try XCTUnwrap(store.states[.claude])
        XCTAssertTrue(expired.loginExpired)
        XCTAssertFalse(expired.isRateLimited)
        XCTAssertFalse(store.shouldFetch(.claude, state: expired, manual: false, now: Date()))
        XCTAssertTrue(store.shouldFetch(.claude, state: expired, manual: false, now: Date().addingTimeInterval(61)))

        runtime.next = .rateLimited(retryAfter: 7200)
        await store.refreshNow(.claude)
        runtime.next = .notLoggedIn("demo")
        await store.refreshNow(.claude)
        XCTAssertNil(store.backoffUntil(.claude))

        runtime.next = nil
        await store.refreshNow(.claude)
        XCTAssertEqual(store.states[.claude]?.loginExpired, false)
        XCTAssertNil(store.states[.claude]?.error)
    }
}
