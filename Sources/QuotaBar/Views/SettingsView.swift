import QuotaBarCore
import SwiftUI

/// Settings page of the main window.
struct SettingsView: View {
    @ObservedObject var store: SnapshotStore
    @ObservedObject var settings: SettingsStore
    @ObservedObject var updater: UpdateService
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var desktopLoginProblem: String?

    var body: some View {
        VStack(spacing: 20) {
            providerMatrixCard
            displayModeCard
            floatingBallCard
            if settings.isTracked(.opencode) { opencodeQuotaCard }
            quotaUpdateCard
            alertsCard
            otherCard
            versionCard
        }
        .animation(Motion.quick, value: animatedChoices)
    }

    /// Choices that move a selection or show and hide rows.
    private var animatedChoices: [AnyHashable] {
        [settings.isTracked(.opencode), settings.opencodeQuotaMode, settings.notificationsEnabled,
         settings.menuBarDisplayMode, settings.menuBarMetricMode, settings.menuBarIconStyle,
         settings.menuBarIconEnabled, settings.floatingBallEnabled, settings.floatingBallEdgeHide, settings.floatingBallStyle,
         settings.floatingBallDisplayMode, settings.floatingBallMetricMode, settings.floatingBallIconStyle]
    }

    // MARK: - Where each AI is shown

    private var providerMatrixCard: some View {
        SettingsCard(title: L("服務追蹤與顯示位置", "Services and where to show them"), icon: "square.stack.3d.up.fill") {
            ForEach(ProviderID.allCases) { providerRow($0) }
        }
    }

    private func providerRow(_ id: ProviderID) -> some View {
        let tracked = settings.isTracked(id)
        let inPanel = settings.isShownInPanel(id)
        let inBar = settings.isShownInMenuBar(id)
        let accent = Theme.accent(id)

        return HStack(spacing: 7) {
            ProviderLogoView(provider: id, size: 16, tinted: tracked)
                .opacity(tracked ? 1.0 : 0.38)
            VStack(alignment: .leading, spacing: 3) {
                Text(id.displayName)
                    .font(.figure)
                    .foregroundStyle(Theme.ink.opacity(tracked ? 0.95 : 0.6))
                    .lineLimit(1)
                let status = Self.providerStatus(store.states[id], tracked: tracked, showRemaining: settings.showRemaining)
                Text(status.text)
                    .font(.note)
                    .foregroundStyle(status.isProblem ? Theme.alert : Theme.ink.opacity(0.7))
                    .lineLimit(2)
                    .help(status.text)
            }

            Spacer(minLength: 4)

            PillToggleButton(title: L("追蹤", "Track"), icon: tracked ? "bolt.fill" : "bolt.slash", isOn: tracked, accent: accent) {
                settings.setTracked(id, !tracked)
            }
            PillToggleButton(title: L("面板", "Panel"), icon: "rectangle.stack", isOn: inPanel, accent: accent) {
                settings.setShownInPanel(id, !inPanel)
            }
            PillToggleButton(title: L("狀態列", "Menu bar"), icon: "menubar.rectangle", isOn: inBar, accent: accent) {
                settings.setShownInMenuBar(id, !inBar)
            }
            if settings.floatingBallEnabled {
                let inBall = settings.isShownInFloatingBall(id)
                PillToggleButton(title: L("懸浮球", "Ball"), icon: "circle.circle", isOn: inBall, accent: accent) {
                    settings.setShownInFloatingBall(id, !inBall)
                }
            }
        }
        .settingsRow()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(id.displayName)
    }

    /// What the app currently knows about a provider: the problem if there is one, else plan and 5-hour quota.
    static func providerStatus(_ state: ProviderState?, tracked: Bool, showRemaining: Bool) -> (text: String, isProblem: Bool) {
        guard tracked else { return (L("未追蹤", "Not tracked"), false) }
        if let error = state?.error { return (error, true) }
        guard let snapshot = state?.snapshot else { return (L("尚無資料", "No data yet"), false) }
        let quota = snapshot.sessionPercent.map {
            L("5H \(showRemaining ? "剩" : "已用") \(Theme.formattedPercent($0, showRemaining: showRemaining))", "5H \(Theme.formattedPercent($0, showRemaining: showRemaining)) \(showRemaining ? "left" : "used")")
        }
        let spent = snapshot.localSpend.map { L("今日 \(MenuBarStripView.spendText($0.todayCostUSD))", "Today \(MenuBarStripView.spendText($0.todayCostUSD))") }
        let parts = [snapshot.planName, quota ?? spent].compactMap { $0 }.filter { !$0.isEmpty }
        return (parts.isEmpty ? L("本機花費統計", "Local spend only") : parts.joined(separator: " · "), false)
    }

