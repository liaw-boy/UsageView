import AppKit
import Combine
import QuotaBarCore
import ServiceManagement
import SwiftUI
@preconcurrency import UserNotifications

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var container: AppContainer!

    static func main() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--export-docs-images"), idx + 1 < args.count {
            DocsImageExporter.export(to: args[idx + 1])
            return
        }
        if let output = StatusCommand.run(Array(args.dropFirst())) {
            print(output.text)
            exit(output.exitCode)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.mainMenu = makeMainMenu()
        app.run()
    }

    /// Never drawn for an accessory app, but AppKit finds the shortcuts for editing text and closing windows here.
    static func makeMainMenu() -> NSMenu {
        func submenu(_ title: String, _ items: [(String, Selector, String)]) -> NSMenuItem {
            let menu = NSMenu(title: title)
            for (name, action, key) in items { menu.addItem(withTitle: name, action: action, keyEquivalent: key) }
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            return item
        }
        let main = NSMenu()
        main.items = [
            submenu("UsageView", [
                (L("設定…", "Settings…"), #selector(openSettings), ","),
                (L("隱藏 UsageView", "Hide UsageView"), #selector(NSApplication.hide(_:)), "h"),
                (L("結束 UsageView", "Quit UsageView"), #selector(NSApplication.terminate(_:)), "q")
            ]),
            submenu(L("編輯", "Edit"), [
                (L("還原", "Undo"), Selector(("undo:")), "z"),
                (L("重做", "Redo"), Selector(("redo:")), "Z"),
                (L("剪下", "Cut"), #selector(NSText.cut(_:)), "x"),
                (L("拷貝", "Copy"), #selector(NSText.copy(_:)), "c"),
                (L("貼上", "Paste"), #selector(NSText.paste(_:)), "v"),
                (L("全選", "Select All"), #selector(NSText.selectAll(_:)), "a")
            ]),
            submenu(L("視窗", "Window"), [
                (L("關閉", "Close"), #selector(NSWindow.performClose(_:)), "w"),
                (L("縮到最小", "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m")
            ])
        ]
        return main
    }

    @objc private func openSettings() {
        MainWindowController.shared.show(page: .settings)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Close any stray default windows if macOS restored state
        for window in NSApp.windows {
            window.close()
        }
        container = AppContainer()
        #if DEBUG
        // Dev aid: `QUOTABAR_OPEN_PAGE=stats swift run` opens the main window straight away.
        if let raw = ProcessInfo.processInfo.environment["QUOTABAR_OPEN_PAGE"], let page = MainPage(rawValue: raw) {
            MainWindowController.shared.show(page: page)
        }
        #endif
    }
}

/// Composition root (OpenUsage style): wires SettingsStore, SnapshotStore, UpdateService, notifications, and StatusItemController.
@MainActor
final class AppContainer {
    let settings = SettingsStore()
    let store: SnapshotStore
    let updater = UpdateService()
    let notifier: QuotaNotifier
    let statusItem: StatusItemController
    let floatingBall: FloatingBallController
    private var cancellable: AnyCancellable?
    private var opencodeCancellable: AnyCancellable?
    private var bridgeCancellable: AnyCancellable?
    private var bridgeRetry: AnyCancellable?
    private var shortcutCancellable: AnyCancellable?
    private var languageCancellable: AnyCancellable?

    init() {
        store = SnapshotStore(settings: settings, network: NetworkMonitor(), fetchIncident: ServiceStatus.fetch)
        notifier = QuotaNotifier(store: store, settings: settings)
        statusItem = StatusItemController(store: store, settings: settings, updater: updater)
        floatingBall = FloatingBallController(store: store, settings: settings, statusItem: statusItem)
        MainWindowController.shared.configure(store: store, settings: settings, updater: updater)
        GlobalHotKey.shared.onPress = { [weak self] in
            guard let self else { return }
            if !self.statusItem.togglePopoverFromMenuBar() { self.floatingBall.toggleDashboard() }
        }
        shortcutCancellable = settings.$panelShortcut.removeDuplicates().sink { GlobalHotKey.shared.shortcut = $0 }
        languageCancellable = settings.$language.dropFirst().removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in
            NSApp.mainMenu = AppDelegate.makeMainMenu()
            // Its plan name is text of ours and the read is local; the others follow with their next update.
            Task { await self?.store.refreshNow(.opencode) }
        }
        // Only fetches providers that have no cached snapshot or whose persisted `fetchedAt` has exceeded `refreshMinutes`.
        // Restarting the app never re-fetches fresh cached providers!
        Task { await store.refresh(manual: false) }
        // Check GitHub for new releases on launch and every few hours while the app stays running.
        updater.startPeriodicChecks()

        // When the user enables tracking for a provider that has no recent snapshot, check if due.
        // OpenCode quota settings only affect a local DB read, so re-run it right away (no network involved).
        opencodeCancellable = Publishers.CombineLatest3(
            settings.$opencodeQuotaMode, settings.$opencodeSessionBudget, settings.$opencodeWeeklyBudget
        )
        .dropFirst()
        .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
        .sink { [weak self] _ in
            Task { await self?.store.refreshNow(.opencode) }
        }

        // Installs on launch too, so a new Mac gets it without setup. Untracked Claude leaves Claude Code's config alone.
        bridgeCancellable = settings.$claudeStatusLineBridge
            .combineLatest(settings.$trackedProviders.map { $0.contains(.claude) }.removeDuplicates())
            .sink { enabled, tracked in
                Self.updateBridge { if !enabled { try $0.uninstall() } else if tracked { try $0.install() } }
            }
        // Claude Code may be run for the first time after UsageView started; pick it up without a relaunch.
        bridgeRetry = Timer.publish(every: 60, tolerance: 10, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in
                guard let settings = self?.settings, settings.claudeStatusLineBridge, settings.isTracked(.claude) else { return }
                Self.updateBridge { if $0.needsInstall { try $0.install() } }
            }

        cancellable = settings.$trackedProviders
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { await self?.store.refresh(manual: false) }
            }
    }
}

extension AppContainer {
    static func updateBridge(_ action: (ClaudeStatusLineBridge) throws -> Void) {
        do { try action(ClaudeStatusLineBridge()) } catch {
            NSLog("UsageView: Claude status line bridge: %@", error.localizedDescription)
        }
    }
}

/// Threshold & Reset notifications:
/// 1. Alerts once per reset window when crossing 80% or 95% usage, or when the current pace runs out well before the reset.
/// 2. Optionally reminds about a weekly quota that resets within a day mostly unused.
/// 3. Alerts when a previously used window (>= 20% used) crosses its reset time or refills back to full (< 10% used).
@MainActor
final class QuotaNotifier {
    private static let alertLogKey = "sentQuotaAlerts"
    private var alertLog = QuotaAlertLog(
        sent: UserDefaults.standard.dictionary(forKey: alertLogKey) as? [String: Date] ?? [:])
    private var previousLines: [String: MetricLine] = [:]
    private var cancellable: AnyCancellable?
    private var resetWatchTimer: Timer?
    private weak var store: SnapshotStore?
    private weak var settings: SettingsStore?

    init(store: SnapshotStore, settings: SettingsStore) {
        self.store = store
        self.settings = settings
        cancellable = store.$states.sink { [weak self] states in
            guard settings.notificationsEnabled else {
                self?.previousLines = [:] // or turning alerts back on would announce a refill from long ago
                return
            }
            self?.evaluate(states)
        }
        // Check every 30s whether any active window's `resetsAt` timestamp just passed
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkElapsedResets() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        resetWatchTimer = timer
    }

    private func evaluate(_ states: [ProviderID: ProviderState]) {
        let now = Date()
        for (id, state) in states {
            guard settings?.isTracked(id) == true else {
                previousLines = previousLines.filter { !$0.key.hasPrefix("\(id.rawValue):") }
                continue
            }
            guard let snap = state.snapshot else { continue }
            for line in snap.lines {
                let lineKey = "\(id.rawValue):\(line.id)"
                // 1. Check if quota refilled compared to previous reading
                if let prev = previousLines[lineKey], prev.refilled(by: line, provider: id, now: now) {
                    notifyRefill(provider: id, before: prev, availablePercent: line.remainingPercent, now: now)
                }
                previousLines[lineKey] = line

                // 2. High usage (80% / 95%), or on pace to run out early
                if let alert = line.alert(now: now) { notify(alert, provider: id, line: line, now: now) }
            }
            if settings?.unusedWeeklyReminder == true, let unused = snap.unusedWeekly(now: now) {
                notify(unused.alert, provider: id, line: unused.line, now: now)
            }
        }
    }

    private func notify(_ alert: QuotaAlert, provider id: ProviderID, line: MetricLine, now: Date) {
        guard claim(alert, provider: id, line: line, now: now) else { return }
        let used = L("\(line.label) 已使用 \(Int(line.usedPercent.rounded()))%", "\(line.label) \(Int(line.usedPercent.rounded()))% used")
        switch alert {
        case .nearLimit(let threshold):
            send(title: L("\(id.displayName) 額度提醒", "\(id.displayName) quota alert"), body: L("\(used)（超過 \(threshold)%）", "\(used) (over \(threshold)%)"))
        case .runningOutEarly(let seconds):
            send(title: L("\(id.displayName) 用得比較快", "\(id.displayName) is going fast"),
                 body: L("\(used)，照目前速度約 \(MetricLine.durationText(seconds)) 後用完，早於重置時間", "\(used). At this pace it runs out in about \(MetricLine.durationText(seconds)), before it resets."))
        case .weeklyUnused(let seconds):
            send(title: L("\(id.displayName) 每週額度還沒用完", "\(id.displayName) weekly quota is going unused"),
                 body: L("\(line.label) 還剩 \(Int(line.remainingPercent.rounded()))%，約 \(MetricLine.durationText(seconds)) 後重置", "\(line.label) has \(Int(line.remainingPercent.rounded()))% left and resets in about \(MetricLine.durationText(seconds))"))
        case .refilled:
            break // needs the reading from before the refill: see notifyRefill
        }
    }

    private func checkElapsedResets() {
        guard let store, let settings, settings.notificationsEnabled else { return }
        let now = Date()
        for (id, state) in store.states where settings.isTracked(id) {
            guard let snap = state.snapshot else { continue }
            for line in snap.lines where line.isElapsed(provider: id, now: now) {
                notifyRefill(provider: id, before: line, availablePercent: 100, now: now)
            }
        }
    }

    private func notifyRefill(provider id: ProviderID, before: MetricLine, availablePercent: Double, now: Date) {
        guard claim(.refilled, provider: id, line: before, now: now) else { return }
        send(title: L("\(id.displayName) 額度已滿血復活！", "\(id.displayName) quota is back!"),
             body: L("\(before.label) 已重置（\(Int(availablePercent.rounded()))% 可用），可以繼續開工了！", "\(before.label) has reset (\(Int(availablePercent.rounded()))% available). Back to work!"))
    }

    /// Recorded on disk, so relaunching the app doesn't repeat a notification.
    private func claim(_ alert: QuotaAlert, provider id: ProviderID, line: MetricLine, now: Date) -> Bool {
        guard alertLog.claim(alert, provider: id, line: line, now: now) else { return false }
        UserDefaults.standard.set(alertLog.sent, forKey: Self.alertLogKey)
        return true
    }

    private func send(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}

enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Ignored when running unbundled via `swift run`.
        }
    }
}

@MainActor
enum DocsImageExporter {
    static func export(to directory: String) {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: directory, withIntermediateDirectories: true)

        let defaults = UserDefaults(suiteName: "docs-preview-\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        settings.showRemaining = true
        settings.menuBarDisplayMode = .single
        settings.menuBarMetricMode = .sessionAndWeekly
        settings.menuBarIconStyle = .logo
        settings.floatingBallEnabled = true // show the floating ball options in the settings preview

        let tmpCache = fm.temporaryDirectory.appendingPathComponent("docs-\(UUID().uuidString).json")
        let store = SnapshotStore(settings: settings, cacheURL: tmpCache)
        store.populateShowcaseData()
        let updater = UpdateService()
        let controller = StatusItemController(store: store, settings: settings, updater: updater)

        // 1. Main Dashboard Preview
        let dashboard = DashboardView(store: store, settings: settings, updater: updater, controller: controller)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
            .padding(12)
            .background(Color(red: 0.09, green: 0.10, blue: 0.12))
            .environment(\.colorScheme, .dark)
        save(dashboard, to: "\(directory)/dashboard-preview.png")

        // 2. Settings Preview: the settings page of the main window
        let settingsPage = VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: L("設定", "Settings"), subtitle: L("追蹤、顯示位置、更新頻率與版本", "Tracking, where to show it, refresh and version")) { EmptyView() }
            SettingsView(store: store, settings: settings, updater: updater)
        }
        .pageFrame()
        .frame(width: 640)
        .background(Theme.panelBackground)
        .environment(\.colorScheme, .dark)
        save(settingsPage, to: "\(directory)/settings-preview.png")

        // 3. Menu Bar Modes Comparison Banner
        let banner = MenuBarShowcaseBanner(store: store)
        save(banner, to: "\(directory)/menubar-modes.png")
    }

    private static func save<V: View>(_ view: V, to path: String) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        guard let nsImage = renderer.nsImage,
              let tiff = nsImage.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:])
        else { return }
        try? png.write(to: URL(fileURLWithPath: path))
    }
}

