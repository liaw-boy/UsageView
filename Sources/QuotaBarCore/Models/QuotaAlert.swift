import Foundation

/// What a usage meter is worth interrupting the user for.
public enum QuotaAlert: Equatable, Sendable {
    /// Usage crossed this percentage.
    case nearLimit(Int)
    /// At the current pace the quota runs out in this many seconds, well before it resets.
    case runningOutEarly(seconds: TimeInterval)

    var key: String {
        switch self {
        case .nearLimit(let percent): "\(percent)"
        case .runningOutEarly: "pace"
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

/// Remembers which alerts were already sent, so each fires once per window even across restarts.
public struct QuotaAlertLog {
    /// Alert key → reset time of the window it was last sent for. Property-list safe.
    public private(set) var sent: [String: Date]

    public init(sent: [String: Date] = [:]) { self.sent = sent }

    /// True (and recorded) when `alert` has not been sent yet for the line's current window.
    public mutating func claim(_ alert: QuotaAlert, provider: ProviderID, line: MetricLine, now: Date = Date()) -> Bool {
        let key = "\(provider.rawValue):\(line.id):\(alert.key)"
        // OpenCode's window slides: its "reset" is when the oldest record expires, so it moves with every request.
        let reset = provider == .opencode ? nil : line.resetsAt
        if let previous = sent[key] {
            // Some providers report "seconds left", so the same window's reset time drifts a little between readings.
            if let reset, abs(reset.timeIntervalSince(previous)) <= 600 { return false }
            if reset == nil, previous > now { return false }
        }
        sent[key] = reset ?? now.addingTimeInterval(line.periodSeconds)
        return true
    }
}
