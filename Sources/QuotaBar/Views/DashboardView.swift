import AppKit
import QuotaBarCore
import SwiftUI

/// The menu bar panel, which the popover and the floating panel also size themselves to.
enum PanelSize {
    static let width: CGFloat = 428
    static let shareWidth: CGFloat = 404
}

struct DashboardView: View {
    @ObservedObject var store: SnapshotStore
    @ObservedObject var settings: SettingsStore
    @ObservedObject var updater: UpdateService
    @ObservedObject var controller: StatusItemController

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { _ in
            VStack(spacing: 6) {
                header
                cardsContent
                footer
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(width: PanelSize.width)
            .fixedSize(horizontal: true, vertical: true)
            .background(Theme.panelBackground)
            .environment(\.gaugeReveal, controller.gaugeReveal)
            .interfaceLanguage(settings.language)
        }
    }

    // MARK: - Compact Header

    private var header: some View {
        HStack(alignment: .center, spacing: 6) {
            AppIconImage(size: 32)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text("UsageView")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.ink)
                    Text("v\(UpdateService.currentVersion)")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.ink.opacity(0.6))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Theme.ink.opacity(0.08), in: Capsule())

                    if case .available(let newVer, _, _) = updater.status {
                        Button {
                            controller.openMainWindow(.settings)
                            Task { await updater.performUpdate() }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.system(size: 11, weight: .bold))
                                Text(L("有新版 v\(newVer)", "Get v\(newVer)"))
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .foregroundStyle(Theme.adaptive(0xFFFFFF, 0x191919))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Theme.positiveFill, in: Capsule())
                        }
                        .buttonStyle(PressableButtonStyle())
                        .help(L("點擊立即自動下載並更新至 v\(newVer)", "Click to download and install v\(newVer)"))
                    }
                }
                Text(updatedSubtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.ink.opacity(0.6))
            }

            Spacer()

            Button {
                settings.showRemaining.toggle()
            } label: {
                Text(settings.showRemaining ? L("剩餘 %", "% left") : L("已用 %", "% used"))
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.ink.opacity(0.90))
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 3.5)
                    .background(Theme.cardBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 1))
            }
            .buttonStyle(PressableButtonStyle())
            .help(L("點擊切換「已用 %」與「剩餘 %」", "Click to switch between % used and % left"))

            Button {
                Task {
                    guard await store.refresh(manual: true), !store.isRefreshing, store.panelProviders.allSatisfy({ store.states[$0]?.error == nil }) else { return }
                    withAnimation(Motion.quick) { justRefreshed = true }
                    try? await Task.sleep(for: .seconds(1.5))
                    withAnimation(Motion.quick) { justRefreshed = false }
                }
            } label: {
                Image(systemName: justRefreshed ? "checkmark" : "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(justRefreshed ? Theme.positive : Theme.ink.opacity(0.90))
                    .contentTransition(.opacity)
                    // Scoped animation: only the rotation repeats; layout moves (popover resize) must not.
                    .animation(Motion.allow(store.isRefreshing ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default)) {
                        $0.rotationEffect(.degrees(store.isRefreshing ? 360 : 0))
                    }
                    .opacity(store.isRefreshing ? 0.6 : 1) // still visible as busy without motion
                    .frame(width: 25, height: 25)
                    .background(Theme.cardBackground, in: Circle())
                    .overlay(Circle().strokeBorder(Theme.cardBorder, lineWidth: 1))
            }
            .buttonStyle(PressableButtonStyle())
            .help(L("立即重新整理（⌘R）", "Refresh now (⌘R)"))
            .accessibilityLabel(store.isRefreshing ? L("重新整理中", "Refreshing") : justRefreshed ? L("已更新", "Updated") : L("立即重新整理", "Refresh Now"))
            .keyboardShortcut("r")
        }
    }

    private var syncInterval: String {
        L("每 \(settings.refreshMinutes)m 自動同步", "every \(settings.refreshMinutes)m")
    }

    private var updatedSubtitle: String {
        guard let date = store.lastUpdated else { return L("唯讀查詢 · \(syncInterval)", "Read-only · \(syncInterval)") }
        let stale = Date().timeIntervalSince(date) >= 3600
        return L("\(Theme.updatedText(date)) · \(stale ? "點擊右上立即重試" : syncInterval)", "\(Theme.updatedText(date)) · \(stale ? "press refresh to retry" : syncInterval)")
    }

    // MARK: - Cards Content (Always shows all enabled panel providers)

    @ViewBuilder
    private var cardsContent: some View {
        let visible = store.panelProviders
        if visible.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 20))
                    .foregroundStyle(Theme.ink.opacity(0.6))
                Text(L("目前未勾選任何面板顯示服務", "No service is set to show in the panel"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.ink.opacity(0.85))
                Button(L("前往設定調整", "Open Settings")) {
                    controller.openMainWindow(.settings)
                }
                .buttonStyle(PressableButtonStyle())
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Theme.ink.opacity(0.12), in: Capsule())
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Theme.cardBackground)
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 1))
            )
        } else {
            VStack(spacing: 7) {
                ForEach(visible) { id in
                    ProviderCardView(
                        provider: id,
                        state: store.states[id] ?? ProviderState(),
                        showRemaining: settings.showRemaining,
                        onToggleMode: { settings.showRemaining.toggle() },
                        isOffline: !store.isOnline,
                        incident: store.serviceIncidents[id],
                        onOpenStats: {
                            controller.openMainWindow(.stats, statsProvider: id)
                        }
                    )
                }
            }
        }
    }

    // MARK: - Compact Footer

    @State private var sharedDashboardToast = false
    @State private var justRefreshed = false

    /// The English words are wider and the six buttons share one row.
    private var footerTextSize: CGFloat { AppLanguage.isEnglish ? 11.5 : 12.5 }

    private var footer: some View {
        HStack(spacing: AppLanguage.isEnglish ? 4 : 5) {
            Button {
                controller.openMainWindow(.settings)
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "slider.horizontal.3")
                    Text(L("設定", "Settings"))
                }
                .font(.system(size: footerTextSize, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(Theme.ink.opacity(0.85))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.cardBackground, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 1))
            }
            .buttonStyle(PressableButtonStyle())
            .help(L("開啟設定（⌘,）", "Open Settings (⌘,)"))
            .keyboardShortcut(",")

            if !store.panelProviders.isEmpty {
                Button {
                    controller.openMainWindow(.stats)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chart.bar.xaxis")
                            .font(.system(size: 11.5))
                        Text(L("統計表", "Stats"))
                            .font(.system(size: footerTextSize, weight: .semibold, design: .rounded))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(Theme.ink.opacity(0.85))
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 4)
                    .background(Theme.cardBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 1))
                }
                .buttonStyle(PressableButtonStyle())
                .help(L("查看 Token 與花費統計表（當日 · 週 · 月）", "Tokens and spend by day, week and month"))

                Button {
                    controller.openMainWindow(.conversations)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 11.5))
                        Text(L("對話管理", "Chats"))
                            .font(.system(size: footerTextSize, weight: .semibold, design: .rounded))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(Theme.ink.opacity(0.85))
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 4)
                    .background(Theme.cardBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 1))
                }
                .buttonStyle(PressableButtonStyle())
                .help(L("管理本地對話紀錄與釋放硬碟空間", "Manage local chats and free disk space"))

                Button {
                    controller.openMainWindow(.tools)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "puzzlepiece.extension")
                            .font(.system(size: 11.5))
                        Text(L("工具", "Tools"))
                            .font(.system(size: footerTextSize, weight: .semibold, design: .rounded))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(Theme.ink.opacity(0.85))
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 4)
                    .background(Theme.cardBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 1))
                }
                .buttonStyle(PressableButtonStyle())
                .help(L("開啟獨立視窗，管理 OpenCode / Claude Code / Codex 的 Skill、MCP、Plugin", "Manage the skills, MCP servers and plugins of OpenCode, Claude Code and Codex"))

                Button {
                    ShareExporter.shareAllCards(store: store, showRemaining: settings.showRemaining)
                    withAnimation(Motion.quick) { sharedDashboardToast = true }
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(2))
                        withAnimation(Motion.quick) { sharedDashboardToast = false }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: sharedDashboardToast ? "checkmark.circle.fill" : "square.and.arrow.up")
                            .font(.system(size: 11.5))
                        Text(sharedDashboardToast ? L("已複製", "Copied") : L("分享", "Share"))
                            .font(.system(size: footerTextSize, weight: .semibold, design: .rounded))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(sharedDashboardToast ? Theme.positive : Theme.ink.opacity(0.82))
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 4)
                    .background(Theme.cardBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 1))
                }
                .buttonStyle(PressableButtonStyle())
                .help(L("開啟 macOS 原生分享選單並同步複製總覽圖卡到剪貼簿", "Open the macOS share menu and copy the overview image"))
            }

            Spacer(minLength: 4)

            Button(L("結束", "Quit")) {
                NSApp.terminate(nil)
            }
            .buttonStyle(PressableButtonStyle())
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(Theme.ink.opacity(0.60))
            .help(L("結束 UsageView（⌘Q）", "Quit UsageView (⌘Q)"))
            .keyboardShortcut("q")
        }
    }
}

