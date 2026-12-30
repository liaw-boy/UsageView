import AppKit
import QuotaBarCore
import SwiftUI

struct DashboardView: View {
    @ObservedObject var store: SnapshotStore
    @ObservedObject var settings: SettingsStore
    @ObservedObject var updater: UpdateService
    @ObservedObject var controller: StatusItemController

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { _ in
            VStack(spacing: 6) {
                if controller.showingSettings {
                    header
                    SettingsView(settings: settings, updater: updater)
                    footer
                } else if controller.showingConversations {
                    ConversationManagerView(
                        settings: settings,
                        onBack: {
                            withAnimation(Motion.quick) {
                                controller.showingConversations = false
                            }
                        }
                    )
                } else if controller.showingStats {
                    UsageStatisticsView(
                        store: store,
                        initialProvider: controller.statsProvider,
                        onBack: {
                            withAnimation(Motion.quick) {
                                controller.showingStats = false
                            }
                        }
                    )
                } else {
                    header
                    cardsContent
                    footer
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(width: 392)
            .fixedSize(horizontal: true, vertical: true)
            .background(Theme.panelBackground)
            .environment(\.gaugeReveal, controller.gaugeReveal)
        }
    }

    // MARK: - Compact Header

    private var header: some View {
        HStack(alignment: .center, spacing: 6) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.ink.opacity(0.85))

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(controller.showingSettings ? "偏好設定" : "UsageView")
                        .font(.system(size: 15.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.ink)
                    Text("v\(UpdateService.currentVersion)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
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
                                    .font(.system(size: 9.5, weight: .bold))
                                Text("有新版 v\(newVer)")
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .foregroundStyle(Theme.adaptive(0xFFFFFF, 0x191919))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Theme.positiveFill, in: Capsule())
                        }
                        .buttonStyle(PressableButtonStyle())
                        .help("點擊立即自動下載並更新至 v\(newVer)")
                    }
                }
                Text(updatedSubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.ink.opacity(0.6))
            }

            Spacer()

            Button {
                settings.showRemaining.toggle()
            } label: {
                Text(settings.showRemaining ? "剩餘 %" : "已用 %")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.ink.opacity(0.90))
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 3.5)
                    .background(Theme.cardBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 1))
            }
            .buttonStyle(PressableButtonStyle())
            .help("點擊切換「已用 %」與「剩餘 %」")

            Button {
                Task {
                    guard await store.refresh(manual: true), !store.isRefreshing, store.panelProviders.allSatisfy({ store.states[$0]?.error == nil }) else { return }
                    withAnimation(Motion.quick) { justRefreshed = true }
                    try? await Task.sleep(for: .seconds(1.5))
                    withAnimation(Motion.quick) { justRefreshed = false }
                }
            } label: {
                Image(systemName: justRefreshed ? "checkmark" : "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .semibold))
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
            .help("立即重新整理（⌘R）")
            .accessibilityLabel(store.isRefreshing ? "重新整理中" : justRefreshed ? "已更新" : "立即重新整理")
            .keyboardShortcut("r")
        }
    }

    private var syncInterval: String {
        "每 \(settings.refreshMinutes)m 自動同步"
    }

    private var updatedSubtitle: String {
        guard let date = store.lastUpdated else { return "唯讀查詢 · \(syncInterval)" }
        let stale = Date().timeIntervalSince(date) >= 3600
        return "\(Theme.updatedText(date)) · \(stale ? "點擊右上立即重試" : syncInterval)"
    }

    // MARK: - Cards Content (Always shows all enabled panel providers)

    @ViewBuilder
    private var cardsContent: some View {
        let visible = store.panelProviders
        if visible.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 18))
                    .foregroundStyle(Theme.ink.opacity(0.6))
                Text("目前未勾選任何面板顯示服務")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.ink.opacity(0.85))
                Button("前往設定調整") {
                    controller.openMainWindow(.settings)
                }
                .buttonStyle(PressableButtonStyle())
                .font(.system(size: 11, weight: .semibold))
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

    private var footer: some View {
        HStack(spacing: 5) {
            Button {
                controller.openMainWindow(.settings)
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "slider.horizontal.3")
                    Text("設定")
                }
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(Theme.ink.opacity(0.85))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.cardBackground, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 1))
            }
            .buttonStyle(PressableButtonStyle())
            .help("開啟設定（⌘,）")
            .keyboardShortcut(",")

            if !controller.showingSettings && !store.panelProviders.isEmpty {
                Button {
                    controller.openMainWindow(.stats)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chart.bar.xaxis")
                            .font(.system(size: 10))
                        Text("統計表")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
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
                .help("查看 Token 與花費統計表（當日 · 週 · 月）")

                Button {
                    controller.openMainWindow(.conversations)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 10))
                        Text("對話管理")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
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
                .help("管理本地對話紀錄與釋放硬碟空間")

                Button {
                    controller.openMainWindow(.tools)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "puzzlepiece.extension")
                            .font(.system(size: 10))
                        Text("工具")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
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
                .help("開啟獨立視窗，管理 OpenCode / Claude Code / Codex 的 Skill、MCP、Plugin")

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
                            .font(.system(size: 10))
                        Text(sharedDashboardToast ? "已複製" : "分享")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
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
                .help("開啟 macOS 原生分享選單並同步複製總覽圖卡到剪貼簿")
            }

            Spacer(minLength: 4)

            Button("結束") {
                NSApp.terminate(nil)
            }
            .buttonStyle(PressableButtonStyle())
            .font(.system(size: 11.5, weight: .medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(Theme.ink.opacity(0.60))
            .help("結束 UsageView（⌘Q）")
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

    private var headlinePace: Pace? {
        if provider == .antigravity,
           let gemini = lines.first(where: { $0.kind == .session && $0.pool == "gemini" }) {
            return gemini.pace
        }
        return lines.first(where: { $0.kind == .session })?.pace ?? lines.first?.pace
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
                                    .font(.system(size: 13, weight: .bold, design: .rounded))
                                    .foregroundStyle(Theme.ink)
                                    .monospacedDigit()
                                    .minimumScaleFactor(0.7)
                                Text("今日")
                                    .font(.system(size: 8, weight: .semibold, design: .rounded))
                                    .foregroundStyle(Theme.ink.opacity(0.65))
                            }
                        } else {
                            ProviderLogoView(provider: provider, size: 22, tinted: true)
                        }
                    }
                    .frame(width: 62, height: 62)
                } else {
                    Button(action: onToggleMode) {
                        DualRingGauge(provider: provider, lines: lines, showRemaining: showRemaining, size: 62, lineWidth: 4.8)
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .help("點擊切換「已用 %」與「剩餘 %」")
                    .accessibilityLabel(state.snapshot?.summary(showRemaining: showRemaining) ?? "\(provider.displayName)：尚無資料")
                    .accessibilityHint(showRemaining ? "切換為已用 %" : "切換為剩餘 %")
                }
            }
            .opacity(state.isStale ? 0.65 : 1.0)

            VStack(alignment: .leading, spacing: 4.5) {
                HStack(spacing: 5.5) {
                    ProviderLogoView(provider: provider, size: 14.5, tinted: true)
                    Text(provider.displayName)
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.ink)

                    if let plan = state.snapshot?.planName, !plan.isEmpty {
                        PlanBadgeView(plan: plan, color: Theme.accent(provider))
                    }

                    if state.snapshot != nil, isOffline || state.error != nil {
                        HStack(spacing: 2.5) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 9))
                            Text("快取")
                                .font(.system(size: 9, weight: .semibold, design: .rounded))
                        }
                        .foregroundStyle(Theme.ink.opacity(0.6))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Theme.ink.opacity(0.07), in: Capsule())
                        .help(isOffline
                              ? "目前離線，顯示上次成功同步的快取資料，恢復連線後會自動更新"
                              : "最近一次更新失敗，目前顯示上次成功同步的快取資料（\(state.error ?? "")）")
                    }

                    Spacer(minLength: 2)

                    if let pace = headlinePace {
                        PaceChip(pace: pace)
                    }

                    if !isSnapshotExport && !lines.isEmpty {
                        Button {
                            triggerShare(openPicker: true)
                        } label: {
                            HStack(spacing: 2.5) {
                                Image(systemName: copiedToast ? "checkmark" : "square.and.arrow.up")
                                    .font(.system(size: 9.5, weight: .bold))
                                if copiedToast {
                                    Text("已複製")
                                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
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
                        .help("分享 \(provider.displayName) 額度圖卡（開啟 macOS 分享選單並複製到剪貼簿）")
                        .accessibilityLabel(copiedToast ? "已複製" : "分享 \(provider.displayName) 圖卡")
                    }
                }

                if let incident {
                    Button {
                        if let url = ServiceStatus.pageURL(for: provider) { NSWorkspace.shared.open(url) }
                    } label: {
                        Label("\(incident.service) 官方回報：\(incident.level.title)", systemImage: "exclamationmark.icloud.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(incident.level == .maintenance ? Theme.ink.opacity(0.65) : Theme.alert)
                    }
                    .buttonStyle(PressableButtonStyle())
                    .help("開啟官方服務狀態頁")
                }

                if lines.isEmpty {
                    if isOffline {
                        Text("目前離線，恢復連線後會自動更新")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.ink.opacity(0.6))
                    } else if let error = state.error {
                        Text(error)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.alert)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if provider == .opencode, state.snapshot != nil {
                        Text("本機花費統計 · 未設定額度上限")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.ink.opacity(0.6))
                    } else {
                        Text(state.isRefreshing ? "讀取中…" : "尚無資料，請按右上角重新整理")
                            .font(.system(size: 11))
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
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.alert)
                        .fixedSize(horizontal: false, vertical: true)
                    if state.isRateLimited {
                        Text("手動重新整理可能讓限流更久，請耐心等候")
                            .font(.system(size: 10))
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
                        Label("更新登入", systemImage: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Theme.ink.opacity(0.88))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Theme.ink.opacity(0.09)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .onDisappear { terminalFailed = false }
                    .help("在「終端機」開啟 Claude Code，由它更新登入；完成後約一分半鐘內會自動恢復")
                    if terminalFailed {
                        Text("無法開啟「終端機」，請自行開啟並執行 claude")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.alert)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let snap = state.snapshot, snap.localSpend?.hasAnyUsage == true || snap.extraUsageText != nil {
                    CardSpendFooterRow(spend: snap.localSpend, extraUsageText: snap.extraUsageText, onOpenStats: onOpenStats)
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
                Label("分享 \(provider.displayName) 圖卡 (AirDrop / 訊息…)", systemImage: "square.and.arrow.up")
            }
            Button {
                triggerShare(openPicker: false)
            } label: {
                Label("複製 \(provider.displayName) 圖卡到剪貼簿", systemImage: "doc.on.doc")
            }
            Divider()
            Button {
                onToggleMode()
            } label: {
                Label(showRemaining ? "切換為「已用 %」" : "切換為「剩餘 %」", systemImage: "percent")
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

    var body: some View {
        Text(plan)
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.15), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.38), lineWidth: 0.7))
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
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.adaptive(0x1C6B41, 0x53C08F))
                        Text(spendLabel(spend))
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Theme.ink.opacity(0.78))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7) // large amounts shrink instead of losing the last one
                            .rolling(spend.monthCostUSD)
                        Spacer(minLength: 0)
                        HStack(spacing: 2) {
                            Text("統計表")
                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(Theme.adaptive(0x1C6B41, 0x53C08F))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
            }
            if let extra = extraUsageText {
                HStack(spacing: 4.5) {
                    Image(systemName: "creditcard.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.adaptive(0x2A5F9E, 0x8FC7FF))
                    Text(extra)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Theme.adaptive(0x2A5F9E, 0x8FC7FF))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.top, 1.5)
        .help("點擊查看詳細額度與 Token 用量統計表（100% 本機離線統計）")
    }

    private func spendLabel(_ s: LocalSpendSummary) -> String {
        let today = formatCostBrief(s.todayCostUSD)
        let week = formatCostBrief(s.weekCostUSD)
        let month = formatCostBrief(s.monthCostUSD)
        return "今日 \(today) · 7D \(week) · 30D \(month)"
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
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Theme.ink.opacity(0.6))
                Text("UsageView for macOS · github.com/liaw-boy/UsageView")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(Theme.ink.opacity(0.6))
                Spacer()
                Text(showRemaining ? "剩餘 %" : "已用 %")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.ink.opacity(0.6))
            }
            .padding(.horizontal, 4)
        }
        .padding(12)
        .frame(width: 368)
        .background(Theme.panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.ink.opacity(0.16), lineWidth: 1))
        .padding(8)
        .background(Theme.adaptive(0xE7E7E4, 0x171A1F))
        .environment(\.colorScheme, ShareExporter.scheme)
    }
}

