import Foundation

public enum ProviderID: String, Codable, CaseIterable, Sendable, Identifiable {
    case claude, codex, antigravity, opencode
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .opencode: "OpenCode"
        }
    }

    public var shortName: String {
        switch self {
        case .claude: "C"
        case .codex: "X"
        case .antigravity: "A"
        case .opencode: "O"
        }
    }
}

public enum WindowKind: String, Codable, Sendable {
    case session, weekly
}

/// One normalized usage meter (OpenUsage's "MetricLine" idea): every provider maps into this shape.
public struct MetricLine: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let label: String
    public let kind: WindowKind
    /// Optional pool name (Antigravity: "gemini" / "3p").
    public let pool: String?
    /// 0...100
    public let usedPercent: Double
    public let resetsAt: Date?
    public let periodSeconds: TimeInterval

    public init(id: String, label: String, kind: WindowKind, pool: String? = nil,
                usedPercent: Double, resetsAt: Date?, periodSeconds: TimeInterval? = nil) {
        self.id = id
        self.label = label
        self.kind = kind
        self.pool = pool
        self.usedPercent = min(max(usedPercent, 0), 100)
        self.resetsAt = resetsAt
        self.periodSeconds = periodSeconds ?? (kind == .session ? 5 * 3600 : 7 * 86400)
    }

    /// Remaining quota percentage (0...100).
    public var remainingPercent: Double {
        max(0, 100.0 - usedPercent)
    }

    /// A rolling window with no usage yet (for Antigravity 5H pools, 0% used means "Quota available").
    public var isNotStarted: Bool {
        guard usedPercent == 0, kind == .session else { return false }
        return resetsAt == nil || pool != nil
    }

    /// The window has ended and the numbers of the next one are not here yet.
    public func isWaitingForNewWindow(now: Date = Date()) -> Bool {
        !isNotStarted && (resetsAt.map { $0 <= now } ?? false)
    }

    /// Fraction (0...1) of the current window's time period that has already elapsed.
    /// Used to draw the "even-pace time tick" on the progress bar when `usedPercent > 0`.
    public func timeElapsedFraction(now: Date = Date()) -> Double? {
        guard let resetsAt, usedPercent > 0, periodSeconds > 0 else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)
        let elapsed = 1.0 - (remaining / periodSeconds)
        guard elapsed >= 0.02, elapsed <= 0.99 else { return nil }
        return min(max(elapsed, 0), 1)
    }

    /// Seconds until the quota is used up at the average pace of this window; nil when it lasts until the reset.
    func secondsToExhaustion(now: Date) -> TimeInterval? {
        guard let resetsAt, usedPercent > 0, periodSeconds > 0 else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)
        let elapsed = periodSeconds - remaining
        guard remaining > 0, elapsed > 0 else { return nil }
        let left = (100 - usedPercent) / (usedPercent / elapsed)
        return left <= remaining ? left : nil
    }

    /// Duration as "2d 3h" / "1h 20m" / "45m" (at least one minute).
    public static func durationText(_ seconds: TimeInterval) -> String {
        let s = max(60, Int(seconds.rounded()))
        let h = s / 3600
        return h >= 24 ? "\(h / 24)d \(h % 24)h" : (h > 0 ? "\(h)h \(s % 3600 / 60)m" : "\(s / 60)m")
    }

    /// Burn-rate projection text: estimates spare percentage at reset or time until exhaustion.
    public func projectionText(now: Date = Date()) -> (text: String, isWarning: Bool)? {
        guard let resetsAt, usedPercent > 0, periodSeconds > 0 else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)
        guard remaining > 60 else { return nil }
        let elapsed = 1.0 - (remaining / periodSeconds)
        guard elapsed >= 0.05, elapsed < 1.0 else { return nil }

        if let left = secondsToExhaustion(now: now) {
            return (L("~\(Self.durationText(left)) 後耗盡", "Runs out in ~\(Self.durationText(left))"), true)
        } else {
            let spare = max(0, Int((100.0 - usedPercent / elapsed).rounded()))
            return (L("預計剩 ~\(spare)%", "~\(spare)% left at reset"), false)
        }
    }
}