// MARK: - Provider Card (Neutral Surface + Provider Logo)

struct ProviderCardView: View {
    let provider: ProviderID
    let state: ProviderState
    let showRemaining: Bool
    let onToggleMode: () -> Void
    var isSnapshotExport: Bool = false
    var isOffline: Bool = false
    var incident: ServiceIncident? = nil
    var onOpenStats: (() -> Void)? = nil

    @State private var isHovered = false
    @State private var copiedToast = false
    @State private var terminalFailed = false

    private var lines: [MetricLine] { state.snapshot?.lines ?? [] }

    /// Always one line. Each step gives up one thing more: the word "Cached", the advice's words, the end of the plan name.
    private func titleRow(shortened: Int) -> some View {
        HStack(spacing: 5.5) {
            ProviderLogoView(provider: provider, size: 14.5, tinted: true)
            Text(provider.displayName)
                .font(.system(size: 15.5, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.ink)
                .fixedSize()

            if let plan = state.snapshot?.planTitle, !plan.isEmpty {
                PlanBadgeView(plan: plan, color: Theme.accent(provider), canShorten: shortened > 2)
            }

            if state.snapshot != nil, isOffline || state.error != nil {
                HStack(spacing: 2.5) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 10.5))
                    if shortened < 1 {
                        Text(L("快取", "Cached"))
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .fixedSize()
                    }
                }
                .foregroundStyle(Theme.ink.opacity(0.6))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Theme.ink.opacity(0.07), in: Capsule())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L("快取", "Cached"))
                .help(isOffline
                      ? L("目前離線，顯示上次成功同步的快取資料，恢復連線後會自動更新", "You are offline. This is the last synced data, and it updates when you are back online")
                      : L("最近一次更新失敗，目前顯示上次成功同步的快取資料（\(state.error ?? "")）", "The last update failed. This is the last synced data (\(state.error ?? ""))"))
            }

            Spacer(minLength: 2)

            if let headline = state.snapshot?.headlinePace() {
                PaceChip(pace: headline.pace, kind: headline.kind, short: shortened > 1)
            }
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 11) {
            Group {
                if provider == .opencode && lines.isEmpty {
                    ZStack {
                        Circle().strokeBorder(Theme.ink.opacity(0.10), lineWidth: 4.8)
                        if let today = state.snapshot?.localSpend?.todayCostUSD {
                            VStack(spacing: 0) {
                                Text(MenuBarStripView.spendText(today))
                                    .font(.system(size: 14.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(Theme.ink)
                                    .monospacedDigit()
                                    .minimumScaleFactor(0.7)
                                Text(L("今日", "today"))
                                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(Theme.ink.opacity(0.65))
                            }
                        } else {
                            ProviderLogoView(provider: provider, size: 22, tinted: true)
                        }
                    }
                    .frame(width: 68, height: 68)
                } else {
                    Button(action: onToggleMode) {
                        DualRingGauge(provider: provider, lines: lines, showRemaining: showRemaining, size: 68, lineWidth: 5.2)
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .help(L("點擊切換「已用 %」與「剩餘 %」", "Click to switch between % used and % left"))
                    .accessibilityLabel(state.snapshot?.summary(showRemaining: showRemaining) ?? L("\(provider.displayName)：尚無資料", "\(provider.displayName): no data yet"))
                    .accessibilityHint(showRemaining ? L("切換為已用 %", "Switch to % used") : L("切換為剩餘 %", "Switch to % left"))
                }
            }
            .opacity(state.isStale ? 0.65 : 1.0)

            VStack(alignment: .leading, spacing: 4.5) {
                HStack(spacing: 5.5) {
                    ViewThatFits(in: .horizontal) {
                        ForEach(0..<4, id: \.self) { titleRow(shortened: $0) }
                    }

                    if !isSnapshotExport && !lines.isEmpty {
                        Button {
                            triggerShare(openPicker: true)
                        } label: {
                            HStack(spacing: 2.5) {
                                Image(systemName: copiedToast ? "checkmark" : "square.and.arrow.up")
                                    .font(.system(size: 11, weight: .bold))
                                if copiedToast {
                                    Text(L("已複製", "Copied"))
                                        .font(.system(size: 10, weight: .bold, design: .rounded))
                                }
                            }
                            .foregroundStyle(copiedToast ? Theme.positive : Theme.ink.opacity(isHovered ? 0.88 : 0.6))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule().fill(copiedToast ? Theme.positive.opacity(0.18) : Theme.ink.opacity(isHovered ? 0.12 : 0.05))
                            )
                        }
                        .buttonStyle(PressableButtonStyle())
                        .help(L("分享 \(provider.displayName) 額度圖卡（開啟 macOS 分享選單並複製到剪貼簿）", "Share the \(provider.displayName) card (opens the share menu and copies the image)"))
                        .accessibilityLabel(copiedToast ? L("已複製", "Copied") : L("分享 \(provider.displayName) 圖卡", "Share the \(provider.displayName) card"))
                    }
                }

                if let incident {
                    Button {
                        if let url = ServiceStatus.pageURL(for: provider) { NSWorkspace.shared.open(url) }
                    } label: {
                        Label(L("\(incident.service) 官方回報：\(incident.level.title)", "\(incident.service) reports: \(incident.level.title)"), systemImage: "exclamationmark.icloud.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(incident.level == .maintenance ? Theme.ink.opacity(0.65) : Theme.alert)
                    }
                    .buttonStyle(PressableButtonStyle())
                    .help(L("開啟官方服務狀態頁", "Open the service status page"))
                }

                if lines.isEmpty {
                    if isOffline {
                        Text(L("目前離線，恢復連線後會自動更新", "Offline. Updates when you are back online"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.ink.opacity(0.6))
                    } else if let error = state.error {
                        Text(error)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.alert)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if provider == .opencode, state.snapshot != nil {
                        Text(L("本機花費統計 · 未設定額度上限", "Local spend · no quota set"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.ink.opacity(0.6))
                    } else {
                        Text(state.isRefreshing ? L("讀取中…", "Loading…") : L("尚無資料，請按右上角重新整理", "No data yet. Press refresh at the top right"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.ink.opacity(0.6))
                    }
                } else {
                    VStack(spacing: 3.5) {
                        ForEach(lines) { line in
                            MetricBarRow(
                                provider: provider,
                                line: line,
                                showRemaining: showRemaining,
                                showDetail: isHovered
                            )
                        }
                    }
                    .opacity(state.isStale ? 0.78 : 1.0)
                }

                if let message = state.staleErrorMessage(isOffline: isOffline) {
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.alert)
                        .fixedSize(horizontal: false, vertical: true)
                    if state.isRateLimited {
                        Text(L("手動重新整理可能讓限流更久，請耐心等候", "Refreshing by hand can make the limit last longer"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.ink.opacity(0.6))
                    }
                }

                if provider == .claude, state.loginExpired, !isOffline, !isSnapshotExport {
                    Button {
                        Task {
                            // Claude Code renews its own login when it starts; /status sends no message.
                            let opened = await Task.detached { ToolingActions.openInTerminal("claude /status") }.value
                            terminalFailed = !opened
                        }
                    } label: {
                        Label(L("更新登入", "Renew sign-in"), systemImage: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.ink.opacity(0.88))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Theme.ink.opacity(0.09)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .onDisappear { terminalFailed = false }
                    .help(L("在「終端機」開啟 Claude Code，由它更新登入；完成後約一分半鐘內會自動恢復", "Opens Claude Code in Terminal, which renews the sign-in. This card recovers within about 90 seconds"))
                    if terminalFailed {
                        Text(L("無法開啟「終端機」，請自行開啟並執行 claude", "Could not open Terminal. Open it yourself and run claude"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.alert)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let snap = state.snapshot, snap.localSpend?.hasAnyUsage == true || snap.extraUsageText != nil {
                    CardSpendFooterRow(spend: snap.localSpend, extraUsageText: snap.extraUsageText?.text, onOpenStats: onOpenStats)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Theme.cardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(isHovered ? Theme.cardHoverBorder : Theme.cardBorder, lineWidth: 1)
                )
        )
        .onHover { hovering in
            withAnimation(Motion.quick) { isHovered = hovering }
        }
        .contextMenu {
            Button {
                triggerShare(openPicker: true)
            } label: {
                Label(L("分享 \(provider.displayName) 圖卡 (AirDrop / 訊息…)", "Share the \(provider.displayName) card (AirDrop / Messages…)"), systemImage: "square.and.arrow.up")
            }
            Button {
                triggerShare(openPicker: false)
            } label: {
                Label(L("複製 \(provider.displayName) 圖卡到剪貼簿", "Copy the \(provider.displayName) card"), systemImage: "doc.on.doc")
            }
            Divider()
            Button {
                onToggleMode()
            } label: {
                Label(showRemaining ? L("切換為「已用 %」", "Switch to % Used") : L("切換為「剩餘 %」", "Switch to % Left"), systemImage: "percent")
            }
        }
    }

    @MainActor
    private func triggerShare(openPicker: Bool) {
        ShareExporter.shareSingleCard(
            provider: provider,
            state: state,
            showRemaining: showRemaining,
            openPicker: openPicker
        )
        withAnimation(Motion.quick) { copiedToast = true }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            withAnimation(Motion.quick) { copiedToast = false }
        }
    }
}

private struct PlanBadgeView: View {
    let plan: String
    let color: Color
    var canShorten = false

    var body: some View {
        Text(plan)
            .font(.system(size: 11.5, weight: .bold, design: .rounded))
            .lineLimit(1)
            .fixedSize(horizontal: !canShorten, vertical: false)
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.15), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.38), lineWidth: 0.7))
            .help(plan)
    }
}

private struct CardSpendFooterRow: View {
    let spend: LocalSpendSummary?
    let extraUsageText: String?
    var onOpenStats: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2.5) {
            if let spend, spend.hasAnyUsage {
                Button {
                    onOpenStats?()
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: "dollarsign.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.adaptive(0x1C6B41, 0x53C08F))
                        // The largest size that shows all three amounts; minimumScaleFactor can shrink far more than needed.
                        ViewThatFits(in: .horizontal) {
                            ForEach([12, 11.5, 11, 10.5, 10, 9.5, 9, 8.5, 8, 7.5, 7], id: \.self) { size in
                                Text(spendLabel(spend))
                                    .font(.system(size: size, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(Theme.ink.opacity(0.78))
                                    .lineLimit(1)
                                    .rolling(spend.monthCostUSD)
                            }
                        }
                        .layoutPriority(1)
                        Spacer(minLength: 0)
                        HStack(spacing: 2) {
                            Text(L("統計表", "Stats"))
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        .fixedSize()
                        .foregroundStyle(Theme.adaptive(0x1C6B41, 0x53C08F))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
            }
            if let extra = extraUsageText {
                HStack(spacing: 4.5) {
                    Image(systemName: "creditcard.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.adaptive(0x2A5F9E, 0x8FC7FF))
                    Text(extra)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Theme.adaptive(0x2A5F9E, 0x8FC7FF))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.top, 1.5)
        .help(L("點擊查看詳細額度與 Token 用量統計表（100% 本機離線統計）", "Open the detailed usage statistics (calculated on this Mac)"))
    }

    private func spendLabel(_ s: LocalSpendSummary) -> String {
        let today = formatCostBrief(s.todayCostUSD)
        let week = formatCostBrief(s.weekCostUSD)
        let month = formatCostBrief(s.monthCostUSD)
        return L("今日 \(today) · 7D \(week) · 30D \(month)", "1D \(today) · 7D \(week) · 30D \(month)")
    }

    private func formatCostBrief(_ cost: Double) -> String {
        if cost >= 1_000_000 {
            return String(format: "$%.2fM", cost / 1_000_000)
        } else if cost >= 1_000 {
            return String(format: "$%.2fK", cost / 1_000)
        } else {
            return String(format: "$%.2f", cost)
        }
    }

    static func formatTokens(_ n: Int) -> String {
        if n >= 1_000_000_000 {
            return String(format: "%.2fB tok", Double(n) / 1_000_000_000)
        } else if n >= 1_000_000 {
            return String(format: "%.1fM tok", Double(n) / 1_000_000)
        } else if n >= 1_000 {
            return String(format: "%.0fK tok", Double(n) / 1_000)
        }
        return "\(n) tok"
    }
}

@MainActor
private enum ShareExporter {
    /// An image has no window to take its appearance from, so exported cards use the app's.
    static var scheme: ColorScheme {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }

    static func shareSingleCard(
        provider: ProviderID,
        state: ProviderState,
        showRemaining: Bool,
        openPicker: Bool
    ) {
        let view = ShareCardSnapshotView(
            provider: provider,
            state: state,
            showRemaining: showRemaining
        )
        renderAndShare(view: view, fileName: "UsageView-\(provider.displayName).png", openPicker: openPicker)
    }

    static func shareAllCards(store: SnapshotStore, showRemaining: Bool) {
        let providers = store.panelProviders
        let view = ShareAllCardsSnapshotView(
            providers: providers,
            states: store.states,
            showRemaining: showRemaining
        )
        renderAndShare(view: view, fileName: "UsageView-Overview.png", openPicker: true)
    }

    private static func renderAndShare<V: View>(view: V, fileName: String, openPicker: Bool) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        guard let nsImage = renderer.nsImage else { return }

        // 1. Always copy to clipboard for instant ⌘V pasting
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([nsImage])

        // 2. Write a named PNG file so AirDrop, Messages, Mail, and Finder receive a proper .png file
        var shareItems: [Any] = [nsImage]
        if let tiff = nsImage.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
            if (try? png.write(to: fileURL, options: .atomic)) != nil {
                shareItems = [fileURL]
            }
        }

        // 3. Present native macOS Share menu (`NSSharingServicePicker`) at the current cursor location
        guard openPicker,
              // The window under the pointer first: the floating ball's edge dashboard is never key on a right-click.
              let window = NSApp.window(withWindowNumber: NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0))
                ?? NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }),
              let contentView = window.contentView
        else { return }
        let mouseInWindow = window.mouseLocationOutsideOfEventStream
        let pointInView = contentView.convert(mouseInWindow, from: nil)
        let anchorRect = NSRect(x: pointInView.x - 8, y: pointInView.y - 8, width: 16, height: 16)
        let picker = NSSharingServicePicker(items: shareItems)
        picker.show(relativeTo: anchorRect, of: contentView, preferredEdge: .minY)
    }
}

private struct ShareCardSnapshotView: View {
    let provider: ProviderID
    let state: ProviderState
    let showRemaining: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProviderCardView(
                provider: provider,
                state: state,
                showRemaining: showRemaining,
                onToggleMode: {},
                isSnapshotExport: true
            )
            HStack {
                AppIconImage(size: 16)
                Text("UsageView for macOS · github.com/liaw-boy/UsageView")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Theme.ink.opacity(0.6))
                Spacer()
                Text(showRemaining ? L("剩餘 %", "% left") : L("已用 %", "% used"))
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.ink.opacity(0.6))
            }
            .padding(.horizontal, 4)
        }
        .padding(12)
        .frame(width: PanelSize.shareWidth)
        .background(Theme.panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.ink.opacity(0.16), lineWidth: 1))
        .padding(8)
        .background(Theme.adaptive(0xE7E7E4, 0x171A1F))
        .environment(\.colorScheme, ShareExporter.scheme)
    }
}