private struct MenuBarShowcaseBanner: View {
    let store: SnapshotStore

    private func makeSettings(mode: MultiProviderDisplayMode, metric: MenuBarMetricMode, icon: MenuBarIconStyle, single: ProviderID = .claude) -> SettingsStore {
        let s = SettingsStore(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        s.showRemaining = true
        s.menuBarDisplayMode = mode
        s.menuBarMetricMode = metric
        s.menuBarIconStyle = icon
        s.selectedSingleProvider = single
        return s
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                showcaseTile(
                    title: L("① 品牌圖示 · 雙行 (5H + 7D)", "① Logo · two lines (5H + 7D)"),
                    subtitle: L("預設模式 · 清楚標示 5H 與 7D 剩餘 %", "Default · shows 5H and 7D % left"),
                    settings: makeSettings(mode: .single, metric: .sessionAndWeekly, icon: .logo, single: .claude)
                )
                showcaseTile(
                    title: L("② 品牌圖示 · 單行 (僅 5H)", "② Logo · one line (5H only)"),
                    subtitle: L("極簡模式 · 固定寬度輪播不跳動", "Minimal · fixed width, no jumping"),
                    settings: makeSettings(mode: .single, metric: .sessionOnly, icon: .logo, single: .claude)
                )
            }
            HStack(spacing: 12) {
                showcaseTile(
                    title: L("③ 進度圓環模式", "③ Ring"),
                    subtitle: L("高對比圓環搭配中心品牌色點", "High contrast ring with a brand color dot"),
                    settings: makeSettings(mode: .single, metric: .sessionAndWeekly, icon: .ring, single: .codex)
                )
                showcaseTile(
                    title: L("④ 動態顏色警示（重置 <1h / 快耗盡）", "④ Color alerts (reset <1h / almost out)"),
                    subtitle: L("平常白色 · 剩 1h 內品牌色 · 快耗盡黃/紅", "White · brand color under 1h · yellow/red when low"),
                    settings: makeSettings(mode: .single, metric: .sessionAndWeekly, icon: .logo, single: .antigravity)
                )
            }
        }
        .padding(14)
        .background(Color(red: 0.145, green: 0.153, blue: 0.173))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .padding(10)
        .background(Color(red: 0.09, green: 0.10, blue: 0.12))
        .environment(\.colorScheme, .dark)
    }

    private func showcaseTile(title: String, subtitle: String, settings: SettingsStore) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            Text(subtitle)
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(0.58))
            HStack {
                Spacer()
                MenuBarStripView(store: store, settings: settings)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(10)
        .frame(width: 240, alignment: .leading)
        .background(Color(red: 0.188, green: 0.196, blue: 0.220), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
    }
}