    // MARK: - Menu bar and floating ball

    private var displayModeCard: some View {
        SettingsCard(title: L("狀態列顯示與輪播設定", "Menu bar"), icon: "menubar.rectangle") {
            SettingsToggleRow(
                title: L("顯示狀態列圖示", "Show the menu bar icon"),
                note: L("和桌面懸浮球至少保留一個，兩者都關閉時會自動保留另一個", "Either this or the floating ball stays on, so you can always open the app"),
                isOn: $settings.menuBarIconEnabled
            )
            if settings.menuBarIconEnabled {
                SettingsRow(title: L("目前的樣子", "Preview"), note: L("改下面的選項會立刻反映", "Changes as you pick options below")) {
                    MenuBarStripView(store: store, settings: settings)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Theme.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                        .fixedSize()
                }
            }
            stripOptions(.menuBar)
        }
    }

    /// Mode / period / icon rows, shared by the menu bar card and the floating ball card (each has its own settings).
    @ViewBuilder
    private func stripOptions(_ target: StripTarget, showIcon: Bool = true) -> some View {
        let prefix = target == .menuBar ? L("狀態列", "Menu bar") : L("懸浮球", "Ball")
        let available = settings.availableProviders(for: target)
        let mode = Binding(get: { settings.strip(target).displayMode }, set: { value in
            if target == .menuBar { settings.menuBarDisplayMode = value } else { settings.floatingBallDisplayMode = value }
        })
        let single = Binding(get: { settings.strip(target).singleProvider }, set: { value in
            if target == .menuBar { settings.selectedSingleProvider = value } else { settings.floatingBallSingleProvider = value }
        })
        let metric = Binding(get: { settings.strip(target).metricMode }, set: { value in
            if target == .menuBar { settings.menuBarMetricMode = value } else { settings.floatingBallMetricMode = value }
        })
        let icon = Binding(get: { settings.strip(target).iconStyle }, set: { value in
            if target == .menuBar { settings.menuBarIconStyle = value } else { settings.floatingBallIconStyle = value }
        })

        SettingsRow(title: L("\(prefix)模式", "\(prefix) mode")) {
            OptionPicker(options: MultiProviderDisplayMode.allCases, selection: mode) {
                Image(systemName: $0.icon)
                Text($0.title)
            }
        }
        if mode.wrappedValue == .single && !available.isEmpty {
            SettingsRow(title: L("單一顯示", "Service to show")) {
                OptionPicker(options: available, selection: single) {
                    ProviderLogoView(provider: $0, size: 12, tinted: true)
                    Text($0.displayName)
                }
            }
        }
        SettingsRow(title: L("\(prefix)週期", "\(prefix) period")) {
            OptionPicker(options: MenuBarMetricMode.allCases, selection: metric) { Text($0.title) }
        }
        if showIcon {
            SettingsRow(title: L("\(prefix)圖示", "\(prefix) icon")) {
                OptionPicker(options: MenuBarIconStyle.allCases, selection: icon) { Text($0.title) }
            }
        }
    }

    private var floatingBallCard: some View {
        SettingsCard(title: L("桌面懸浮球（釋放狀態列空間）", "Floating ball (frees the menu bar)"), icon: "circle.circle.fill") {
            SettingsToggleRow(
                title: L("顯示桌面懸浮球", "Show the floating ball"),
                note: L("浮在所有視窗上方。拖曳移動，左鍵展開面板，右鍵開選單", "Stays above all windows. Drag to move it, click to open the panel, right-click for the menu"),
                isOn: $settings.floatingBallEnabled
            )
            if settings.floatingBallEnabled {
                SettingsToggleRow(
                    title: L("貼右邊自動隱藏", "Hide at the Right Edge"),
                    note: L("收成右邊的把手，滑鼠移過去就滑出面板，離開後收回。拖曳面板頂端的小橫條可調整位置", "Becomes a handle at the right edge. Point at it to slide the panel out. Drag the small bar at the top of the panel to move it"),
                    isOn: $settings.floatingBallEdgeHide
                )
                // The edge handle shows none of these, so hide them instead of offering dead controls.
                if !settings.floatingBallEdgeHide {
                    stripOptions(.floatingBall, showIcon: settings.floatingBallStyle == .pill)
                    SettingsRow(title: L("懸浮球外觀", "Ball style")) {
                        OptionPicker(options: FloatingBallStyle.allCases, selection: $settings.floatingBallStyle) { Text($0.title) }
                    }
                    SettingsRow(title: L("不透明度", "Opacity")) {
                        OptionPicker(options: SettingsStore.floatingBallOpacityOptions, selection: opacity) {
                            Text("\(Int(($0 * 100).rounded()))%")
                        }
                    }
                }
            }
        }
    }