struct ShareAllCardsSnapshotView: View {
    let providers: [ProviderID]
    let states: [ProviderID: ProviderState]
    let showRemaining: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                AppIconImage(size: 22)
                Text("UsageView")
                    .font(.system(size: 15.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Text(showRemaining ? L("剩餘 %", "% left") : L("已用 %", "% used"))
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.ink.opacity(0.65))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Theme.cardBackground, in: Capsule())
            }
            .padding(.horizontal, 2)

            ForEach(providers) { id in
                ProviderCardView(
                    provider: id,
                    state: states[id] ?? ProviderState(),
                    showRemaining: showRemaining,
                    onToggleMode: {},
                    isSnapshotExport: true
                )
            }

            HStack {
                Text("github.com/liaw-boy/UsageView")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Theme.ink.opacity(0.6))
                Spacer()
            }
            .padding(.horizontal, 4)
        }
        .padding(12)
        .frame(width: PanelSize.shareWidth)
        .background(Theme.panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.ink.opacity(0.16), lineWidth: 1))
        .padding(8)
        .background(Theme.adaptive(0xE7E7E4, 0x171A1F))
        .environment(\.colorScheme, ShareExporter.scheme)
    }
}

private struct MetricBarRow: View {
    let provider: ProviderID
    let line: MetricLine
    let showRemaining: Bool
    let showDetail: Bool
    @Environment(\.gaugeReveal) private var reveal

