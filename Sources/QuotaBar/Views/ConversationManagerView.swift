import AppKit
import QuotaBarCore
import SwiftUI

public struct ConversationManagerView: View {
    var onBack: () -> Void
    var embedded = false
    @ObservedObject var settings: SettingsStore

    @State private var sessions: [ConversationSession] = []
    @State private var stats = ConversationManager.StorageStats()
    @State private var isLoading = true
    @State private var searchText = ""
    @State private var selectedProvider: ProviderFilter = .all
    @State private var sortOption: SortOption = .sizeDesc
    @State private var previewSession: ConversationSession? = nil
    @State private var previewMessages: [ConversationMessage]? // nil while reading
    @State private var previewNewestFirst = true
    @State private var alert: (title: String, body: String)?
    @State private var toast: Toast?
    @State private var trashing: Set<String> = [] // files being moved, so a second click does nothing
    @State private var lastTrash: ConversationManager.TrashResult? // what the undo on screen would put back
    @State private var cleanupRequested: Date? // when the cleanup button was pressed
    @FocusState private var searchFocused: Bool

    enum ProviderFilter: Hashable {
        case all, claude, codex, antigravity

        var title: String {
            switch self {
            case .all: "全部"
            case .claude: "Claude"
            case .codex: "Codex"
            case .antigravity: "Antigravity"
            }
        }
    }

    enum SortOption: String, CaseIterable, Identifiable {
        case sizeDesc = "容量：大到小"
        case sizeAsc  = "容量：小到大"
        case dateDesc = "時間：新到舊"
        case dateAsc  = "時間：舊到新"

        var id: String { rawValue }
    }

    public init(settings: SettingsStore, embedded: Bool = false, onBack: @escaping () -> Void) {
        self.settings = settings
        self.embedded = embedded
        self.onBack = onBack
    }

    public var body: some View {
        ZStack(alignment: .top) {
            // Main conversation & storage management list
            VStack(spacing: 8) {
                header
                storageOverviewCard
                filterBar
                conversationList
            }
            .panelSized(embedded: embedded)
            .opacity(previewSession == nil ? 1 : 0)
            .disabled(previewSession != nil)

            // In-place full preview overlay (matching exact background bounds)
            if let session = previewSession {
                previewFullView(session)
                    .panelSized(embedded: embedded)
                    .transition(.opacity)
            }
        }
        .panelSized(embedded: embedded)
        .task {
            await loadData()
        }
        // Cancelled when the page goes away, so the question never appears over something else.
        .task(id: cleanupRequested) {
            guard let scannedAt = cleanupRequested else { return }
            await loadData() // the list may be hours old
            // Also when cancelled: a reopened window keeps its state and would ask by itself.
            if cleanupRequested == scannedAt { cleanupRequested = nil }
            guard !Task.isCancelled else { return }
            // A modal dialog opened inside a task would hold up everything else on the main thread.
            RunLoop.main.perform { MainActor.assumeIsolated { cleanOldSessionsPrompt(scannedAt: scannedAt) } }
        }
        .alert(alert?.title ?? "", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(alert?.body ?? "")
        }
        .toast($toast, undoShortcut: !searchFocused)
    }

    // MARK: - Header