    /// Snapped to the offered levels, so a stored value that is slightly off still shows as selected.
    private var opacity: Binding<Double> {
        Binding(get: {
            SettingsStore.floatingBallOpacityOptions.first { abs($0 - settings.floatingBallOpacity) < 0.05 } ?? settings.floatingBallOpacity
        }, set: { settings.floatingBallOpacity = $0 })
    }

    // MARK: - OpenCode

    private var opencodeQuotaCard: some View {
        SettingsCard(title: L("OpenCode 額度（本機估算）", "OpenCode quota (local estimate)"), icon: "chevron.left.forwardslash.chevron.right") {
            SettingsRow(title: L("額度模式", "Quota mode"), note: opencodeModeHint) {
                OptionPicker(options: OpenCodeQuotaMode.allCases, selection: $settings.opencodeQuotaMode) { Text($0.title) }
            }
            if settings.opencodeQuotaMode == .custom {
                budgetRow(title: L("5 小時預算 (USD)", "5-hour budget (USD)"), value: $settings.opencodeSessionBudget)
                budgetRow(title: L("每週預算 (USD)", "Weekly budget (USD)"), value: $settings.opencodeWeeklyBudget)
            }
        }
    }

    private var opencodeModeHint: String {
        switch settings.opencodeQuotaMode {
        case .spendOnly: L("只讀取本機 opencode.db 的花費紀錄，不連網、不消耗額度。", "Reads the spend in your local opencode.db only. No network, no quota used.")
        case .go: L("只計 opencode-go 花費：5 小時 $12、每週 $30。各模型上限不同，百分比為估算。", "Counts opencode-go spend only: $12 per 5 hours, $30 per week. Limits differ by model, so the percentage is an estimate.")
        case .goPlus: L("只計 opencode-go 花費：5 小時 $48、每週 $120。各模型上限不同，百分比為估算。", "Counts opencode-go spend only: $48 per 5 hours, $120 per week. Limits differ by model, so the percentage is an estimate.")
        case .custom: L("以所有 provider 的本機花費對照你設定的預算。", "Compares local spend across all providers with the budget you set.")
        }
    }

    private func budgetRow(title: String, value: Binding<Double>) -> some View {
        SettingsRow(title: title) {
            TextField("", value: value, format: .number.precision(.fractionLength(0...2)))
                .textFieldStyle(.roundedBorder)
                .font(.rowTitle)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
                .accessibilityLabel(title)
        }
    }

    // MARK: - Where the quota numbers come from

    private var quotaUpdateCard: some View {
        SettingsCard(title: L("額度更新", "Quota refresh"), icon: "arrow.clockwise") {
            SettingsRow(title: L("背景自動更新", "Refresh in the background")) {
                OptionPicker(options: SettingsStore.refreshOptions, selection: $settings.refreshMinutes) { Text(L("\($0) 分", "\($0)m")) }
            }
            SettingsToggleRow(
                title: L("從 Claude Code 狀態列讀取額度", "Read the quota from Claude Code's status line"),
                note: L("即時且不易被限流。會修改 ~/.claude/settings.json（先備份，原本的狀態列照常顯示），關閉即還原", "Live, and rarely rate limited. Changes ~/.claude/settings.json (after a backup; your own status line still shows). Turning it off restores the file"),
                isOn: $settings.claudeStatusLineBridge
            )
            SettingsToggleRow(
                title: L("登入過期時改用桌面版 Claude 的登入", "Use the Claude desktop sign-in when the other one expires"),
                note: L("只讀取、不修改。macOS 詢問鑰匙圈授權時請選「永遠允許」，更新 App 後可能要關閉再開啟一次", "Reads only, changes nothing. Choose “Always Allow” when macOS asks for keychain access. You may need to turn this off and on after an update"),
                problem: desktopLoginProblem,
                isOn: Binding(get: { settings.claudeDesktopLogin }, set: setDesktopLogin)
            )
            .task {
                // Access can end without notice, for example after an update.
                guard settings.claudeDesktopLogin else { return }
                let problem = await Task.detached { ClaudeDesktopLogin.problem(mayAsk: false) }.value
                if settings.claudeDesktopLogin { desktopLoginProblem = problem }
            }
        }
    }

    /// Turns on only once macOS has granted access, so the switch never claims something that doesn't work.
    private func setDesktopLogin(_ on: Bool) {
        desktopLoginProblem = nil
        guard on else { settings.claudeDesktopLogin = false; return }
        guard !settings.askingForDesktopLogin else { return }
        settings.askingForDesktopLogin = true
        Task {
            let problem = await Task.detached { ClaudeDesktopLogin.problem(mayAsk: true) }.value
            settings.claudeDesktopLogin = problem == nil
            desktopLoginProblem = problem
            settings.askingForDesktopLogin = false
        }
    }