    private var color: Color {
        if line.pool == "argon" && line.usedPercent < 80 {
            return Theme.argon
        }
        return Theme.ringColor(for: provider, usedPercent: line.usedPercent, secondaryPool: line.pool == "3p")
    }

    var body: some View {
        GeometryReader { geo in
            // Follow the active display mode: remaining % fills from 100% down; used % fills from 0% up.
            let barFraction = (showRemaining ? line.remainingPercent : line.usedPercent) / 100.0
            let fillWidth = max(barFraction > 0.005 ? 4 : 0, geo.size.width * CGFloat(barFraction * reveal))
            // Even-pace time tick aligns with the bar direction (remaining time in remaining mode, elapsed time in used mode).
            let tickFraction = line.timeElapsedFraction().map { showRemaining ? (1.0 - $0) : $0 }

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Theme.ink.opacity(0.06))
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(color.opacity(0.35))
                    .frame(width: fillWidth)
                    .animation(Motion.value, value: barFraction)

                // Even-pace time tick mark (where steady linear usage would be right now)
                if let tick = tickFraction {
                    let tickX = min(max(3, geo.size.width * CGFloat(tick)), geo.size.width - 3)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Theme.ink.opacity(0.75))
                        .frame(width: 1.5, height: 17)
                        .shadow(color: Theme.adaptive(0xFFFFFF, 0x000000).opacity(0.6), radius: 1)
                        .offset(x: tickX - 0.75)
                        .animation(Motion.value, value: showRemaining)
                }