    @ViewBuilder
    private var header: some View {
        if embedded {
            PageHeader(title: "對話管理", subtitle: "對話紀錄與硬碟空間") { refreshButton }
        } else {
            HStack(spacing: 6) {
                Button {
                    onBack()
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .bold))
                        Text("返回面板")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(Theme.ink.opacity(0.88))
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4)
                    .background(Theme.cardBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Spacer()

                Text("對話管理")
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.ink)

                Spacer()

                refreshButton
            }
        }
    }

    private var refreshButton: some View {
        Button {
            Task { await loadData() }
        } label: {
            ZStack {
                if isLoading {
                    ProgressView().controlSize(.small).scaleEffect(0.8)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.ink.opacity(0.85))
                }
            }
            .frame(width: 25, height: 25)
            .background(Theme.cardBackground, in: Circle())
            .overlay(Circle().strokeBorder(Theme.cardBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .help("重新掃描對話紀錄與磁碟空間")
        .accessibilityLabel(isLoading ? "掃描中" : "重新掃描對話")
    }

    // MARK: - Storage Overview Card

    private var storageOverviewCard: some View {
        VStack(spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 5) {
                    Image(systemName: "internaldrive.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.ink.opacity(0.75))
                    Text("對話歷史總佔用空間")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.ink.opacity(0.75))
                }
                Spacer()
                Text(stats.formattedTotal)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Theme.ink)
            }

            // Visual bar
            GeometryReader { geo in
                let total = max(1, stats.totalBytes)
                let claudeFrac = CGFloat(stats.claudeBytes) / CGFloat(total)
                let antiFrac = CGFloat(stats.antigravityBytes) / CGFloat(total)
                let codexFrac = CGFloat(stats.codexBytes) / CGFloat(total)

                HStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Theme.accent(.claude))
                        .frame(width: max(0, geo.size.width * claudeFrac - 1))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Theme.accent(.codex))
                        .frame(width: max(0, geo.size.width * codexFrac - 1))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Theme.accent(.antigravity))
                        .frame(width: max(0, geo.size.width * antiFrac - 1))
                }
            }
            .frame(height: 7)
            .animation(Motion.value, value: stats.totalBytes)
            .background(Theme.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 3.5))

            HStack {
                HStack(spacing: 4) {
                    Circle().fill(Theme.accent(.claude)).frame(width: 6, height: 6)
                    Text("Claude \(stats.formattedClaude) · \(stats.claudeCount)")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.ink.opacity(0.72))
                }
                Spacer()
                HStack(spacing: 4) {
                    Circle().fill(Theme.accent(.codex)).frame(width: 6, height: 6)
                    Text("Codex \(stats.formattedCodex) · \(stats.codexCount)")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.ink.opacity(0.72))
                }
                Spacer()
                HStack(spacing: 4) {
                    Circle().fill(Theme.accent(.antigravity)).frame(width: 6, height: 6)
                    Text("Antigravity \(stats.formattedAntigravity) · \(stats.antigravityCount)")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.ink.opacity(0.72))
                }
            }

            Divider().overlay(Theme.ink.opacity(0.08))

            HStack {
                Text("刪除的對話會移至垃圾桶，清空後才釋放空間。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.ink.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button {
                    cleanupRequested = Date()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10))
                        Text("清理舊對話…")
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(Theme.positive)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3)
                    .background(Theme.positive.opacity(0.15), in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.positive.opacity(0.35), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .disabled(isLoading)
                .help("將超過 \(settings.cleanupMinAgeDays) 天且大於 \(settings.cleanupMinSizeMB) MB 的對話移至垃圾桶")

                Menu {
                    Picker("超過天數", selection: $settings.cleanupMinAgeDays) {
                        ForEach(SettingsStore.cleanupAgeOptions, id: \.self) { Text("超過 \($0) 天").tag($0) }
                    }
                    Picker("單筆大小", selection: $settings.cleanupMinSizeMB) {
                        ForEach(SettingsStore.cleanupSizeOptions, id: \.self) { Text("大於 \($0) MB").tag($0) }
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.ink.opacity(0.6))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("調整清理條件")
                .accessibilityLabel("調整清理條件")
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(Theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 1))
    }

    // MARK: - Filter & Search Bar

    private var filterBar: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.ink.opacity(0.6))
                    TextField("搜尋提示詞、專案名稱或 ID…", text: $searchText)
                        .focused($searchFocused)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.ink.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                        .help("清除搜尋")
                        .accessibilityLabel("清除搜尋")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.cardBorder, lineWidth: 1))

                Menu {
                    ForEach(SortOption.allCases) { opt in
                        Button {
                            sortOption = opt
                        } label: {
                            HStack {
                                Text(opt.rawValue)
                                if sortOption == opt {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Text(sortOption.rawValue)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .lineLimit(1)
                            .fixedSize()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Theme.ink.opacity(0.60))
                    }
                    .foregroundStyle(Theme.ink.opacity(0.90))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("排序：\(sortOption.rawValue)")
            }

            HStack(spacing: 4) {
                filterTab(title: "全部 (\(sessions.count))", filter: .all)
                filterTab(title: "Claude (\(stats.claudeCount))", filter: .claude)
                filterTab(title: "Codex (\(stats.codexCount))", filter: .codex)
                filterTab(title: "Antigravity (\(stats.antigravityCount))", filter: .antigravity)
                Spacer()
            }
            .animation(Motion.quick, value: selectedProvider)
        }
    }

    private func filterTab(title: String, filter: ProviderFilter) -> some View {
        Button {
            selectedProvider = filter
        } label: {
            Text(title)
                .font(.system(size: 10.5, weight: selectedProvider == filter ? .bold : .medium, design: .rounded))
                .foregroundStyle(selectedProvider == filter ? Theme.ink : Theme.ink.opacity(0.6))
                .padding(.horizontal, 7.5)
                .padding(.vertical, 2.5)
                .background(selectedProvider == filter ? Theme.ink.opacity(0.14) : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selectedProvider == filter ? .isSelected : [])
    }

    // MARK: - Conversation List

    private var filteredSessions: [ConversationSession] {
        var list = sessions

        switch selectedProvider {
        case .all: break
        case .claude: list = list.filter { $0.provider == .claude }
        case .codex: list = list.filter { $0.provider == .codex }
        case .antigravity: list = list.filter { $0.provider == .antigravity }
        }

        if !searchText.isEmpty {
            let q = searchText.lowercased()
            list = list.filter {
                $0.prompt.lowercased().contains(q) ||
                $0.projectName.lowercased().contains(q) ||
                $0.id.lowercased().contains(q)
            }
        }

        switch sortOption {
        case .sizeDesc:
            list.sort { $0.totalSizeBytes > $1.totalSizeBytes }
        case .sizeAsc:
            list.sort { $0.totalSizeBytes < $1.totalSizeBytes }
        case .dateDesc:
            list.sort { $0.updatedAt > $1.updatedAt }
        case .dateAsc:
            list.sort { $0.updatedAt < $1.updatedAt }
        }

        return list
    }

    private var emptyText: String {
        let kind = selectedProvider == .all ? "" : " \(selectedProvider.title) "
        return searchText.isEmpty ? "目前沒有\(kind)對話紀錄" : "找不到符合「\(searchText)」的\(kind)對話"
    }

    private var conversationList: some View {
        ScrollView(.vertical, showsIndicators: true) {
            if isLoading && sessions.isEmpty {
                VStack(spacing: 8) {
                    ProgressView()
                        .scaleEffect(0.85)
                    Text("正在掃描本機對話與磁碟佔用…")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.ink.opacity(0.60))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
            } else if filteredSessions.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray")
                        .font(.system(size: 20))
                        .foregroundStyle(Theme.ink.opacity(0.6))
                    Text(emptyText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.ink.opacity(0.65))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
            } else {
                LazyVStack(spacing: 6) {
                    ForEach(filteredSessions) { session in
                        sessionRow(session)
                    }
                }
                .padding(.bottom, 6)
            }
        }
        .frame(height: embedded ? nil : 315)
    }

    @ViewBuilder
    private func sessionRow(_ session: ConversationSession) -> some View {
        if embedded {
            HoverRow { hovering in embeddedRow(session, hovering: hovering) }
        } else {
            popoverRow(session)
        }
    }

    /// Single-line row for the wide main window: actions are icon-only, quiet until the pointer is on the row.
    private func embeddedRow(_ session: ConversationSession, hovering: Bool) -> some View {
        let brand = Theme.accent(session.provider)
        return HStack(spacing: 12) {
            ProviderLogoView(provider: session.provider, size: 16, tinted: true)
                .frame(width: 34, height: 34)
                .background(brand.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(session.projectName)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(brand)
                        .lineLimit(1)
                    Text(session.formattedRelativeTime)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.ink.opacity(0.6))
                }
                Text(session.prompt)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.ink.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                iconAction("eye.fill", hovering, help: "預覽對話內容") { openPreview(session) }
                iconAction("folder.fill", hovering, help: "在 Finder 中顯示") { revealInFinder(session) }
                iconAction("square.and.arrow.up", hovering, help: "匯出為 Markdown") { exportMarkdown(session) }
                iconAction("trash.fill", hovering, help: "移至垃圾桶，可以復原", tint: Theme.critical) {
                    trashSession(session)
                }
            }

            sizeBadge(session.totalSizeBytes, label: session.formattedSize)
                .frame(minWidth: 64, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Theme.cardBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.ink.opacity(hovering ? 0.025 : 0))
                .allowsHitTesting(false)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 0.8))
        .animation(Motion.quick, value: hovering)
    }

    private func iconAction(_ symbol: String, _ hovering: Bool, help: String, tint: Color = Theme.ink, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hovering ? tint : Theme.ink.opacity(0.6))
                .frame(width: 26, height: 26)
                .background(tint.opacity(hovering ? 0.10 : 0), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressableButtonStyle())
        .help(help)
        .accessibilityLabel(help)
    }

    private func popoverRow(_ session: ConversationSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ProviderLogoView(provider: session.provider, size: 14, tinted: true)
                Text(session.projectName)
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.accent(session.provider))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(session.formattedRelativeTime)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(Theme.ink.opacity(0.6))

                sizeBadge(session.totalSizeBytes, label: session.formattedSize)
            }

            Text(session.prompt)
                .font(.system(size: 12.5, weight: .regular))
                .lineSpacing(2.5)
                .foregroundStyle(Theme.ink.opacity(0.92))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 5) {
                Button {
                    openPreview(session)
                } label: {
                    HStack(alignment: .center, spacing: 3.5) {
                        Image(systemName: "eye.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .offset(y: 0.2)
                        Text("預覽")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(Theme.ink.opacity(0.85))
                    .padding(.horizontal, 8.5)
                    .frame(height: 24)
                    .background(Theme.ink.opacity(0.09), in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.ink.opacity(0.14), lineWidth: 0.8))
                }
                .buttonStyle(.plain)

                Button {
                    revealInFinder(session)
                } label: {
                    HStack(alignment: .center, spacing: 3.5) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .offset(y: 0.1)
                        Text("Finder")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(Theme.ink.opacity(0.85))
                    .padding(.horizontal, 8.5)
                    .frame(height: 24)
                    .background(Theme.ink.opacity(0.09), in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.ink.opacity(0.14), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .help("在 macOS Finder 中顯示檔案")

                Button {
                    exportMarkdown(session)
                } label: {
                    HStack(alignment: .center, spacing: 3.5) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 9.5, weight: .semibold))
                            .offset(y: -0.6)
                        Text("匯出")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(Theme.ink.opacity(0.85))
                    .padding(.horizontal, 8.5)
                    .frame(height: 24)
                    .background(Theme.ink.opacity(0.09), in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.ink.opacity(0.14), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .help("將此對話匯出為 Markdown 格式文件")

                Spacer(minLength: 0)

                Button {
                    trashSession(session)
                } label: {
                    HStack(alignment: .center, spacing: 3.5) {
                        Image(systemName: "trash.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .offset(y: -0.2)
                        Text("移至垃圾桶")
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(Theme.critical)
                    .padding(.horizontal, 8.5)
                    .frame(height: 24)
                    .background(Theme.critical.opacity(0.14), in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.critical.opacity(0.35), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .help("移至垃圾桶，可以復原")
            }
        }
        .padding(.horizontal, 10.5)
        .padding(.vertical, 8)
        .background(Theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 0.8))
    }

    private func sizeBadge(_ bytes: Int64, label: String) -> some View {
        let isHuge = bytes >= 500 * 1024 * 1024
        let isBig = bytes >= 50 * 1024 * 1024
        let color = isHuge ? Theme.critical : (isBig ? Theme.warning : Theme.ink.opacity(0.70))

        return Text(label)
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(isBig ? 0.15 : 0.09), in: Capsule())
    }

    // MARK: - Actions

    /// Leaves the current list up while scanning: this also runs each time the window is opened again.
    private func loadData() async {
        isLoading = true
        let (s, st) = await ConversationManager.shared.scanAll()
        await MainActor.run {
            self.sessions = s
            self.stats = st
            self.isLoading = false
        }
    }

    private func openPreview(_ session: ConversationSession) {
        previewMessages = nil
        previewNewestFirst = true
        withAnimation(Motion.quick) { previewSession = session }
        Task {
            let messages = await ConversationManager.shared.loadPreviewMessages(session: session, limit: 40)
            // The user may have moved on to another conversation by now.
            if previewSession?.id == session.id { previewMessages = messages }
        }
    }

    private func revealInFinder(_ session: ConversationSession) {
        let url = URL(fileURLWithPath: session.mainFilePath)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func exportMarkdown(_ session: ConversationSession) {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(session.projectName)-\(session.id.prefix(8)).md"
        panel.allowedContentTypes = [.plainText]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    try await ConversationManager.shared.exportToMarkdown(session: session, targetURL: url)
                    if toast?.undo == nil { toast = Toast(text: "已匯出至 \(url.lastPathComponent)") }
                } catch {
                    alert = ("無法匯出", error.localizedDescription)
                }
            }
        }
    }

    private func trashSession(_ session: ConversationSession) {
        // A row that is fading out still takes clicks; its conversation is already gone from the list.
        guard sessions.contains(where: { $0.mainFilePath == session.mainFilePath }),
              trashing.insert(session.mainFilePath).inserted else { return }
        Task {
            defer { trashing.remove(session.mainFilePath) }
            do {
                let result = try await ConversationManager.shared.moveToTrash(session: session)
                let freed = result.freedBytes
                withAnimation(Motion.quick) { sessions.removeAll { $0.mainFilePath == session.mainFilePath } }
                switch session.provider {
                case .claude:
                    stats.claudeBytes = max(0, stats.claudeBytes - freed)
                    stats.claudeCount = max(0, stats.claudeCount - 1)
                case .codex:
                    stats.codexBytes = max(0, stats.codexBytes - freed)
                    stats.codexCount = max(0, stats.codexCount - 1)
                case .antigravity:
                    stats.antigravityBytes = max(0, stats.antigravityBytes - freed)
                    stats.antigravityCount = max(0, stats.antigravityCount - 1)
                case .opencode:
                    break // OpenCode sessions live in its database; the cleaner never lists them.
                }
                stats.totalBytes = stats.claudeBytes + stats.antigravityBytes + stats.codexBytes
                offerUndo(result)
            } catch CocoaError.fileNoSuchFile {
                await loadData()
                alert = ("這筆對話沒有移動", "檔案剛剛有變動，可能已被移走或由 CLI 清除。清單已重新整理。")
            } catch {
                if error is ConversationManager.RollbackFailed { await loadData() }
                alert = ("無法移至垃圾桶", error.localizedDescription)
            }
        }
    }

    /// Deleting again while an undo is still on screen adds to it, so the earlier conversation can come back too.
    private func offerUndo(_ new: ConversationManager.TrashResult) {
        var result = new
        if toast?.undo != nil, let lastTrash {
            result.moves = lastTrash.moves + new.moves
            result.freedBytes += lastTrash.freedBytes
            result.count += lastTrash.count
        }
        lastTrash = result
        let moves = result.moves
        let text = result.count == 1 ? "已移至垃圾桶" : "已將 \(result.count) 筆對話移至垃圾桶"
        toast = Toast(text: "\(text)（\(ConversationSession.formatSize(result.freedBytes))）") {
            Task {
                let failures = await ConversationManager.shared.restore(moves)
                await loadData()
                if failures == 0 {
                    if toast?.undo == nil { toast = Toast(text: "已放回原處") }
                } else {
                    alert = ("無法全部復原", "有 \(failures) 個檔案沒有放回：原處已有同名檔案、無法寫入，或已不在「垃圾桶」。垃圾桶裡的可能是另一個版本，清空前請先確認；原處已有同名檔案時，請不要手動放回。")
                }
            }
        }
    }

    private func cleanOldSessionsPrompt(scannedAt: Date) {
        let days = settings.cleanupMinAgeDays
        let mb = settings.cleanupMinSizeMB
        let candidates = ConversationManager.cleanupCandidates(from: sessions, minAgeDays: days, minSizeMB: mb)
        let totalCandBytes = candidates.reduce(0) { $0 + $1.totalSizeBytes }

        guard !candidates.isEmpty else {
            alert = ("沒有需要清理的對話", "目前沒有超過 \(days) 天且大於 \(mb) MB 的對話。可以用旁邊的按鈕調整條件。")
            return
        }

        let candStr = ConversationSession.formatSize(totalCandBytes)
        let confirm = NSAlert()
        confirm.messageText = "將 \(candidates.count) 筆舊對話移至垃圾桶？"
        confirm.informativeText = "這些對話超過 \(days) 天且大於 \(mb) MB，共 \(candStr)。清空垃圾桶後才會真正釋放空間，在那之前都可以放回原處。"
        confirm.addButton(withTitle: "移至垃圾桶")
        confirm.addButton(withTitle: "取消")
        confirm.alertStyle = .warning

        if confirm.runModal() == .alertFirstButtonReturn {
            Task {
                let result = await ConversationManager.shared.batchMoveToTrash(sessions: candidates, scannedAt: scannedAt)
                await loadData()
                if result.count > 0 { offerUndo(result) }
                let unmoved = candidates.count - result.count
                if result.stranded > 0 {
                    alert = ("有些對話只移動了一部分", "\(unmoved) 筆對話沒有完整移動，其中有 \(result.stranded) 個檔案無法自動放回。請打開「垃圾桶」，在檔案上按右鍵選「放回原處」；原處已有同名檔案時，請先不要放回。")
                } else if unmoved > 0 {
                    alert = ("有些對話沒有移動", "\(unmoved) 筆沒有移動：剛剛又有新內容、已經不在，或無法移至垃圾桶。")
                }
            }
        }
    }

    // MARK: - In-Place Full Preview View (Matching exact background height & width)

    private func previewFullView(_ session: ConversationSession) -> some View {
        let messages = previewMessages ?? []
        let displayedMessages: [ConversationMessage] = previewNewestFirst ? messages.reversed() : messages

        return VStack(spacing: 7) {
            // Header bar
            HStack(spacing: 6) {
                Button {
                    withAnimation(Motion.quick) {
                        previewSession = nil
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .bold))
                        Text("返回列表")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(Theme.ink.opacity(0.88))
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4)
                    .background(Theme.cardBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("返回列表（Esc）")

                Spacer()

                HStack(spacing: 5) {
                    ProviderLogoView(provider: session.provider, size: 14, tinted: true)
                    Text(session.projectName)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    withAnimation(Motion.quick) {
                        previewSession = nil
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.ink.opacity(0.65))
                }
                .buttonStyle(.plain)
                .help("關閉預覽")
                .accessibilityLabel("關閉預覽")
            }

            // Sub-header toolbar: ID & Relative time + sorting toggle
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(previewMessages.map { "最近 \($0.count) 則訊息" } ?? "讀取中…")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(Theme.ink.opacity(0.65))
                        Text("•")
                            .foregroundStyle(Theme.ink.opacity(0.6))
                        Text(session.formattedRelativeTime)
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(Theme.ink.opacity(0.6))
                    }
                    Text(session.id)
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.ink.opacity(0.6))
                }

                Spacer()

                Button {
                    withAnimation(Motion.quick) {
                        previewNewestFirst.toggle()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: previewNewestFirst ? "arrow.down.to.line" : "arrow.up.to.line")
                            .font(.system(size: 9, weight: .bold))
                        Text(previewNewestFirst ? "最新在前" : "最舊在前")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(Theme.info)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3)
                    .background(Theme.info.opacity(0.12), in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.info.opacity(0.25), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .help("切換對話排列順序")
            }

            Divider().overlay(Theme.ink.opacity(0.10))

            // Scrollable messages list filling all remaining middle space
            ScrollView(.vertical) {
                if previewMessages?.isEmpty == true {
                    Text("這個對話沒有可以顯示的文字訊息。\n可以在 Finder 中打開原始檔案查看。")
                        .font(.system(size: 11.5))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Theme.ink.opacity(0.65))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 80)
                } else if previewMessages == nil {
                    VStack(spacing: 8) {
                        ProgressView()
                            .scaleEffect(0.85)
                        Text("讀取訊息中…")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.ink.opacity(0.6))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 80)
                } else {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(displayedMessages.enumerated()), id: \.element.id) { index, msg in
                            let isLatest = previewNewestFirst ? (index == 0) : (index == displayedMessages.count - 1)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .center) {
                                    HStack(spacing: 4) {
                                        if msg.role == "User" {
                                            Image(systemName: "person.fill")
                                                .font(.system(size: 10, weight: .semibold))
                                        } else {
                                            ProviderLogoView(provider: session.provider, size: 12, tinted: true)
                                        }
                                        Text(msg.role == "User" ? "使用者" : msg.role)
                                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                    }
                                    .foregroundStyle(msg.role == "User" ? Theme.info : Theme.accent(session.provider))

                                    if isLatest {
                                        HStack(spacing: 2.5) {
                                            Circle()
                                                .fill(Theme.positive)
                                                .frame(width: 4.5, height: 4.5)
                                            Text("最新內容")
                                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                        }
                                        .foregroundStyle(Theme.positive)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1.5)
                                        .background(Theme.positive.opacity(0.14), in: Capsule())
                                    }

                                    Spacer()

                                    if !msg.formattedTimestamp.isEmpty {
                                        Text(msg.formattedTimestamp)
                                            .font(.system(size: 9.5, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(Theme.ink.opacity(0.6))
                                    }
                                }

                                Group {
                                    if msg.role == "User" {
                                        Text(msg.text)
                                            .font(.system(size: embedded ? 13 : 11.5))
                                            .lineSpacing(embedded ? 3.5 : 2)
                                            .textSelection(.enabled)
                                    } else {
                                        MarkdownTextView(
                                            text: msg.text,
                                            fontSize: embedded ? 13 : 11.5,
                                            lineSpacing: embedded ? 3.5 : 2
                                        )
                                    }
                                }
                                .foregroundStyle(Theme.ink.opacity(0.92))
                            }
                            .padding(.horizontal, embedded ? 14 : 9)
                            .padding(.vertical, embedded ? 11 : 7)
                            .background(isLatest ? Theme.ink.opacity(0.08) : (msg.role == "User" ? Theme.ink.opacity(0.05) : Theme.ink.opacity(0.025)))
                            .clipShape(RoundedRectangle(cornerRadius: embedded ? 10 : 6))
                            .overlay(
                                RoundedRectangle(cornerRadius: embedded ? 10 : 6)
                                    .strokeBorder(isLatest ? Theme.positive.opacity(0.35) : Color.clear, lineWidth: 0.8)
                            )
                        }
                    }
                    .padding(.bottom, 6)
                }
            }
            .frame(height: embedded ? nil : 380)

            Divider().overlay(Theme.ink.opacity(0.10))

            // Footer actions
            HStack {
                Button {
                    revealInFinder(session)
                } label: {
                    HStack(alignment: .center, spacing: 3.5) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 9.5))
                            .offset(y: 0.1)
                        Text("在 Finder 中顯示")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                    }
                    .foregroundStyle(Theme.ink.opacity(0.85))
                    .padding(.horizontal, 9)
                    .frame(height: 25)
                    .background(Theme.ink.opacity(0.09), in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.ink.opacity(0.14), lineWidth: 0.8))
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    exportMarkdown(session)
                } label: {
                    HStack(alignment: .center, spacing: 3.5) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 9.5))
                            .offset(y: -0.6)
                        Text("匯出為 Markdown")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 10)
                    .frame(height: 25)
                    .background(Theme.infoFill, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .panelSized(embedded: embedded)
        .background(Theme.panelBackground)
    }
}

/// Tracks pointer hover for a list row and hands the state to its content.
private struct HoverRow<Content: View>: View {
    @State private var hovering = false
    @ViewBuilder var content: (Bool) -> Content

    var body: some View {
        content(hovering).onHover { hovering = $0 }
    }
}
