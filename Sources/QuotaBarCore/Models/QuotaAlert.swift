import Foundation

/// What a usage meter is worth interrupting the user for.
public enum QuotaAlert: Equatable, Sendable {
    /// Usage crossed this percentage.
    case nearLimit(Int)
    /// At the current pace the quota runs out in this many seconds, well before it resets.
    case runningOutEarly(seconds: TimeInterval)
    /// The weekly quota resets in this many seconds with most of it unused.
    case weeklyUnused(seconds: TimeInterval)
    /// A window that had been used is full again.
    case refilled

    var key: String {
        switch self {
        case .nearLimit(let percent): "\(percent)"
        case .runningOutEarly: "pace"
        case .weeklyUnused: "unused"
        case .refilled: "refill"
        }
    }
}

extension MetricLine {
    /// The most urgent alert for this reading, if any.
    public func alert(now: Date = Date()) -> QuotaAlert? {
        if let resetsAt, resetsAt <= now { return nil } // stale reading of a window that already reset
        if usedPercent >= 95 { return .nearLimit(95) }
        if usedPercent >= 80 { return .nearLimit(80) }
        // Stricter than the panel's projection text, which is too jumpy early in a window to notify about.
        guard usedPercent >= 50, let resetsAt, let left = secondsToExhaustion(now: now) else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)
        guard 1 - remaining / periodSeconds >= 0.2, remaining - left >= periodSeconds * 0.1 else { return nil }
        return .runningOutEarly(seconds: left)
    }
}

extension MetricLine {
    /// The window this reading describes was used and has since passed its reset time.
    /// OpenCode's "reset" only means its oldest record expired, so it never counts.
    public func isElapsed(provider: ProviderID, now: Date = Date()) -> Bool {
        guard provider != .opencode, usedPercent >= 20, let resetsAt else { return false }
        return resetsAt <= now
    }

    /// Whether `next` shows that the quota of this earlier reading came back.
    public func refilled(by next: MetricLine, provider: ProviderID, now: Date = Date()) -> Bool {
        let dropped = usedPercent >= 20 && next.usedPercent < 10 && usedPercent - next.usedPercent >= 15
        return dropped || (isElapsed(provider: provider, now: now) && next.usedPercent < usedPercent)
    }
}

extension ProviderSnapshot {
    /// The main weekly line when it resets within a day with at least half unused, so one reminder covers every pool.
    public func unusedWeekly(now: Date = Date()) -> (line: MetricLine, alert: QuotaAlert)? {
        // OpenCode's window slides instead of resetting. An old reading may miss usage from other devices.
        guard provider != .opencode, now.timeIntervalSince(fetchedAt) <= 3600,
              let line = primaryLine(.weekly), !line.isNotStarted, line.usedPercent <= 50,
              let left = line.resetsAt?.timeIntervalSince(now), left > 0, left <= 86_400 else { return nil }
        return (line, .weeklyUnused(seconds: left))
    }
}

/// Remembers which alerts were already sent, so each fires once per window even across restarts.
public struct QuotaAlertLog {
    /// Alert key → reset time of the window it was last sent for. Property-list safe.
    public private(set) var sent: [String: Date]

    public init(sent: [String: Date] = [:]) { self.sent = sent }

    /// True (and recorded) when `alert` has not been sent yet for the line's window.
    /// For `.refilled`, pass the line as it was before the refill.
    public mutating func claim(_ alert: QuotaAlert, provider: ProviderID, line: MetricLine, now: Date = Date()) -> Bool {
        // The most used weekly line can change within a week, so that reminder is kept per provider.
        var lineID = line.id
        var drift: TimeInterval = 600
        if case .weeklyUnused = alert { lineID = "weekly"; drift = 86_400 }
        let prefix = "\(provider.rawValue):\(lineID):"
        let key = prefix + alert.key
        // OpenCode's window slides: its "reset" is when the oldest record expires, so it moves with every request.
        let reset = provider == .opencode ? nil : line.resetsAt
        if let previous = sent[key] {
            // Some providers report "seconds left", so the same window's reset time drifts a little between readings.
            if let reset, abs(reset.timeIntervalSince(previous)) <= drift { return false }
            if reset == nil, previous > now { return false }
        }
        sent[key] = reset ?? now.addingTimeInterval(line.periodSeconds)
        // Falling back below 95% later must not announce 80%.
        if alert == .nearLimit(95) { sent[prefix + QuotaAlert.nearLimit(80).key] = sent[key] }
        return true
    }
}