                HStack(spacing: 4) {
                    Text(displayLabel)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.ink.opacity(0.94))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 4)

                    HStack(spacing: 0) {
                        if !isWaitingForNewWindow {
                            Text(Theme.formattedPercent(line.usedPercent, showRemaining: showRemaining))
                                .rolling(showRemaining ? line.remainingPercent : line.usedPercent)
                        }
                        Text(trailingText)
                    }
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Theme.ink.opacity(0.88))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 7)
            }
        }
        .frame(height: 24)
        .help(tooltipText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tooltipText)
    }

    private var displayLabel: String {
        line.label
            .replacingOccurrences(of: "Gemini 4 Argon", with: "Argon")
            .replacingOccurrences(of: "5 小時", with: "5H") // untranslated
            .replacingOccurrences(of: "5h", with: "5H")
            .replacingOccurrences(of: "每週 · ", with: "") // untranslated
            .replacingOccurrences(of: "每週", with: "7D") // untranslated
    }

    /// The window already rolled over, so the cached percentage describes a window that no longer exists.
    private var isWaitingForNewWindow: Bool {
        line.isWaitingForNewWindow()
    }

    /// What follows the percentage.
    private var trailingText: String {
        if line.isNotStarted { return L(" · 可用", " · available") }
        guard let reset = line.resetsAt else { return "" }
        if isWaitingForNewWindow { return L("已重置 · 待更新", "reset · waiting for update") }
        if showDetail { return " · \(Self.exactResetText(reset))" }
        let secs = max(0, Int(reset.timeIntervalSinceNow))
        let h = secs / 3600
        let m = (secs % 3600) / 60
        let rel = h >= 24 ? "\(h / 24)d \(h % 24)h" : (h > 0 ? "\(h)h \(m)m" : "\(m)m")
        return " · \(rel)"
    }

    /// Exact reset moment shown while the card is hovered: "今天 21:35", "明天 03:10" or "06/12 21:35".
    static func exactResetText(_ reset: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = clockText(reset, calendar: calendar)
        if calendar.isDate(reset, inSameDayAs: now) { return L("今天 \(time)", "today \(time)") }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(reset, inSameDayAs: tomorrow) {
            return L("明天 \(time)", "tomorrow \(time)")
        }
        return clockText(reset, "MMddjmm", calendar: calendar)
    }

    private var tooltipText: String {
        if isWaitingForNewWindow { return L("\(displayLabel)：\(trailingText)", "\(displayLabel): \(trailingText)") }
        let exactRemain = String(format: "%.2f%%", line.remainingPercent)
        let exactUsed = String(format: "%.2f%%", line.usedPercent)
        guard let reset = line.resetsAt, !line.isNotStarted else {
            return L("\(displayLabel)：剩餘 \(exactRemain)（已用 \(exactUsed)）· 隨時可用", "\(displayLabel): \(exactRemain) left (\(exactUsed) used) · ready to use")
        }
        let when = clockText(reset, "MMddEjmm")
        return L("\(displayLabel)：剩餘 \(exactRemain)（已用 \(exactUsed)）· 重設時間 \(when)", "\(displayLabel): \(exactRemain) left (\(exactUsed) used) · resets \(when)")
    }
}

