import Combine
import Foundation

public struct ProviderState: Sendable {
    public var snapshot: ProviderSnapshot?
    public var failure: Bilingual?
    public var error: String? { failure?.text }
    public var isRefreshing = false
    /// The last try failed because the login expired or was rejected.
    public internal(set) var loginExpired = false
    /// Pause for automatic refreshes after a 429 or a "no usage data" answer; in memory, so a restart or a manual
    /// refresh retries, and reconnect/wake don't clear it.
    var backoffUntil: Date?
    var backoffIsRateLimit = false
    /// Short pause after any other failure so a flaky connection isn't hammered; manual refresh may override it.
    var retryAfter: Date?
    /// When either pause began. A time in the future means the clock was set back since, so the pause no longer counts.
    var pausedAt: Date?

    public init() {}
    public var isStale: Bool { error != nil && snapshot != nil }

    /// True during a 429 pause; refreshing sooner only prolongs the limit.
    public var isRateLimited: Bool { backoffIsRateLimit && (backoffUntil ?? .distantPast) > Date() }

    /// The failure reason to show next to cached numbers, so a stale card never fails silently.
    /// Hidden while offline (the offline note covers it) and when there is no snapshot (the error is the card's main text).
    public func staleErrorMessage(isOffline: Bool) -> String? {
        guard snapshot != nil, !isOffline else { return nil }
        return error
    }
}

/// Stale-while-revalidate snapshot store:
/// cached values show instantly, refresh runs automatically on a `.common` RunLoop timer + wakeup check,
/// and failures never wipe data.
@MainActor
public final class SnapshotStore: ObservableObject {
    @Published public private(set) var states: [ProviderID: ProviderState] = [:]
    @Published public private(set) var carouselTick: Int = 0
    @Published public private(set) var isOnline = true
    @Published public private(set) var serviceIncidents: [ProviderID: ServiceIncident] = [:]

    public static let manualThrottle: TimeInterval = 15
    public static let providerTimeout: TimeInterval = 120
    /// Same as CodexBar / OpenUsage: the endpoint often sends `Retry-After: 0`, and retrying sooner prolongs the limit.
    static let rateLimitPause: TimeInterval = 5 * 60
    /// Caps a server `Retry-After` so a bogus or huge value can't stop automatic refreshes for good.
    static let maxRateLimitPause: TimeInterval = 6 * 3600
    static let failureBackoff: TimeInterval = 60
    /// While Claude's status line file is current, the API is only needed for what the file lacks (scoped model limits, extra usage).
    static let claudeAPIIntervalWithStatusLine: TimeInterval = 30 * 60

    static let serviceStatusInterval: TimeInterval = 5 * 60

    static func rateLimitMessage(until: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return L("官方暫時限流，約 \(f.string(from: until)) 自動重試", "Rate limited by the provider, retrying around \(f.string(from: until))")
    }

    nonisolated static let defaultCacheURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("QuotaBar/snapshots.json")