/// Summary of local token usage and estimated API-equivalent USD value over Today, the last 7 days (Week), and 30 days (Month).
public struct ModelSpendBreakdown: Codable, Sendable, Equatable, Identifiable {
    public var id: String { (vendor ?? "") + "|" + model }
    public let model: String
    /// Which company's API served it (OpenCode only; raw `providerID`, e.g. "anthropic").
    public let vendor: String?
    public let todayCostUSD: Double
    public let todayTokens: Int
    public let weekCostUSD: Double
    public let weekTokens: Int
    public let monthCostUSD: Double
    public let monthTokens: Int

    public init(
        model: String,
        vendor: String? = nil,
        todayCostUSD: Double = 0,
        todayTokens: Int = 0,
        weekCostUSD: Double = 0,
        weekTokens: Int = 0,
        monthCostUSD: Double = 0,
        monthTokens: Int = 0
    ) {
        self.model = model
        self.vendor = vendor
        self.todayCostUSD = todayCostUSD
        self.todayTokens = todayTokens
        self.weekCostUSD = weekCostUSD
        self.weekTokens = weekTokens
        self.monthCostUSD = monthCostUSD
        self.monthTokens = monthTokens
    }
}

public struct ProjectSpend: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    /// Folder name of the working directory (never the full path).
    public let name: String
    public let weekCostUSD: Double
    public let monthCostUSD: Double
    public let monthTokens: Int

    public init(name: String, weekCostUSD: Double = 0, monthCostUSD: Double, monthTokens: Int) {
        self.name = name
        self.weekCostUSD = weekCostUSD
        self.monthCostUSD = monthCostUSD
        self.monthTokens = monthTokens
    }
}

public struct DailyUsageItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String { date }
    public let date: String // "yyyy-MM-dd"
    public let tokens: Int
    public let costUSD: Double

    public init(date: String, tokens: Int, costUSD: Double) {
        self.date = date
        self.tokens = tokens
        self.costUSD = costUSD
    }
}

public struct LocalSpendSummary: Codable, Sendable, Equatable {
    public let todayCostUSD: Double
    public let todayTokens: Int
    public let weekCostUSD: Double
    public let weekTokens: Int
    public let monthCostUSD: Double
    public let monthTokens: Int
    public let models: [ModelSpendBreakdown]
    public let dailyHistory: [DailyUsageItem]
    /// Last 7 local days × 24 hours, oldest day first and today last: index = day * 24 + hour. Empty when unknown.
    public let hourlyTokens: [Int]
    /// Same grid as `hourlyTokens`, counting assistant replies (one per usage record).
    public let hourlyRequests: [Int]
    /// Local day ("yyyy-MM-dd") the grids' last row stands for; summaries are cached, so it can be before today.
    public let hourlyAnchorDay: String?
    /// 30-day tokens spent by sub-agents (Claude `isSidechain`).
    public let sidechainTokens: Int
    public let projects: [ProjectSpend]
    /// 30-day net saving from prompt caching.
    public let cacheSavedUSD: Double

    public init(
        todayCostUSD: Double,
        todayTokens: Int,
        weekCostUSD: Double = 0,
        weekTokens: Int = 0,
        monthCostUSD: Double,
        monthTokens: Int,
        models: [ModelSpendBreakdown] = [],
        dailyHistory: [DailyUsageItem] = [],
        hourlyTokens: [Int] = [],
        hourlyRequests: [Int] = [],
        hourlyAnchorDay: String? = nil,
        sidechainTokens: Int = 0,
        projects: [ProjectSpend] = [],
        cacheSavedUSD: Double = 0
    ) {
        self.todayCostUSD = todayCostUSD
        self.todayTokens = todayTokens
        self.weekCostUSD = weekCostUSD
        self.weekTokens = weekTokens
        self.monthCostUSD = monthCostUSD
        self.monthTokens = monthTokens
        self.models = models
        self.dailyHistory = dailyHistory
        self.hourlyTokens = hourlyTokens
        self.hourlyRequests = hourlyRequests
        self.hourlyAnchorDay = hourlyAnchorDay
        self.sidechainTokens = sidechainTokens
        self.projects = projects
        self.cacheSavedUSD = cacheSavedUSD
    }