private struct PaceChip: View {
    let pace: Pace
    let kind: WindowKind
    var short = false

    private var window: String { kind == .session ? "5H" : "7D" }

    private var reason: String {
        kind == .session ? L("依 5 小時額度建議；5 小時和每週額度取較緊的一個", "Based on the 5-hour quota, the tighter of 5-hour and weekly")
            : L("依每週額度建議；5 小時和每週額度取較緊的一個", "Based on the weekly quota, the tighter of 5-hour and weekly")
    }

    private var label: String {
        switch pace {
        case .useFaster: L("快一點用", "Use more")
        case .comfortable: L("放心用", "On track")
        case .slowDown: L("少用一點", "Ease off")
        case .conserve: L("省著點用", "Save it")
        case .almostGone: L("要沒了！", "Almost out!")
        }
    }

    private var icon: String {
        switch pace {
        case .useFaster: "bolt.fill"
        case .comfortable: "hand.thumbsup.fill"
        case .slowDown: "tortoise.fill"
        case .conserve: "exclamationmark.triangle.fill"
        case .almostGone: "flame.fill"
        }
    }

    private var tint: Color {
        switch pace {
        case .useFaster: Theme.adaptive(0x1C6B41, 0x38E0AD)
        case .comfortable: Theme.adaptive(0x2A5F9E, 0x73B8FF)
        case .slowDown: Theme.adaptive(0x80520A, 0xFFC23D)
        case .conserve: Theme.adaptive(0x80520A, 0xFF8538)
        case .almostGone: Theme.critical
        }
    }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 10, weight: .bold))
            Text(short ? window : "\(window) \(label)")
        }
            .font(.system(size: 11.5, weight: .bold, design: .rounded))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(tint.opacity(0.18), in: Capsule())
            .help(short ? "\(label) · \(reason)" : reason)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(window) \(label)")
            .accessibilityHint(reason)
    }
}