    private let runtimes: [ProviderRuntime]
    private let settings: SettingsStore
    private let cacheURL: URL
    public let history: QuotaHistoryStore
    private let scanLocalMetadata: Bool
    private let claudeLimitsURL: URL?
    private var claudeLimitsWrittenAt: Date?
    private var claudeLimitsModified: Date?
    private var refreshTimer: Timer?
    private var carouselTimer: Timer?
    private var lastCarouselTick = Date()
    private var lastPlanLookup = Date.distantPast
    private var lastManualRefresh: Date?
    private let network: NetworkMonitoring?
    private let fetchIncident: (@Sendable (ProviderID) async -> ServiceIncident?)?
    private var lastServiceCheck: Date?
    private let networkRestoreDelay: TimeInterval
    private var pendingNetworkRefresh: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    public init(runtimes: [ProviderRuntime] = ProviderCatalog.all(), settings: SettingsStore, cacheURL: URL? = nil,
                network: NetworkMonitoring? = nil, networkRestoreDelay: TimeInterval = 2, claudeLimitsURL: URL? = nil,
                fetchIncident: (@Sendable (ProviderID) async -> ServiceIncident?)? = nil) {
        self.fetchIncident = fetchIncident
        self.runtimes = runtimes
        self.settings = settings
        self.network = network
        self.networkRestoreDelay = networkRestoreDelay
        self.scanLocalMetadata = (cacheURL == nil)
        self.claudeLimitsURL = claudeLimitsURL ?? (cacheURL == nil
            ? ClaudeStatusLineBridge().limitsURL
            : nil)
        self.cacheURL = cacheURL ?? Self.defaultCacheURL
        // History lives in Application Support (not Caches) so the OS doesn't purge it; tests derive it from their own cache file so runs never share it.
        self.history = QuotaHistoryStore(url: cacheURL.map { $0.appendingPathExtension("history.json") }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("QuotaBar/quota-history.json"))
        for r in runtimes { states[r.id] = ProviderState() }
        loadCache()
        // Left behind by versions that persisted 429 cooldowns across restarts.
        try? FileManager.default.removeItem(at: self.cacheURL.deletingPathExtension().appendingPathExtension("cooldowns.json"))

        settings.$refreshMinutes
            .removeDuplicates()
            .sink { [weak self] m in self?.scheduleRefreshTimer(minutes: m) }
            .store(in: &cancellables)

        network?.start { [weak self] online in
            MainActor.assumeIsolated { self?.networkChanged(online: online) }
        }

        settings.$serviceStatusEnabled.removeDuplicates().map { _ in }.dropFirst()
            .merge(with: settings.$trackedProviders.removeDuplicates().map { _ in }.dropFirst())
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.lastServiceCheck = nil
                Task { await self?.refreshServiceStatus() }
            }
            .store(in: &cancellables)

