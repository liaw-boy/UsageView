import Foundation

/// `UsageView status [--json]`: prints what the app last saved. Reads no credentials and sends no requests,
/// so scripts can run it as often as they like.
public enum StatusCommand {
    static var usage: String { L("""
    用法：
      UsageView status          顯示目前額度
      UsageView status --json   以 JSON 輸出，方便腳本使用
      UsageView --version       顯示版本

    只讀取 App 上次儲存的資料，不連網、不讀憑證；要有最新數字，App 需在執行中。
    結束碼：0 成功、1 還沒有資料、64 參數錯誤
    """, """
    Usage:
      UsageView status          show the current quota
      UsageView status --json   print JSON, for scripts
      UsageView --version       show the version

    Reads only what the app last saved: no network, no credentials. The app must be running for the numbers to be current.
    Exit codes: 0 success, 1 no data yet, 64 wrong arguments
    """) }

    public struct Output: Equatable {
        public let text: String
        public let exitCode: Int32
    }

    /// nil without arguments or with the single-dash flags macOS and Xcode pass, so the app starts normally.
    /// Anything else is a typo: starting a second copy of the app would hang the caller's script.
    @MainActor
    public static func run(_ args: [String], defaults: UserDefaults? = nil) -> Output? {
        guard let command = args.first, !command.hasPrefix("-") || command.hasPrefix("--") || command == "-h" else { return nil }
        // Started through a symlink there is no bundle, and `.standard` would be some other domain.
        let id = "app.usageview.macos"
        let settings = SettingsStore(defaults: defaults ?? (Bundle.main.bundleIdentifier == id ? .standard : UserDefaults(suiteName: id) ?? .standard))
        AppLanguage.isEnglish = settings.language.isEnglish()
        switch command {
        case "--version": return Output(text: version, exitCode: 0)
        case "help", "--help", "-h": return Output(text: usage, exitCode: 0)
        default: break
        }
        guard args == ["status"] || args == ["status", "--json"] else { return Output(text: usage, exitCode: 64) }
        return status(cache: try? Data(contentsOf: SnapshotStore.defaultCacheURL),
                      tracked: settings.trackedProviders, json: args.count == 2)
    }

    /// A symlink in PATH has no bundle of its own, so look where it points.
    @MainActor
    private static var version: String {
        let app = Bundle.main.executableURL?.resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return app.flatMap(Bundle.init(url:))?.infoDictionary?["CFBundleShortVersionString"] as? String
            ?? UpdateService.currentVersion
    }

    static func status(cache: Data?, tracked: Set<ProviderID>, json: Bool, now: Date = Date()) -> Output {
        let saved = cache.flatMap { try? JSONDecoder().decode([ProviderSnapshot].self, from: $0) } ?? []
        let providers = ProviderID.allCases.filter(tracked.contains)
            .compactMap { id in saved.first { $0.provider == id } }
            .map { Provider($0, now: now) }
        let code: Int32 = providers.isEmpty ? 1 : 0
        if json {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = (try? encoder.encode(["providers": providers])) ?? Data()
            return Output(text: String(decoding: data, as: UTF8.self), exitCode: code)
        }
        guard code == 0 else { return Output(text: L("還沒有資料，請先開啟 UsageView 並等它更新一次。", "No data yet. Open UsageView and wait for its first update."), exitCode: code) }
        return Output(text: providers.map { $0.text(now: now) }.joined(separator: "\n\n"), exitCode: code)
    }

    /// Separate from the cache's own types, so the cache can change without breaking people's scripts.
    private struct Provider: Encodable {
        let id: String
        let name: String
        let plan: String?
        let updatedAt: Date
        let windows: [Window]
        let spend: Spend?

        init(_ s: ProviderSnapshot, now: Date) {
            id = s.provider.rawValue
            name = s.provider.displayName
            plan = s.planTitle.map(printable)
            updatedAt = s.fetchedAt
            windows = s.lines.map { line in
                Window(id: printable(line.id), label: printable(line.label), kind: line.kind.rawValue,
                       usedPercent: rounded(line.usedPercent), remainingPercent: rounded(line.remainingPercent),
                       resetsAt: line.resetsAt,
                       isNotStarted: line.isNotStarted,
                       isOutdated: !line.isNotStarted && (line.resetsAt ?? .distantFuture) <= now)
            }
            let day = DateFormatter()
            day.locale = Locale(identifier: "en_US_POSIX")
            day.dateFormat = "yyyy-MM-dd"
            spend = s.localSpend.map {
                Spend(todayUSD: $0.hourlyAnchorDay == day.string(from: now) ? rounded($0.todayCostUSD) : nil, weekUSD: rounded($0.weekCostUSD), monthUSD: rounded($0.monthCostUSD))
            }
        }

        func text(now: Date) -> String {
            let age = now.timeIntervalSince(updatedAt)
            var rows = [L("\(name)\(plan.map { " (\($0))" } ?? "")  \(age < 60 ? "剛剛" : MetricLine.durationText(age) + " 前")更新", "\(name)\(plan.map { " (\($0))" } ?? "")  updated \(age < 60 ? "just now" : MetricLine.durationText(age) + " ago")")]
            let width = windows.map(\.label.count).max() ?? 0
            for w in windows {
                let percent = String(format: "%3.0f%%", w.usedPercent)
                let reset = w.isNotStarted ? L("  可用", "  available") : w.isOutdated ? L("  已重置，等待 App 更新", "  reset, waiting for the app to update")
                    : w.resetsAt.map { L("  \(MetricLine.durationText($0.timeIntervalSince(now))) 後重置", "  resets in \(MetricLine.durationText($0.timeIntervalSince(now)))") } ?? ""
                rows.append(L("  \(w.label.padding(toLength: width, withPad: " ", startingAt: 0))  已用 \(percent)\(reset)", "  \(w.label.padding(toLength: width, withPad: " ", startingAt: 0))  \(percent) used\(reset)"))
            }
            if let spend {
                let today = spend.todayUSD.map { String(format: L("今日 $%.2f，", "today $%.2f, "), $0) } ?? ""
                rows.append(L("  本機花費（API 等效）\(today)", "  Local spend (API equivalent) \(today)") + String(format: L("近 30 天 $%.2f", "last 30 days $%.2f"), spend.monthUSD))
            }
            return rows.joined(separator: "\n")
        }
    }

    private struct Window: Encodable {
        let id, label, kind: String
        let usedPercent, remainingPercent: Double
        let resetsAt: Date?
        /// The window begins with the next use; `resetsAt` means nothing until then.
        let isNotStarted: Bool
        /// The reset time has passed since the last update, so the percentages describe the previous window.
        let isOutdated: Bool
    }

    private struct Spend: Encodable {
        /// nil when the last scan was on an earlier day.
        let todayUSD: Double?
        let weekUSD, monthUSD: Double
    }

    private static func rounded(_ value: Double) -> Double { (value * 100).rounded() / 100 }

    /// Names come from servers; control characters could drive the reader's terminal.
    private static func printable(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
    }
}