    /// For showing an older summary while the source can't be read: what was today's usage then isn't any more.
    /// shortcut: 7D / 30D keep covering the older days until the next successful read.
    func carriedOver(to now: Date) -> LocalSpendSummary {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        guard hourlyAnchorDay != f.string(from: now) else { return self }
        return LocalSpendSummary(
            todayCostUSD: 0, todayTokens: 0, weekCostUSD: weekCostUSD, weekTokens: weekTokens,
            monthCostUSD: monthCostUSD, monthTokens: monthTokens,
            models: models.map {
                ModelSpendBreakdown(model: $0.model, vendor: $0.vendor, weekCostUSD: $0.weekCostUSD, weekTokens: $0.weekTokens,
                                    monthCostUSD: $0.monthCostUSD, monthTokens: $0.monthTokens)
            },
            dailyHistory: dailyHistory, hourlyTokens: hourlyTokens, hourlyRequests: hourlyRequests, hourlyAnchorDay: hourlyAnchorDay,
            sidechainTokens: sidechainTokens, projects: projects, cacheSavedUSD: cacheSavedUSD
        )
    }

    public enum CodingKeys: String, CodingKey {
        case todayCostUSD, todayTokens, weekCostUSD, weekTokens, monthCostUSD, monthTokens, models, dailyHistory
        case hourlyTokens, hourlyRequests, hourlyAnchorDay, sidechainTokens, projects, cacheSavedUSD
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let todayCost = try c.decode(Double.self, forKey: .todayCostUSD)
        let todayTok = try c.decode(Int.self, forKey: .todayTokens)
        let monthCost = try c.decode(Double.self, forKey: .monthCostUSD)
        let monthTok = try c.decode(Int.self, forKey: .monthTokens)
        self.todayCostUSD = todayCost
        self.todayTokens = todayTok
        self.monthCostUSD = monthCost
        self.monthTokens = monthTok
        self.weekCostUSD = try c.decodeIfPresent(Double.self, forKey: .weekCostUSD) ?? todayCost
        self.weekTokens = try c.decodeIfPresent(Int.self, forKey: .weekTokens) ?? todayTok
        self.models = try c.decodeIfPresent([ModelSpendBreakdown].self, forKey: .models) ?? []
        self.dailyHistory = try c.decodeIfPresent([DailyUsageItem].self, forKey: .dailyHistory) ?? []
        self.hourlyTokens = try c.decodeIfPresent([Int].self, forKey: .hourlyTokens) ?? []
        self.hourlyRequests = try c.decodeIfPresent([Int].self, forKey: .hourlyRequests) ?? []
        self.hourlyAnchorDay = try c.decodeIfPresent(String.self, forKey: .hourlyAnchorDay)
        self.sidechainTokens = try c.decodeIfPresent(Int.self, forKey: .sidechainTokens) ?? 0
        self.projects = try c.decodeIfPresent([ProjectSpend].self, forKey: .projects) ?? []
        self.cacheSavedUSD = try c.decodeIfPresent(Double.self, forKey: .cacheSavedUSD) ?? 0
    }

    /// The 7×24 grids shifted so the last row is `now`'s day; days that fell out of the window become zero.
    public func hourlyGrids(asOf now: Date = Date(), calendar cal: Calendar = .current) -> (tokens: [Int], requests: [Int]) {
        let empty = [Int](repeating: 0, count: 168)
        let f = DateFormatter()
        f.timeZone = cal.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        guard hourlyTokens.count == 168, let anchorText = hourlyAnchorDay, let anchor = f.date(from: anchorText),
              let shift = cal.dateComponents([.day], from: cal.startOfDay(for: anchor), to: cal.startOfDay(for: now)).day,
              shift >= 0 else { return (empty, empty) }
        func shifted(_ grid: [Int]) -> [Int] {
            (0..<168).map { i in
                let src = i + shift * 24
                return src < grid.count ? grid[src] : 0
            }
        }
        return (shifted(hourlyTokens), hourlyRequests.count == 168 ? shifted(hourlyRequests) : empty)
    }