private struct ShareAllCardsSnapshotView: View {
    let providers: [ProviderID]
    let states: [ProviderID: ProviderState]
    let showRemaining: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.ink.opacity(0.85))
                Text("UsageView")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Text(showRemaining ? "剩餘 %" : "已用 %")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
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
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(Theme.ink.opacity(0.6))
                Spacer()
            }
            .padding(.horizontal, 4)
        }
        .padding(12)
        .frame(width: 368)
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
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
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
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Theme.ink.opacity(0.88))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 7)
            }
        }
        .frame(height: 22)
        .help(tooltipText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tooltipText)
    }

    private var displayLabel: String {
        line.label
            .replacingOccurrences(of: "Gemini 4 Argon", with: "Argon")
            .replacingOccurrences(of: "5 小時", with: "5H")
            .replacingOccurrences(of: "5h", with: "5H")
            .replacingOccurrences(of: "每週 · ", with: "")
            .replacingOccurrences(of: "每週", with: "7D")
    }

    /// The window already rolled over, so the cached percentage describes a window that no longer exists.
    private var isWaitingForNewWindow: Bool {
        line.isWaitingForNewWindow()
    }

    /// What follows the percentage.
    private var trailingText: String {
        if line.isNotStarted { return " · 可用" }
        guard let reset = line.resetsAt else { return "" }
        if isWaitingForNewWindow { return "已重置 · 待更新" }
        if showDetail { return " · \(Self.exactResetText(reset))" }
        let secs = max(0, Int(reset.timeIntervalSinceNow))
        let h = secs / 3600
        let m = (secs % 3600) / 60
        let rel = h >= 24 ? "\(h / 24)d \(h % 24)h" : (h > 0 ? "\(h)h \(m)m" : "\(m)m")
        return " · \(rel)"
    }

    /// Exact reset moment shown while the card is hovered: "今天 21:35", "明天 03:10" or "06/12 21:35".
    static func exactResetText(_ reset: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = DateFormatter()
        time.calendar = calendar
        time.dateFormat = "HH:mm"
        if calendar.isDate(reset, inSameDayAs: now) { return "今天 \(time.string(from: reset))" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(reset, inSameDayAs: tomorrow) {
            return "明天 \(time.string(from: reset))"
        }
        let full = DateFormatter()
        full.calendar = calendar
        full.dateFormat = "MM/dd HH:mm"
        return full.string(from: reset)
    }

    private var tooltipText: String {
        if isWaitingForNewWindow { return "\(displayLabel)：\(trailingText)" }
        let exactRemain = String(format: "%.2f%%", line.remainingPercent)
        let exactUsed = String(format: "%.2f%%", line.usedPercent)
        guard let reset = line.resetsAt, !line.isNotStarted else {
            return "\(displayLabel)：剩餘 \(exactRemain)（已用 \(exactUsed)）· 隨時可用"
        }
        let f = DateFormatter()
        f.dateFormat = "MM/dd (E) HH:mm"
        return "\(displayLabel)：剩餘 \(exactRemain)（已用 \(exactUsed)）· 重設時間 \(f.string(from: reset))"
    }
}