    // MARK: - What the app tells you by itself

    private var alertsCard: some View {
        SettingsCard(title: L("提醒", "Notifications"), icon: "bell.badge.fill") {
            SettingsToggleRow(
                title: L("額度警示與滿血重置通知", "Quota alerts and resets"),
                note: L("用量超過 80%、95%，預估會提早用完，或重置回滿時通知", "At 80% and 95% used, when you are likely to run out early, and when the quota is back to full"),
                isOn: $settings.notificationsEnabled
            )
            if settings.notificationsEnabled {
                SettingsToggleRow(
                    title: L("每週額度快過期提醒", "Unused weekly quota"),
                    note: L("7D 額度剩一半以上、24 小時內就要重置時，提醒一次", "One reminder when over half of the 7D quota is left and it resets within 24 hours"),
                    isOn: $settings.unusedWeeklyReminder
                )
            }
            SettingsToggleRow(
                title: L("顯示官方服務異常", "Show service incidents"),
                note: L("每 5 分鐘讀取 Claude 與 OpenAI 的公開狀態頁，不帶任何帳號資料", "Reads the public status pages of Claude and OpenAI every 5 minutes, without any account data"),
                isOn: $settings.serviceStatusEnabled
            )
        }
    }

    // MARK: - The app itself

    private var otherCard: some View {
        SettingsCard(title: L("其他", "General"), icon: "gearshape") {
            SettingsRow(title: L("語言", "Language")) {
                OptionPicker(options: AppLanguage.allCases, selection: $settings.language) { Text($0.title) }
            }
            ShortcutRecorder(shortcut: $settings.panelShortcut)
            SettingsToggleRow(title: L("登入 macOS 時自動啟動", "Open at login"), isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, newValue in
                    LaunchAtLogin.setEnabled(newValue)
                }
        }
    }

    private var versionCard: some View {
        SettingsCard(title: L("版本與 GitHub 更新", "Version and updates"), icon: "arrow.triangle.2.circlepath.circle.fill") {
            SettingsRow(title: "UsageView v\(UpdateService.currentVersion)", note: statusDescription, noteColor: statusColor) {
                updateButton
            }
            .lineLimit(2)
        }
    }

    @ViewBuilder
    private var updateButton: some View {
        if case .available(let version, _, _) = updater.status {
            Button {
                Task { await updater.performUpdate() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down.circle.fill")
                    Text(L("更新至 v\(version)", "Update to v\(version)"))
                }
                .font(.control)
                .foregroundStyle(Color.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Theme.positiveFill, in: Capsule())
                .fixedSize()
            }
            .buttonStyle(PressableButtonStyle())
        } else {
            Button {
                Task { await updater.checkForUpdates() }
            } label: {
                HStack(spacing: 5) {
                    if updater.status == .checking {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "icloud.and.arrow.down")
                    }
                    Text(updater.status == .checking ? L("檢查中…", "Checking…") : L("檢查更新", "Check for updates"))
                }
                .font(.control)
                .foregroundStyle(Theme.ink.opacity(0.9))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Theme.ink.opacity(0.10), in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 1))
                .fixedSize()
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(updater.status == .checking)
        }
    }

    private var statusDescription: String {
        switch updater.status {
        case .idle: L("來源：github.com/\(UpdateService.repo)", "Source: github.com/\(UpdateService.repo)")
        case .checking: L("正在向 GitHub 查詢最新 Release…", "Asking GitHub for the latest release…")
        case .upToDate(let msg): msg.text
        case .available(let v, let notes, _): L("發現新版本 v\(v)（\(notes)）", "Version v\(v) is available (\(notes))")
        case .updating(let msg): msg.text
        case .failed(let msg): msg.text
        }
    }

    private var statusColor: Color {
        switch updater.status {
        case .available: Theme.positive
        case .failed: Theme.alert
        default: Theme.ink.opacity(0.7)
        }
    }
}

private struct PillToggleButton: View {
    let title: String
    let icon: String
    let isOn: Bool
    let accent: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                Text(title)
            }
            .font(.control)
            .fixedSize()
            .foregroundStyle(isOn ? Theme.ink : Theme.ink.opacity(0.6))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(isOn ? accent.opacity(0.28) : Theme.ink.opacity(0.05)))
            .overlay(Capsule().strokeBorder(isOn ? accent.opacity(0.78) : Theme.ink.opacity(0.10), lineWidth: 0.9))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