    public var hasAnyUsage: Bool {
        todayTokens > 0 || weekTokens > 0 || monthTokens > 0 || todayCostUSD > 0 || weekCostUSD > 0 || monthCostUSD > 0
    }
}

/// Rolling-window spend in USD for providers without a quota percentage (OpenCode without a budget).
public struct WindowSpend: Codable, Sendable, Equatable {
    public let sessionUSD: Double
    public let weeklyUSD: Double

    public init(sessionUSD: Double, weeklyUSD: Double) {
        self.sessionUSD = sessionUSD
        self.weeklyUSD = weeklyUSD
    }
}

public struct ProviderSnapshot: Codable, Sendable, Equatable {
    public let provider: ProviderID
    public let lines: [MetricLine]
    public let fetchedAt: Date
    public var planName: String?
    public var extraUsageText: Bilingual?
    public var localSpend: LocalSpendSummary?
    public var windowSpend: WindowSpend?
    /// When the full API was last read, if `fetchedAt` came from a lighter local source (Claude's status line file).
    public var apiFetchedAt: Date?
    public var lastAPIFetch: Date { apiFetchedAt ?? fetchedAt }

    public init(
        provider: ProviderID,
        lines: [MetricLine],
        fetchedAt: Date = Date(),
        planName: String? = nil,
        extraUsageText: Bilingual? = nil,
        localSpend: LocalSpendSummary? = nil,
        windowSpend: WindowSpend? = nil
    ) {
        self.provider = provider
        self.lines = lines
        self.fetchedAt = fetchedAt
        self.planName = planName
        self.extraUsageText = extraUsageText
        self.localSpend = localSpend
        self.windowSpend = windowSpend
    }

    /// The plan as shown: OpenCode's is the app's own wording, so it follows the language; the others are names from the provider.
    public var planTitle: String? { provider == .opencode ? planName.map(OpenCodeMapper.translated) : planName }

    /// Primary session usage — for Antigravity, always prefers its native Gemini pool (`pool == "gemini"`)
    /// rather than the third-party Claude/GPT pool (`pool == "3p"`).
    public var sessionPercent: Double? { primaryLine(.session)?.usedPercent }

    /// Primary weekly usage — for Antigravity, always prefers its native Gemini weekly pool (`id == "gemini-weekly"`).
    public var weeklyPercent: Double? { primaryLine(.weekly)?.usedPercent }

    /// The line behind `sessionPercent` / `weeklyPercent`: Antigravity's Gemini pool, otherwise the most used line.
    public func primaryLine(_ kind: WindowKind) -> MetricLine? {
        if provider == .antigravity {
            let gemini = kind == .weekly
                ? lines.first(where: { $0.id == "gemini-weekly" }) ?? lines.first(where: { $0.kind == .weekly && $0.pool == "gemini" })
                : lines.first(where: { $0.kind == .session && $0.pool == "gemini" })
            if let gemini { return gemini }
        }
        return lines.filter { $0.kind == kind }.max { $0.usedPercent < $1.usedPercent }
    }

    /// The one piece of advice on the card, from the 5-hour and weekly quotas together.
    /// Room in one softens a warning from the other but never turns it into "on track": it does not add to the other. A quota that is nearly used up decides alone: either one running out stops the work.
    public func headlinePace(now: Date = Date()) -> Pace? {
        let order = Pace.allCases // from the most room to the least
        var nearlyUsedUp = false
        var ranks: [Int] = [] // the tightest of each kind
        for kind in [WindowKind.session, .weekly] {
            // Antigravity speaks for its Gemini pool only, like the rings. Elsewhere the highest usage is not always the tightest: an extra quota may be about to reset.
            let candidates = provider == .antigravity ? [primaryLine(kind)].compactMap { $0 } : lines.filter { $0.kind == kind }
            // An ended window says nothing about the next one; OpenCode's rolls on, as in `summary`.
            let current = candidates.filter { provider == .opencode || !$0.isWaitingForNewWindow(now: now) }
            nearlyUsedUp = nearlyUsedUp || current.contains { $0.usedPercent >= Pace.nearlyUsedUpPercent }
            let paces = current.compactMap { Pace.evaluate(usedPercent: $0.usedPercent, resetsAt: $0.resetsAt, periodSeconds: $0.periodSeconds, now: now) }
            if let tightest = paces.compactMap({ order.firstIndex(of: $0) }).max() { ranks.append(tightest) }
        }
        guard let tightest = ranks.max(), let loosest = ranks.min() else { return nil }
        if nearlyUsedUp { return order[tightest] }
        let halfway = (tightest + loosest + 1) / 2 // rounded to the careful side
        return order[max(halfway, min(tightest, Pace.allCases.firstIndex(of: .slowDown)!))]
    }