private struct PaceChip: View {
    let pace: Pace

    private var label: String {
        switch pace {
        case .useFaster: "快一點用"
        case .comfortable: "放心用"
        case .slowDown: "少用一點"
        case .conserve: "省著點用"
        case .almostGone: "要沒了！"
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
            Image(systemName: icon).font(.system(size: 8.5, weight: .bold))
            Text(label)
        }
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(tint.opacity(0.18), in: Capsule())
    }
}

// MARK: - Settings View (Neutral Surface + Provider Logos)

struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var updater: UpdateService
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var desktopLoginProblem: String?

    var body: some View {
        VStack(spacing: 8) {
            providerMatrixCard
            displayModeCard
            floatingBallCard
            if settings.isTracked(.opencode) { opencodeQuotaCard }
            scheduleAndAlertsCard
            updateCard
        }
        .animation(Motion.quick, value: animatedChoices)
    }

    /// Choices that move a selection or show and hide rows.
    private var animatedChoices: [AnyHashable] {
        [settings.isTracked(.opencode), settings.opencodeQuotaMode, settings.notificationsEnabled,
         settings.menuBarDisplayMode, settings.menuBarMetricMode, settings.menuBarIconStyle,
         settings.floatingBallEnabled, settings.floatingBallEdgeHide, settings.floatingBallStyle,
         settings.floatingBallDisplayMode, settings.floatingBallMetricMode, settings.floatingBallIconStyle]
    }

    private var providerMatrixCard: some View {
        SettingsCard(title: "服務追蹤與顯示位置", icon: "square.stack.3d.up.fill") {
            VStack(spacing: 6) {
                ForEach(ProviderID.allCases) { id in
                    let tracked = settings.isTracked(id)
                    let inPanel = settings.isShownInPanel(id)
                    let inBar = settings.isShownInMenuBar(id)
                    let accent = Theme.accent(id)

                    HStack(spacing: 7) {
                        ProviderLogoView(provider: id, size: 14, tinted: tracked)
                            .opacity(tracked ? 1.0 : 0.38)
                        Text(id.displayName)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(Theme.ink.opacity(tracked ? 0.95 : 0.6))

                        Spacer()

                        PillToggleButton(
                            title: "追蹤",
                            icon: tracked ? "bolt.fill" : "bolt.slash",
                            isOn: tracked,
                            accent: accent
                        ) {
                            settings.setTracked(id, !tracked)
                        }

                        PillToggleButton(
                            title: "面板",
                            icon: "rectangle.stack",
                            isOn: inPanel,
                            accent: accent
                        ) {
                            settings.setShownInPanel(id, !inPanel)
                        }

                        PillToggleButton(
                            title: "狀態列",
                            icon: "menubar.rectangle",
                            isOn: inBar,
                            accent: accent
                        ) {
                            settings.setShownInMenuBar(id, !inBar)
                        }

                        if settings.floatingBallEnabled {
                            let inBall = settings.isShownInFloatingBall(id)
                            PillToggleButton(
                                title: "懸浮球",
                                icon: "circle.circle",
                                isOn: inBall,
                                accent: accent
                            ) {
                                settings.setShownInFloatingBall(id, !inBall)
                            }
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(id.displayName)
                }
            }
        }
    }

    private var opencodeQuotaCard: some View {
        SettingsCard(title: "OpenCode 額度（本機估算）", icon: "chevron.left.forwardslash.chevron.right") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("額度模式")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.ink.opacity(0.9))
                    Spacer()
                    HStack(spacing: 3) {
                        ForEach(OpenCodeQuotaMode.allCases, id: \.self) { mode in
                            let selected = settings.opencodeQuotaMode == mode
                            Button {
                                settings.opencodeQuotaMode = mode
                            } label: {
                                Text(mode.title)
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .foregroundStyle(selected ? Theme.ink : Theme.ink.opacity(0.6))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(Capsule().fill(selected ? Theme.ink.opacity(0.18) : Color.clear))
                            }
                            .buttonStyle(PressableButtonStyle())
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(2)
                    .background(Theme.ink.opacity(0.06), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
                }

                if settings.opencodeQuotaMode == .custom {
                    budgetField(title: "5 小時預算 (USD)", value: $settings.opencodeSessionBudget)
                    budgetField(title: "每週預算 (USD)", value: $settings.opencodeWeeklyBudget)
                }

                Text(opencodeModeHint)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.ink.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var opencodeModeHint: String {
        switch settings.opencodeQuotaMode {
        case .spendOnly: "只讀取本機 opencode.db 的花費紀錄，不連網、不消耗額度。"
        case .go: "只計 opencode-go 花費：5 小時 $12、每週 $30。各模型上限不同，百分比為估算。"
        case .goPlus: "只計 opencode-go 花費：5 小時 $48、每週 $120。各模型上限不同，百分比為估算。"
        case .custom: "以所有 provider 的本機花費對照你設定的預算。"
        }
    }

    private func budgetField(title: String, value: Binding<Double>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.ink.opacity(0.7))
            Spacer()
            TextField("", value: value, format: .number.precision(.fractionLength(0...2)))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 70)
        }
    }

    private var displayModeCard: some View {
        SettingsCard(title: "狀態列顯示與輪播設定", icon: "menubar.rectangle") {
            VStack(alignment: .leading, spacing: 8) {
                SettingsToggleRow(
                    title: "顯示狀態列圖示",
                    subtitle: "與桌面懸浮球至少保留一個；兩者都關閉時會自動保留另一個",
                    isOn: $settings.menuBarIconEnabled
                )

                stripOptions(.menuBar)
            }
        }
    }

    /// Mode / period / icon rows, shared by the menu bar card and the floating ball card (each has its own settings).
    @ViewBuilder
    private func stripOptions(_ target: StripTarget, showIcon: Bool = true) -> some View {
        let prefix = target == .menuBar ? "狀態列" : "懸浮球"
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
                HStack {
                    Text("\(prefix)模式")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.ink.opacity(0.9))
                        .lineLimit(1)
                    Spacer()
                    ModeSegmentedPicker(selection: mode)
                }

                // Immediately below "狀態列模式" when ".single" is selected!
                if mode.wrappedValue == .single && !available.isEmpty {
                    HStack(spacing: 6) {
                        Text("單一顯示")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.ink.opacity(0.70))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 4)
                        HStack(spacing: 4) {
                            ForEach(available) { id in
                                let sel = single.wrappedValue == id
                                Button {
                                    single.wrappedValue = id
                                } label: {
                                    HStack(spacing: 3.5) {
                                        ProviderLogoView(provider: id, size: 10.5, tinted: true)
                                        Text(id.displayName)
                                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                            .lineLimit(1)
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                    .foregroundStyle(sel ? Theme.ink : Theme.ink.opacity(0.6))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3.5)
                                    .background(
                                        Capsule().fill(sel ? Theme.ink.opacity(0.18) : Theme.ink.opacity(0.06))
                                    )
                                }
                                .buttonStyle(PressableButtonStyle())
                                .accessibilityAddTraits(sel ? .isSelected : [])
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }

                HStack {
                    Text("\(prefix)週期")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.ink.opacity(0.9))
                        .lineLimit(1)
                    Spacer()
                    HStack(spacing: 3) {
                        ForEach(MenuBarMetricMode.allCases, id: \.self) { option in
                            let selected = metric.wrappedValue == option
                            Button {
                                metric.wrappedValue = option
                            } label: {
                                Text(option.title)
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .foregroundStyle(selected ? Theme.ink : Theme.ink.opacity(0.6))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(
                                        Capsule()
                                            .fill(selected ? Theme.ink.opacity(0.18) : Color.clear)
                                    )
                            }
                            .buttonStyle(PressableButtonStyle())
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(2)
                    .background(Theme.ink.opacity(0.06), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
                }

                if showIcon {
                    HStack {
                        Text("\(prefix)圖示")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.ink.opacity(0.9))
                            .lineLimit(1)
                        Spacer()
                        HStack(spacing: 3) {
                            ForEach(MenuBarIconStyle.allCases, id: \.self) { style in
                                let selected = icon.wrappedValue == style
                                Button {
                                    icon.wrappedValue = style
                                } label: {
                                    Text(style.title)
                                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .foregroundStyle(selected ? Theme.ink : Theme.ink.opacity(0.6))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3.5)
                                        .background(
                                            Capsule()
                                                .fill(selected ? Theme.ink.opacity(0.18) : Color.clear)
                                        )
                                }
                                .buttonStyle(PressableButtonStyle())
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                        .padding(2)
                        .background(Theme.ink.opacity(0.06), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
    }

    private var floatingBallCard: some View {
        SettingsCard(title: "桌面懸浮球（釋放狀態列空間）", icon: "circle.circle.fill") {
            VStack(alignment: .leading, spacing: 7) {
                SettingsToggleRow(
                    title: "顯示桌面懸浮球",
                    subtitle: "置頂於所有視窗與全螢幕上方；可拖曳位置、左鍵展開面板、右鍵快捷選單",
                    isOn: $settings.floatingBallEnabled
                )

                if settings.floatingBallEnabled {
                    Divider().overlay(Theme.ink.opacity(0.08))

                    SettingsToggleRow(
                        title: "貼右邊自動隱藏",
                        subtitle: "懸浮球改為右邊的一個把手，滑鼠移過去直接滑出完整面板，離開後收回；位置用面板頂端的小橫條調整",
                        isOn: $settings.floatingBallEdgeHide
                    )

                    // The edge handle shows none of these, so hide them instead of offering dead controls.
                    if !settings.floatingBallEdgeHide {
                        stripOptions(.floatingBall, showIcon: settings.floatingBallStyle == .pill)

                        HStack {
                            Text("懸浮球外觀")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.ink.opacity(0.9))
                                .lineLimit(1)
                            Spacer()
                            HStack(spacing: 3) {
                                ForEach(FloatingBallStyle.allCases, id: \.self) { style in
                                    let selected = settings.floatingBallStyle == style
                                    Button {
                                        settings.floatingBallStyle = style
                                    } label: {
                                        Text(style.title)
                                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                            .lineLimit(1)
                                            .fixedSize(horizontal: true, vertical: false)
                                            .foregroundStyle(selected ? Theme.ink : Theme.ink.opacity(0.6))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3.5)
                                            .background(
                                                Capsule().fill(selected ? Theme.ink.opacity(0.18) : Color.clear)
                                            )
                                    }
                                    .buttonStyle(PressableButtonStyle())
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                                }
                            }
                            .padding(2)
                            .background(Theme.ink.opacity(0.06), in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                        }

                        HStack {
                            Text("不透明度")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.ink.opacity(0.9))
                                .lineLimit(1)
                            Spacer()
                            HStack(spacing: 3) {
                                ForEach(SettingsStore.floatingBallOpacityOptions, id: \.self) { level in
                                    let selected = abs(settings.floatingBallOpacity - level) < 0.05
                                    Button {
                                        settings.floatingBallOpacity = level
                                    } label: {
                                        Text("\(Int((level * 100).rounded()))%")
                                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(selected ? Theme.ink : Theme.ink.opacity(0.6))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3.5)
                                            .background(
                                                Capsule().fill(selected ? Theme.ink.opacity(0.18) : Color.clear)
                                            )
                                    }
                                    .buttonStyle(PressableButtonStyle())
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                                }
                            }
                            .padding(2)
                            .background(Theme.ink.opacity(0.06), in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
            }
        }
    }

    private var scheduleAndAlertsCard: some View {
        SettingsCard(title: "自動更新頻率與提醒", icon: "bell.badge.fill") {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("背景自動更新")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.ink.opacity(0.9))
                    Spacer()
                    HStack(spacing: 4) {
                        ForEach(SettingsStore.refreshOptions, id: \.self) { m in
                            let selected = settings.refreshMinutes == m
                            Button {
                                settings.refreshMinutes = m
                            } label: {
                                Text("\(m)m")
                                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3.5)
                                    .foregroundStyle(selected ? Theme.ink : Theme.ink.opacity(0.6))
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(selected ? Theme.ink.opacity(0.20) : Theme.ink.opacity(0.06))
                                    )
                            }
                            .buttonStyle(PressableButtonStyle())
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }

                Divider().overlay(Theme.ink.opacity(0.08))

                SettingsToggleRow(
                    title: "從 Claude Code 狀態列讀取額度",
                    subtitle: "即時且不易被限流；會修改 ~/.claude/settings.json（先備份，原本的狀態列照常顯示），關閉即還原",
                    isOn: $settings.claudeStatusLineBridge
                )

                SettingsToggleRow(
                    title: "登入過期時改用桌面版 Claude 的登入",
                    subtitle: "只讀取、不修改；macOS 詢問鑰匙圈授權時請選「永遠允許」，更新 App 後可能要關閉再開啟一次",
                    isOn: Binding(get: { settings.claudeDesktopLogin }, set: setDesktopLogin)
                )
                .task {
                    // Access can end without notice, for example after an update.
                    guard settings.claudeDesktopLogin else { return }
                    let problem = await Task.detached { ClaudeDesktopLogin.problem(mayAsk: false) }.value
                    if settings.claudeDesktopLogin { desktopLoginProblem = problem }
                }
                if let desktopLoginProblem {
                    Text(desktopLoginProblem)
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.alert)
                        .fixedSize(horizontal: false, vertical: true)
                }

                SettingsToggleRow(
                    title: "額度警示與滿血重置通知",
                    subtitle: "超過 80% / 95%、預估會提早用完，以及額度重置回滿時通知",
                    isOn: $settings.notificationsEnabled
                )

                if settings.notificationsEnabled {
                    SettingsToggleRow(
                        title: "每週額度快過期提醒",
                        subtitle: "7D 額度剩一半以上、24 小時內就要重置時，提醒一次",
                        isOn: $settings.unusedWeeklyReminder
                    )
                }

                SettingsToggleRow(
                    title: "顯示官方服務異常",
                    subtitle: "每 5 分鐘讀取 Claude 與 OpenAI 的公開狀態頁，不帶任何帳號資料",
                    isOn: $settings.serviceStatusEnabled
                )

                ShortcutRecorder(shortcut: $settings.panelShortcut)

                SettingsToggleRow(
                    title: "登入 macOS 時自動啟動",
                    subtitle: "無 Dock 圖示常駐狀態列",
                    isOn: $launchAtLogin
                )
                .onChange(of: launchAtLogin) { _, newValue in
                    LaunchAtLogin.setEnabled(newValue)
                }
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

    private var updateCard: some View {
        SettingsCard(title: "版本與 GitHub 更新", icon: "arrow.triangle.2.circlepath.circle.fill") {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("UsageView v\(UpdateService.currentVersion)")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.ink.opacity(0.92))
                    Text(statusDescription)
                        .font(.system(size: 10))
                        .foregroundStyle(statusColor)
                        .lineLimit(2)
                }
                Spacer()

                if case .available(let version, _, _) = updater.status {
                    Button {
                        Task { await updater.performUpdate() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.circle.fill")
                            Text("更新至 v\(version)")
                        }
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Theme.positiveFill, in: Capsule())
                    }
                    .buttonStyle(PressableButtonStyle())
                } else {
                    Button {
                        Task { await updater.checkForUpdates() }
                    } label: {
                        HStack(spacing: 4) {
                            if updater.status == .checking {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "icloud.and.arrow.down")
                            }
                            Text(updater.status == .checking ? "檢查中…" : "檢查更新")
                        }
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.ink.opacity(0.9))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Theme.ink.opacity(0.10), in: Capsule())
                        .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 1))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(updater.status == .checking)
                }
            }
        }
    }

    private var statusDescription: String {
        switch updater.status {
        case .idle: "來源：github.com/\(UpdateService.repo)"
        case .checking: "正在向 GitHub 查詢最新 Release…"
        case .upToDate(let msg): msg
        case .available(let v, let notes, _): "發現新版本 v\(v)（\(notes)）"
        case .updating(let msg): msg
        case .failed(let msg): msg
        }
    }

    private var statusColor: Color {
        switch updater.status {
        case .available: Theme.positive
        case .failed: Theme.alert
        default: Theme.ink.opacity(0.56)
        }
    }
}