        settings.$carouselSeconds
            .removeDuplicates()
            .sink { [weak self] s in self?.scheduleCarouselTimer(seconds: s) }
            .store(in: &cancellables)
    }

    public var trackedProviders: [ProviderID] {
        runtimes.map(\.id).filter(settings.isTracked)
    }

    public var panelProviders: [ProviderID] {
        runtimes.map(\.id).filter(settings.isShownInPanel)
    }

    public var menuBarProviders: [ProviderID] {
        runtimes.map(\.id).filter(settings.isShownInMenuBar)
    }

    public func providers(on target: StripTarget) -> [ProviderID] {
        runtimes.map(\.id).filter { settings.isShown($0, on: target) }
    }

    public var lastUpdated: Date? {
        states.values.compactMap(\.snapshot?.fetchedAt).max()
    }

    public var isRefreshing: Bool { states.values.contains(where: \.isRefreshing) }

    private func scheduleRefreshTimer(minutes: Int) {
        refreshTimer?.invalidate()
        // Also re-reads Claude's status line file (mtime check only) on each tick. Check every 30s whether any tracked provider's persisted `fetchedAt` has reached `refreshMinutes`.
        // Because `fetchedAt` is saved on disk, restarting the app never resets or prematurely triggers API calls.
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh(manual: false) }
        }
        t.tolerance = 5 // lets macOS wake the CPU once for several timers
        RunLoop.main.add(t, forMode: .common)
        refreshTimer = t
    }

    /// Tracks connectivity. Going offline pauses automatic fetches; coming back online re-checks for due providers
    /// after a short debounce (Wi-Fi often reports "satisfied" a moment before requests actually succeed).
    /// Never fetches more than `refresh()` already would: providers whose cache is still fresh are skipped unless their last try failed.
    func networkChanged(online: Bool) {
        isOnline = online
        debugLog("network online=\(online)")
        pendingNetworkRefresh?.cancel()
        guard online else {
            // Can't be confirmed any more; ask again as soon as the network is back.
            lastServiceCheck = nil
            if !serviceIncidents.isEmpty { serviceIncidents = [:] }
            return
        }
        clearFailurePauses()
        scheduleDelayedRefresh(after: networkRestoreDelay)
    }

    /// Called after the Mac wakes from sleep: the network is usually not ready yet, so wait before checking.
    public func systemDidWake(delay: TimeInterval = 4) {
        debugLog("system wake")
        pendingNetworkRefresh?.cancel()
        clearFailurePauses()
        scheduleDelayedRefresh(after: delay)
    }

    /// Failures before a reconnect or wake were most likely the network's fault, so the short pause is dropped.
    /// A 429 pause is kept: reconnecting doesn't lift the server's limit.
    private func clearFailurePauses() {
        for id in states.keys { states[id]?.retryAfter = nil }
    }

    private func scheduleDelayedRefresh(after delay: TimeInterval) {
        pendingNetworkRefresh = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.refresh(manual: false)
        }
    }

    private func scheduleCarouselTimer(seconds: Int) {
        carouselTimer?.invalidate()
        let interval = TimeInterval(max(seconds, 2))
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // Every tick redraws all surfaces; without a carousel only the time-based reset colours need it.
                guard self.settings.showsCarousel || Date().timeIntervalSince(self.lastCarouselTick) >= 60 else { return }
                self.lastCarouselTick = Date()
                self.carouselTick &+= 1
            }
        }
        t.tolerance = interval * 0.1
        RunLoop.main.add(t, forMode: .common)
        carouselTimer = t
    }

    /// The refresh rules, in one place:
    /// - Automatic: never while offline; a provider is due once its last success is older than
    ///   the user interval (Claude: 30 min while its status line file is current, since that file already supplies
    ///   5H/7D) or its last try failed; skipped during a 429 pause or the short pause after any other failure.
    /// - Manual: overrides cache age and both pauses; at most one manual refresh per `manualThrottle`.
    /// - Connectivity restored / wake: one automatic pass after clearing the short failure pause (429 pauses stay).
    func shouldFetch(_ id: ProviderID, state s: ProviderState, manual: Bool, now: Date) -> Bool {
        guard settings.isTracked(id), !s.isRefreshing else { return false }
        if manual {
            return true
        }
        if (s.pausedAt ?? .distantPast) <= now.addingTimeInterval(60) {
            guard (s.backoffUntil ?? .distantPast) <= now else { return false }
            guard (s.retryAfter ?? .distantPast) <= now else { return false }
        }
        if s.error != nil { return true } // The last try failed and its pause is over: a fresh cache must not delay the retry
        guard let lastAPI = s.snapshot?.lastAPIFetch else { return true } // Never fetched before
        var requiredAge = TimeInterval(settings.refreshMinutes * 60)
        if id == .claude, let written = claudeLimitsWrittenAt, now.timeIntervalSince(written) < requiredAge {
            requiredAge = max(requiredAge, Self.claudeAPIIntervalWithStatusLine)
        }
        let age = now.timeIntervalSince(lastAPI)
        return age >= requiredAge || age < -60 // a time in the future: the clock was set back since
    }

    /// Refreshes the providers that are due under the rules in `shouldFetch`; false when nothing was asked for.
    @discardableResult
    public func refresh(manual: Bool = false) async -> Bool {
        applyClaudeStatusLineLimits()
        if !manual, !isOnline { return false }
        let now = Date()
        if manual {
            if let last = lastManualRefresh, abs(now.timeIntervalSince(last)) < Self.manualThrottle { return false }
            lastManualRefresh = now
        }

        Task { await self.refreshServiceStatus(now: now) } // separate, so a slow status page never delays quotas

        let due = runtimes.filter { r in
            guard let s = states[r.id] else { return false }
            return shouldFetch(r.id, state: s, manual: manual, now: now)
        }
        debugLog("refresh manual=\(manual) online=\(isOnline) due=\(due.map { $0.id.rawValue })")
        guard !due.isEmpty else {
            if scanLocalMetadata {
                Task { await self.refreshLocalMetadata(automatic: !manual) }
            }
            return false
        }
        for r in due { states[r.id]?.isRefreshing = true }

        await withTaskGroup(of: (ProviderID, Result<ProviderFetchResult, Error>).self) { group in
            for r in due {
                group.addTask { (r.id, await Self.runWithTimeout(r)) }
            }
            for await (id, result) in group { apply(id, result, localSpend: nil) }
        }
        saveCache()
        if scanLocalMetadata {
            Task { await self.refreshLocalMetadata(automatic: !manual) }
        }
        return true
    }

    /// Re-reads the status pages of tracked providers every `serviceStatusInterval`; an unreadable page clears its incident.
    func refreshServiceStatus(now: Date = Date()) async {
        guard let fetchIncident else { return }
        var found: [ProviderID: ServiceIncident] = [:]
        if settings.serviceStatusEnabled {
            guard isOnline else { return }
            if let last = lastServiceCheck, abs(now.timeIntervalSince(last)) < Self.serviceStatusInterval { return }
            lastServiceCheck = now
            for id in trackedProviders where settings.isTracked(id) { found[id] = await fetchIncident(id) }
            // Went offline, was switched off or was asked again while waiting: this answer no longer counts.
            guard lastServiceCheck == now else { return }
        }
        if found != serviceIncidents { serviceIncidents = found } // every publish redraws the menu bar
    }

    /// Uses the limits Claude Code's status line last saw when they are newer than our snapshot, so the card stays
    /// current without calling the rate-limited usage endpoint. Windows the file lacks (e.g. scoped model limits) keep
    /// their last API values; a 429 pause stays in place but no longer shows as an error.
    func applyClaudeStatusLineLimits() {
        guard settings.isTracked(.claude), let url = claudeLimitsURL,
              let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
              modified != claudeLimitsModified else { return }
        claudeLimitsModified = modified
        guard let body = Parse.object(try? Data(contentsOf: url)),
              let (writtenAt, fileLines) = ClaudeMapper.statusLineLimits(body),
              writtenAt <= Date().addingTimeInterval(60)
        else { return }
        var s = states[.claude] ?? ProviderState()
        let old = s.snapshot
        let fresh = Self.currentStatusLineWindows(fileLines, over: old?.lines ?? [], now: Date())
        // A file holding only stale windows says nothing current, so it must not stretch the API interval either.
        guard !fresh.isEmpty else { return }
        claudeLimitsWrittenAt = writtenAt
        guard writtenAt > (old?.fetchedAt ?? .distantPast) else { return }
        var lines = old?.lines.map { line in fresh.first { $0.id == line.id } ?? line } ?? []
        lines += fresh.filter { f in !lines.contains { $0.id == f.id } }
        s.snapshot = ProviderSnapshot(provider: .claude, lines: lines, fetchedAt: writtenAt, planName: old?.planName,
                                      extraUsageText: old?.extraUsageText, localSpend: old?.localSpend,
                                      windowSpend: old?.windowSpend)
        s.snapshot?.apiFetchedAt = old?.lastAPIFetch ?? .distantPast // never read the API yet: due right away
        s.failure = nil
        s.loginExpired = false
        states[.claude] = s
        if let snap = s.snapshot { history.record(snap) }
        saveCache()
    }

    /// `written_at` is when a Claude Code session redrew its status line, not when it last saw the limits: an idle
    /// session keeps writing the numbers it saw hours ago. Per window, drop values from an already-reset or older
    /// window, and within the same window keep the higher usage (it only grows until the reset).
    nonisolated static func currentStatusLineWindows(_ fresh: [MetricLine], over old: [MetricLine], now: Date) -> [MetricLine] {
        let sameWindow: TimeInterval = 10 * 60 // reset times from the file and the API differ by rounding only
        return fresh.compactMap { f in
            if let reset = f.resetsAt, reset <= now { return nil }
            guard let o = old.first(where: { $0.id == f.id }), let oReset = o.resetsAt, let fReset = f.resetsAt,
                  oReset > now else { return f }
            if fReset < oReset - sameWindow { return nil }
            if fReset <= oReset + sameWindow, o.usedPercent > f.usedPercent { return o }
            return f
        }
    }

    /// Re-runs one provider immediately, bypassing the refresh interval. Only meant for local-only providers
    /// (OpenCode reads its own database), e.g. after the user changes its quota settings.
    public func refreshNow(_ id: ProviderID) async {
        guard let runtime = runtimes.first(where: { $0.id == id }), settings.isTracked(id),
              states[id]?.isRefreshing != true else { return }
        states[id]?.isRefreshing = true
        let result = await Self.runWithTimeout(runtime)
        apply(id, result, localSpend: nil)
        saveCache()
        if scanLocalMetadata { await refreshLocalMetadata() }
    }

    /// Updates offline local token spend and locally readable plan names on cached snapshots without hitting remote APIs.
    public func refreshLocalMetadata(automatic: Bool = false) async {
        var anyChanged = false
        for id in trackedProviders where states[id]?.snapshot != nil {
            let spend = await LocalUsageScanner.shared.scan(provider: id, automatic: automatic, saved: states[id]?.snapshot?.localSpend)
            // Read after the scan: a fetch may have replaced the snapshot meanwhile and must not be overwritten.
            guard var snap = states[id]?.snapshot else { continue }
            var changed = false
            if snap.localSpend != spend {
                snap.localSpend = spend
                changed = true
            }
            // Starts a keychain helper process: once per hour is enough when the login doesn't say the plan.
            if id == .claude, snap.planName == nil, !automatic || abs(lastPlanLookup.timeIntervalSinceNow) >= 3600 {
                lastPlanLookup = Date()
                if let plan = ClaudeAuthStore(credentials: SystemCredentialSource()).credentialsInfo()?.planName {
                    snap.planName = plan
                    changed = true
                }
            }
            if id == .antigravity, snap.planName == nil, snap.lines.contains(where: { $0.id == "argon-weekly" }) {
                snap.planName = "Pro"
                changed = true
            }
            if changed {
                states[id]?.snapshot = snap
                anyChanged = true
            }
        }
        if anyChanged { saveCache() }
    }

    private func apply(_ id: ProviderID, _ result: Result<ProviderFetchResult, Error>, localSpend: LocalSpendSummary?) {
        var s = states[id] ?? ProviderState()
        s.isRefreshing = false
        s.loginExpired = false
        switch result {
        case .success(let fetched):
            s.snapshot = ProviderSnapshot(
                provider: id,
                lines: fetched.lines,
                planName: fetched.planName ?? s.snapshot?.planName,
                extraUsageText: fetched.extraUsageText,
                localSpend: localSpend ?? s.snapshot?.localSpend,
                windowSpend: fetched.windowSpend
            )
            if let snap = s.snapshot { history.record(snap) }
            s.failure = nil
            s.backoffUntil = nil
            s.retryAfter = nil
        case .failure(let error):
            s.failure = Bilingual(error.localizedDescription) // keep last good snapshot
            s.pausedAt = Date()
            if var existing = s.snapshot, let localSpend {
                existing.localSpend = localSpend
                s.snapshot = existing
            }
            if case ProviderError.rateLimited(let retryAfter) = error {
                let wait = retryAfter.flatMap { $0.isFinite && $0 > 0 ? min($0, Self.maxRateLimitPause) : nil }
                    ?? Self.rateLimitPause
                let until = Date().addingTimeInterval(wait)
                s.backoffUntil = until
                s.backoffIsRateLimit = true
                s.retryAfter = nil
                s.failure = Bilingual(Self.rateLimitMessage(until: until))
            } else if case ProviderError.notAvailable = error {
                // Retrying won't change the answer until the account does; check again once per refresh interval.
                s.backoffUntil = Date().addingTimeInterval(max(TimeInterval(settings.refreshMinutes * 60), Self.rateLimitPause))
                s.backoffIsRateLimit = false
                s.retryAfter = nil
            } else {
                switch error as? ProviderError {
                case .unauthorized, .notLoggedIn:
                    // A 429 pause belongs to the login that just ended; a renewed one must not wait for it.
                    if case ProviderError.unauthorized = error { s.loginExpired = true }
                    s.backoffUntil = nil
                    s.backoffIsRateLimit = false
                default: break
                }
                s.retryAfter = Date().addingTimeInterval(Self.failureBackoff)
            }
        }
        states[id] = s
    }

    nonisolated static func runWithTimeout(_ runtime: ProviderRuntime) async -> Result<ProviderFetchResult, Error> {
        await withTaskGroup(of: Result<ProviderFetchResult, Error>?.self) { group in
            group.addTask {
                do { return .success(try await runtime.fetchResult()) } catch { return .failure(error) }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(providerTimeout))
                return Task.isCancelled ? nil : .failure(ProviderError.timeout)
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .failure(ProviderError.timeout)
        }
    }

    // MARK: - Cache

    private func loadCache() {
        guard let data = try? Data(contentsOf: cacheURL),
              let snaps = try? JSONDecoder().decode([ProviderSnapshot].self, from: data) else { return }
        for s in snaps where states[s.provider] != nil { states[s.provider]?.snapshot = s }
    }

    private func saveCache() {
        let snaps = states.values.compactMap(\.snapshot)
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(snaps).write(to: cacheURL, options: .atomic)
    }

    // Test & Docs preview hooks
    func backoffUntil(_ id: ProviderID) -> Date? { states[id]?.backoffUntil }

    public func populateShowcaseData() {
        let now = Date()
        states[.claude]?.snapshot = ProviderSnapshot(
            provider: .claude,
            lines: [
                MetricLine(id: "5h", label: "5H", kind: .session, usedPercent: 28, resetsAt: now.addingTimeInterval(3 * 3600 + 18 * 60)),
                MetricLine(id: "7d", label: "7D", kind: .weekly, usedPercent: 14, resetsAt: now.addingTimeInterval(5 * 86400 + 12 * 3600)),
            ],
            fetchedAt: now,
            planName: "Max 5x",
            localSpend: LocalSpendSummary(todayCostUSD: 18.40, todayTokens: 2_450_000, weekCostUSD: 96.20, weekTokens: 13_700_000, monthCostUSD: 342.80, monthTokens: 48_900_000)
        )
        states[.codex]?.snapshot = ProviderSnapshot(
            provider: .codex,
            lines: [
                MetricLine(id: "5h", label: "5H", kind: .session, usedPercent: 62, resetsAt: now.addingTimeInterval(2 * 3600 + 40 * 60)),
                MetricLine(id: "7d", label: "7D", kind: .weekly, usedPercent: 45, resetsAt: now.addingTimeInterval(4 * 86400 + 6 * 3600)),
            ],
            fetchedAt: now,
            planName: "Plus",
            extraUsageText: Bilingual(L("點數餘額 $12.80 · 320 點", "Credits $12.80 · 320 left")),
            localSpend: LocalSpendSummary(todayCostUSD: 6.20, todayTokens: 1_120_000, weekCostUSD: 31.40, weekTokens: 5_900_000, monthCostUSD: 118.50, monthTokens: 21_400_000)
        )
        states[.opencode]?.snapshot = ProviderSnapshot(
            provider: .opencode,
            lines: [],
            fetchedAt: now,
            planName: L("本機花費", "Local spend"),
            localSpend: LocalSpendSummary(todayCostUSD: 5.11, todayTokens: 1_200_000, weekCostUSD: 12.40, weekTokens: 3_100_000, monthCostUSD: 38.20, monthTokens: 9_800_000)
        )
        states[.antigravity]?.snapshot = ProviderSnapshot(
            provider: .antigravity,
            lines: [
                MetricLine(id: "gemini-5h", label: "Gemini · 5H", kind: .session, pool: "gemini", usedPercent: 18, resetsAt: now.addingTimeInterval(42 * 60)),
                MetricLine(id: "gemini-weekly", label: "Gemini · 7D", kind: .weekly, pool: "gemini", usedPercent: 14, resetsAt: now.addingTimeInterval(6 * 86400 + 4 * 3600)),
                MetricLine(id: "3p-5h", label: "Claude/GPT · 5H", kind: .session, pool: "3p", usedPercent: 32, resetsAt: now.addingTimeInterval(2 * 3600 + 15 * 60)),
                MetricLine(id: "3p-weekly", label: "Claude/GPT · 7D", kind: .weekly, pool: "3p", usedPercent: 47, resetsAt: now.addingTimeInterval(6 * 86400 + 4 * 3600)),
                MetricLine(id: "argon-weekly", label: "Argon · 7D", kind: .weekly, pool: "argon", usedPercent: 77, resetsAt: now.addingTimeInterval(6 * 86400 + 19 * 3600)),
            ],
            fetchedAt: now,
            planName: "Pro",
            localSpend: LocalSpendSummary(todayCostUSD: 24.60, todayTokens: 4_850_000, weekCostUSD: 96.40, weekTokens: 18_900_000, monthCostUSD: 412.90, monthTokens: 82_300_000)
        )
    }
}