    /// What the menu bar item says in words, for its tooltip and VoiceOver: "Claude：5 小時剩餘 72%，每週剩餘 86%".
    public func summary(showRemaining: Bool, now: Date = Date()) -> String {
        var parts: [String] = []
        for (name, kind) in [(L("5 小時", "5-hour"), WindowKind.session), (L("每週", "weekly"), .weekly)] {
            guard let line = primaryLine(kind) else { continue }
            // OpenCode's "reset" only means its oldest record expired: the rest of the usage still counts.
            if provider != .opencode, line.isWaitingForNewWindow(now: now) { parts.append(L("\(name)已重置、待更新", "\(name) has reset, waiting for an update")); continue }
            let used = line.usedPercent
            let shown = showRemaining ? max(0, 100 - used) : used
            parts.append(L("\(name)\(showRemaining ? "剩餘" : "已用") \(Int(shown.rounded()))%", "\(name) \(Int(shown.rounded()))% \(showRemaining ? "left" : "used")"))
        }
        if parts.isEmpty, let today = localSpend?.todayCostUSD { parts = [String(format: L("今日花費 $%.2f", "$%.2f spent today"), today)] }
        return L("\(provider.displayName)：\(parts.isEmpty ? "尚無資料" : parts.joined(separator: "，"))", "\(provider.displayName): \(parts.isEmpty ? "no data yet" : parts.joined(separator: ", "))")
    }

    /// True when the primary window of `kind` has less than or equal to 1 hour (3600s) remaining before reset.
    public func isResettingWithinOneHour(kind: WindowKind, now: Date = Date()) -> Bool {
        let targetLines: [MetricLine]
        if provider == .antigravity {
            let geminiLines = lines.filter { $0.kind == kind && $0.pool == "gemini" }
            targetLines = geminiLines.isEmpty ? lines.filter { $0.kind == kind } : geminiLines
        } else {
            targetLines = lines.filter { $0.kind == kind }
        }
        return targetLines.contains { line in
            guard let reset = line.resetsAt else { return false }
            let remaining = reset.timeIntervalSince(now)
            return remaining > 0 && remaining <= 3600
        }
    }
}

/// Burn-rate estimate: are we using the window faster than time is passing?
public enum Pace: String, Sendable, CaseIterable {
    case useFaster   // 快一點用（時間過得比額度消耗快很多，不用白不用）
    case comfortable // 放心用（配速剛剛好）
    case slowDown    // 少用一點（消耗速度偏快）
    case conserve    // 省著點用（額度吃緊或消耗太快）
    case almostGone  // 要沒了！（額度即將見底）

    /// From here on the amount left matters more than the speed.
    static let nearlyUsedUpPercent = 82.0

    public static func evaluate(usedPercent: Double, resetsAt: Date?, periodSeconds: TimeInterval, now: Date = Date()) -> Pace? {
        if usedPercent >= 92 { return .almostGone }
        if usedPercent >= nearlyUsedUpPercent { return .conserve }
        guard let resetsAt, usedPercent > 0, periodSeconds > 0 else {
            if usedPercent >= 70 { return .slowDown }
            return nil
        }
        let remaining = resetsAt.timeIntervalSince(now)
        let elapsed = 1 - remaining / periodSeconds
        guard elapsed >= 0.05, elapsed <= 1 else {
            if usedPercent >= 70 { return .slowDown }
            return nil
        }
        let ratio = usedPercent / (elapsed * 100)
        if ratio < 0.65 { return .useFaster }
        if ratio <= 1.10 { return .comfortable }
        if ratio <= 1.45 { return .slowDown }
        return .conserve
    }
}