// MARK: - Reusable Settings Components

private struct ModeSegmentedPicker: View {
    @Binding var selection: MultiProviderDisplayMode

    var body: some View {
        HStack(spacing: 3) {
            ForEach(MultiProviderDisplayMode.allCases, id: \.self) { mode in
                let active = selection == mode
                Button {
                    selection = mode
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: mode.icon)
                            .font(.system(size: 9, weight: .bold))
                        Text(mode.title)
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(active ? Theme.ink : Theme.ink.opacity(0.6))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(active ? Theme.ink.opacity(0.20) : Color.clear)
                    )
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.ink.opacity(0.06), in: Capsule())
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct SettingsCard<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.ink.opacity(0.75))
                Text(title)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.ink.opacity(0.92))
            }
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Theme.cardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Theme.cardBorder, lineWidth: 1)
                )
        )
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
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .bold))
                Text(title)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(isOn ? Theme.ink : Theme.ink.opacity(0.6))
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(
                Capsule()
                    .fill(isOn ? accent.opacity(0.28) : Theme.ink.opacity(0.05))
            )
            .overlay(
                Capsule()
                    .strokeBorder(isOn ? accent.opacity(0.78) : Theme.ink.opacity(0.10), lineWidth: 0.9)
            )
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct SettingsToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.ink.opacity(0.92))
                Text(subtitle)
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.ink.opacity(0.6))
            }
            Spacer()
            Button {
                withAnimation(Motion.quick) {
                    isOn.toggle()
                }
            } label: {
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn ? Theme.positiveFill : Theme.toggleOff)
                        .frame(width: 32, height: 18)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 14, height: 14)
                        .padding(.horizontal, 2)
                }
            }
            .buttonStyle(PressableButtonStyle())
        }
        .accessibilityRepresentation {
            Toggle(isOn: $isOn) {
                Text(title)
                Text(subtitle)
            }
        }
    }
}
