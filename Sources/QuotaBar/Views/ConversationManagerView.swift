import AppKit
import QuotaBarCore
import SwiftUI

public struct ConversationManagerView: View {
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
            case .all: L("全部", "All")
            case .claude: "Claude"
            case .codex: "Codex"
            case .antigravity: "Antigravity"
            }
        }
    }

    enum SortOption: String, CaseIterable, Identifiable {
        case sizeDesc, sizeAsc, dateDesc, dateAsc

        var id: String { rawValue }

        var title: String {
            switch self {
            case .sizeDesc: L("容量：大到小", "Size: largest first")
            case .sizeAsc: L("容量：小到大", "Size: smallest first")
            case .dateDesc: L("時間：新到舊", "Date: newest first")
            case .dateAsc: L("時間：舊到新", "Date: oldest first")
            }
        }
    }

    public init(settings: SettingsStore) {
        self.settings = settings
    }

    public var body: some View {
        ZStack(alignment: .top) {
            // Main conversation & storage management list
            VStack(spacing: 14) {
                header
                storageOverviewCard
                filterBar
                conversationList
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(previewSession == nil ? 1 : 0)
            .disabled(previewSession != nil)

            // In-place full preview overlay (matching exact background bounds)
            if let session = previewSession {
                previewFullView(session)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            Button(L("好", "OK"), role: .cancel) {}
        } message: {
            Text(alert?.body ?? "")
        }
        .toast($toast, undoShortcut: !searchFocused)
    }

    // MARK: - Header

    private var header: some View {
        PageHeader(title: L("對話管理", "Chats"), subtitle: L("對話紀錄與硬碟空間", "Chat history and disk space")) { refreshButton }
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
                        .font(.control)
                        .foregroundStyle(Theme.ink.opacity(0.85))
                }
            }
            .frame(width: 28, height: 28)
            .background(Theme.cardBackground, in: Circle())
            .overlay(Circle().strokeBorder(Theme.cardBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .help(L("重新掃描對話紀錄與磁碟空間", "Scan chats and disk space again"))
        .accessibilityLabel(isLoading ? L("掃描中", "Scanning") : L("重新掃描對話", "Scan chats again"))
    }

    // MARK: - Storage Overview Card

    private var storageOverviewCard: some View {
        VStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 5) {
                    Image(systemName: "internaldrive.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.ink.opacity(0.75))
                    Text(L("對話歷史總佔用空間", "Total size of chat history"))
                        .font(.control)
                        .foregroundStyle(Theme.ink.opacity(0.75))
                }
                Spacer()
                Text(stats.formattedTotal)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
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
                    Circle().fill(Theme.accent(.claude)).frame(width: 8, height: 8)
                    Text("Claude \(stats.formattedClaude) · \(stats.claudeCount)")
                        .font(.note)
                        .foregroundStyle(Theme.ink.opacity(0.72))
                }
                Spacer()
                HStack(spacing: 4) {
                    Circle().fill(Theme.accent(.codex)).frame(width: 8, height: 8)
                    Text("Codex \(stats.formattedCodex) · \(stats.codexCount)")
                        .font(.note)
                        .foregroundStyle(Theme.ink.opacity(0.72))
                }
                Spacer()
                HStack(spacing: 4) {
                    Circle().fill(Theme.accent(.antigravity)).frame(width: 8, height: 8)
                    Text("Antigravity \(stats.formattedAntigravity) · \(stats.antigravityCount)")
                        .font(.note)
                        .foregroundStyle(Theme.ink.opacity(0.72))
                }
            }

            Divider().overlay(Theme.ink.opacity(0.08))

            HStack {
                Text(L("刪除的對話會移至垃圾桶，清空後才釋放空間。", "Deleted chats go to the Trash. Empty it to free the space."))
                    .font(.note)
                    .foregroundStyle(Theme.ink.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button {
                    cleanupRequested = Date()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "sparkles")
                            .font(.note)
                        Text(L("清理舊對話…", "Clean up old chats…"))
                            .font(.control)
                    }
                    .foregroundStyle(Theme.positive)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.positive.opacity(0.15), in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.positive.opacity(0.35), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .disabled(isLoading)
                .help(L("將超過 \(settings.cleanupMinAgeDays) 天且大於 \(settings.cleanupMinSizeMB) MB 的對話移至垃圾桶", "Move chats older than \(settings.cleanupMinAgeDays) days and larger than \(settings.cleanupMinSizeMB) MB to the Trash"))

                Menu {
                    Picker(L("超過天數", "Older than"), selection: $settings.cleanupMinAgeDays) {
                        ForEach(SettingsStore.cleanupAgeOptions, id: \.self) { Text(L("超過 \($0) 天", "Older than \($0) days")).tag($0) }
                    }
                    Picker(L("單筆大小", "Chat size"), selection: $settings.cleanupMinSizeMB) {
                        ForEach(SettingsStore.cleanupSizeOptions, id: \.self) { Text(L("大於 \($0) MB", "Over \($0) MB")).tag($0) }
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.note)
                        .foregroundStyle(Theme.ink.opacity(0.6))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L("調整清理條件", "Change the cleanup rules"))
                .accessibilityLabel(L("調整清理條件", "Change the cleanup rules"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 1))
    }

    // MARK: - Filter & Search Bar

    private var filterBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.note)
                        .foregroundStyle(Theme.ink.opacity(0.6))
                    TextField(L("搜尋提示詞、專案名稱或 ID…", "Search prompts, projects or IDs…"), text: $searchText)
                        .focused($searchFocused)
                        .textFieldStyle(.plain)
                        .font(.note)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.note)
                                .foregroundStyle(Theme.ink.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                        .help(L("清除搜尋", "Clear search"))
                        .accessibilityLabel(L("清除搜尋", "Clear search"))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.cardBorder, lineWidth: 1))

                Menu {
                    ForEach(SortOption.allCases) { opt in
                        Button {
                            sortOption = opt
                        } label: {
                            HStack {
                                Text(opt.title)
                                if sortOption == opt {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Text(sortOption.title)
                            .font(.control)
                            .lineLimit(1)
                            .fixedSize()
                        Image(systemName: "chevron.down")
                            .font(.control)
                            .foregroundStyle(Theme.ink.opacity(0.60))
                    }
                    .foregroundStyle(Theme.ink.opacity(0.90))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel(L("排序：\(sortOption.title)", "Sort by \(sortOption.title)"))
            }

            HStack(spacing: 4) {
                filterTab(title: L("全部 (\(sessions.count))", "All (\(sessions.count))"), filter: .all)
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
                .font(.control)
                .foregroundStyle(selectedProvider == filter ? Theme.ink : Theme.ink.opacity(0.6))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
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
        let kind = selectedProvider == .all ? "" : L(" \(selectedProvider.title) ", "\(selectedProvider.title) ")
        return searchText.isEmpty ? L("目前沒有\(kind)對話紀錄", "No \(kind)chats yet") : L("找不到符合「\(searchText)」的\(kind)對話", "No \(kind)chats match “\(searchText)”")
    }

    private var conversationList: some View {
        ScrollView(.vertical, showsIndicators: true) {
            if isLoading && sessions.isEmpty {
                VStack(spacing: 8) {
                    ProgressView()
                        .scaleEffect(0.85)
                    Text(L("正在掃描本機對話與磁碟佔用…", "Scanning chats and disk space…"))
                        .font(.note)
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
                        .font(.note)
                        .foregroundStyle(Theme.ink.opacity(0.65))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(filteredSessions) { session in
                        HoverRow { hovering in sessionRow(session, hovering: hovering) }
                    }
                }
                .padding(.bottom, 6)
            }
        }
    }

    /// Actions are icon-only, quiet until the pointer is on the row.
    private func sessionRow(_ session: ConversationSession, hovering: Bool) -> some View {
        let brand = Theme.accent(session.provider)
        return HStack(spacing: 12) {
            ProviderLogoView(provider: session.provider, size: 16, tinted: true)
                .frame(width: 34, height: 34)
                .background(brand.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(session.projectName)
                        .font(.figure)
                        .foregroundStyle(brand)
                        .lineLimit(1)
                    Text(session.formattedRelativeTime)
                        .font(.note)
                        .foregroundStyle(Theme.ink.opacity(0.6))
                }
                Text(session.prompt)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.ink.opacity(0.85))
                    .lineLimit(2)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                iconAction("eye.fill", hovering, help: L("預覽對話內容", "Preview the chat")) { openPreview(session) }
                iconAction("folder.fill", hovering, help: L("在 Finder 中顯示", "Show in Finder")) { revealInFinder(session) }
                iconAction("square.and.arrow.up", hovering, help: L("匯出為 Markdown", "Export as Markdown")) { exportMarkdown(session) }
                iconAction("trash.fill", hovering, help: L("移至垃圾桶，可以復原", "Move to Trash (can be undone)"), tint: Theme.critical) {
                    trashSession(session)
                }
            }

            sizeBadge(session.totalSizeBytes, label: session.formattedSize)
                .frame(minWidth: 72, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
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
                .font(.control)
                .foregroundStyle(hovering ? tint : Theme.ink.opacity(0.6))
                .frame(width: 28, height: 28)
                .background(tint.opacity(hovering ? 0.10 : 0), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressableButtonStyle())
        .help(help)
        .accessibilityLabel(help)
    }

    private func sizeBadge(_ bytes: Int64, label: String) -> some View {
        let isHuge = bytes >= 500 * 1024 * 1024
        let isBig = bytes >= 50 * 1024 * 1024
        let color = isHuge ? Theme.critical : (isBig ? Theme.warning : Theme.ink.opacity(0.70))

        return Text(label)
            .font(.control)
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
                    if toast?.undo == nil { toast = Toast(text: L("已匯出至 \(url.lastPathComponent)", "Exported to \(url.lastPathComponent)")) }
                } catch {
                    alert = (L("無法匯出", "Could not export"), error.localizedDescription)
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
                alert = (L("這筆對話沒有移動", "This chat was not moved"), L("檔案剛剛有變動，可能已被移走或由 CLI 清除。清單已重新整理。", "Its files just changed. They may have been moved, or removed by the CLI. The list has been refreshed."))
            } catch {
                if error is ConversationManager.RollbackFailed { await loadData() }
                alert = (L("無法移至垃圾桶", "Could not move to the Trash"), error.localizedDescription)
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
        let text = result.count == 1 ? L("已移至垃圾桶", "Moved to the Trash") : L("已將 \(result.count) 筆對話移至垃圾桶", "Moved \(result.count) chats to the Trash")
        toast = Toast(text: L("\(text)（\(ConversationSession.formatSize(result.freedBytes))）", "\(text) (\(ConversationSession.formatSize(result.freedBytes)))")) {
            Task {
                let failures = await ConversationManager.shared.restore(moves)
                await loadData()
                if failures == 0 {
                    if toast?.undo == nil { toast = Toast(text: L("已放回原處", "Put back")) }
                } else {
                    alert = (L("無法全部復原", "Could not undo everything"), L("有 \(failures) 個檔案沒有放回：原處已有同名檔案、無法寫入，或已不在「垃圾桶」。垃圾桶裡的可能是另一個版本，清空前請先確認；原處已有同名檔案時，請不要手動放回。", "Files not put back: \(failures). A file with the same name is already there, the folder can't be written to, or the file is no longer in the Trash. The Trash may hold a different version, so check before you empty it. If a file with the same name is already there, don't put it back by hand."))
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
            alert = (L("沒有需要清理的對話", "Nothing to clean up"), L("目前沒有超過 \(days) 天且大於 \(mb) MB 的對話。可以用旁邊的按鈕調整條件。", "No chats are older than \(days) days and larger than \(mb) MB. Use the button next to this one to change the rules."))
            return
        }

        let candStr = ConversationSession.formatSize(totalCandBytes)
        let confirm = NSAlert()
        confirm.messageText = L("將 \(candidates.count) 筆舊對話移至垃圾桶？", "Move old chats to the Trash (\(candidates.count))?")
        confirm.informativeText = L("這些對話超過 \(days) 天且大於 \(mb) MB，共 \(candStr)。清空垃圾桶後才會真正釋放空間，在那之前都可以放回原處。", "They are older than \(days) days and larger than \(mb) MB, \(candStr) in total. The space is freed when you empty the Trash. Until then you can put them back.")
        confirm.addButton(withTitle: L("移至垃圾桶", "Move to Trash"))
        confirm.addButton(withTitle: L("取消", "Cancel"))
        confirm.alertStyle = .warning

        if confirm.runModal() == .alertFirstButtonReturn {
            Task {
                let result = await ConversationManager.shared.batchMoveToTrash(sessions: candidates, scannedAt: scannedAt)
                await loadData()
                if result.count > 0 { offerUndo(result) }
                let unmoved = candidates.count - result.count
                if result.stranded > 0 {
                    alert = (L("有些對話只移動了一部分", "Some chats were only partly moved"), L("\(unmoved) 筆對話沒有完整移動，其中有 \(result.stranded) 個檔案無法自動放回。請打開「垃圾桶」，在檔案上按右鍵選「放回原處」；原處已有同名檔案時，請先不要放回。", "Chats not fully moved: \(unmoved). Files that could not be put back automatically: \(result.stranded). Open the Trash, right-click each file and choose Put Back. If a file with the same name is already there, don't put it back yet."))
                } else if unmoved > 0 {
                    alert = (L("有些對話沒有移動", "Some chats were not moved"), L("\(unmoved) 筆沒有移動：剛剛又有新內容、已經不在，或無法移至垃圾桶。", "Chats not moved: \(unmoved). They have new content, are already gone, or could not be moved to the Trash."))
                }
            }
        }
    }

    // MARK: - In-Place Full Preview View (Matching exact background height & width)

    private func previewFullView(_ session: ConversationSession) -> some View {
        let messages = previewMessages ?? []
        let displayedMessages: [ConversationMessage] = previewNewestFirst ? messages.reversed() : messages

        return VStack(spacing: 12) {
            // Header bar
            HStack(spacing: 6) {
                Button {
                    withAnimation(Motion.quick) {
                        previewSession = nil
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "chevron.left")
                            .font(.control)
                        Text(L("返回列表", "Back"))
                            .font(.control)
                    }
                    .foregroundStyle(Theme.ink.opacity(0.88))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Theme.cardBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help(L("返回列表（Esc）", "Back to the list (Esc)"))

                Spacer()

                HStack(spacing: 5) {
                    ProviderLogoView(provider: session.provider, size: 14, tinted: true)
                    Text(session.projectName)
                        .font(.figure)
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
                .help(L("關閉預覽", "Close the preview"))
                .accessibilityLabel(L("關閉預覽", "Close the preview"))
            }

            // Sub-header toolbar: ID & Relative time + sorting toggle
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(previewMessages.map { L("最近 \($0.count) 則訊息", $0.count == 1 ? "Last message" : "Last \($0.count) messages") } ?? L("讀取中…", "Loading…"))
                            .font(.note)
                            .foregroundStyle(Theme.ink.opacity(0.65))
                        Text("•")
                            .foregroundStyle(Theme.ink.opacity(0.6))
                        Text(session.formattedRelativeTime)
                            .font(.note)
                            .foregroundStyle(Theme.ink.opacity(0.6))
                    }
                    Text(session.id)
                        .font(.note)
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
                            .font(.control)
                        Text(previewNewestFirst ? L("最新在前", "Newest first") : L("最舊在前", "Oldest first"))
                            .font(.control)
                    }
                    .foregroundStyle(Theme.info)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.info.opacity(0.12), in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.info.opacity(0.25), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .help(L("切換對話排列順序", "Change the message order"))
            }

            Divider().overlay(Theme.ink.opacity(0.10))

            // Scrollable messages list filling all remaining middle space
            ScrollView(.vertical) {
                if previewMessages?.isEmpty == true {
                    Text(L("這個對話沒有可以顯示的文字訊息。\n可以在 Finder 中打開原始檔案查看。", "This chat has no text to show.\nYou can open the original file in Finder."))
                        .font(.note)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Theme.ink.opacity(0.65))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 80)
                } else if previewMessages == nil {
                    VStack(spacing: 8) {
                        ProgressView()
                            .scaleEffect(0.85)
                        Text(L("讀取訊息中…", "Loading messages…"))
                            .font(.note)
                            .foregroundStyle(Theme.ink.opacity(0.6))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 80)
                } else {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(displayedMessages.enumerated()), id: \.element.id) { index, msg in
                            let isLatest = previewNewestFirst ? (index == 0) : (index == displayedMessages.count - 1)

                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .center) {
                                    HStack(spacing: 4) {
                                        if msg.role == "User" {
                                            Image(systemName: "person.fill")
                                                .font(.control)
                                        } else {
                                            ProviderLogoView(provider: session.provider, size: 12, tinted: true)
                                        }
                                        Text(msg.role == "User" ? L("使用者", "You") : msg.role)
                                            .font(.control)
                                    }
                                    .foregroundStyle(msg.role == "User" ? Theme.info : Theme.accent(session.provider))

                                    if isLatest {
                                        HStack(spacing: 2.5) {
                                            Circle()
                                                .fill(Theme.positive)
                                                .frame(width: 4.5, height: 4.5)
                                            Text(L("最新內容", "Latest"))
                                                .font(.control)
                                        }
                                        .foregroundStyle(Theme.positive)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1.5)
                                        .background(Theme.positive.opacity(0.14), in: Capsule())
                                    }

                                    Spacer()

                                    if !msg.formattedTimestamp.isEmpty {
                                        Text(msg.formattedTimestamp)
                                            .font(.note)
                                            .monospacedDigit()
                                            .foregroundStyle(Theme.ink.opacity(0.6))
                                    }
                                }

                                Group {
                                    if msg.role == "User" {
                                        Text(msg.text)
                                            .font(.system(size: 14))
                                            .lineSpacing(3.5)
                                            .textSelection(.enabled)
                                    } else {
                                        MarkdownTextView(
                                            text: msg.text,
                                            fontSize: 13,
                                            lineSpacing: 3.5
                                        )
                                    }
                                }
                                .foregroundStyle(Theme.ink.opacity(0.92))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .background(isLatest ? Theme.ink.opacity(0.08) : (msg.role == "User" ? Theme.ink.opacity(0.05) : Theme.ink.opacity(0.025)))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(isLatest ? Theme.positive.opacity(0.35) : Color.clear, lineWidth: 0.8)
                            )
                        }
                    }
                    .padding(.bottom, 6)
                }
            }

            Divider().overlay(Theme.ink.opacity(0.10))

            // Footer actions
            HStack {
                Button {
                    revealInFinder(session)
                } label: {
                    HStack(alignment: .center, spacing: 3.5) {
                        Image(systemName: "folder.fill")
                            .font(.note)
                            .offset(y: 0.1)
                        Text(L("在 Finder 中顯示", "Show in Finder"))
                            .font(.note)
                    }
                    .foregroundStyle(Theme.ink.opacity(0.85))
                    .padding(.horizontal, 9)
                    .frame(height: 28)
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
                            .font(.note)
                            .offset(y: -0.6)
                        Text(L("匯出為 Markdown", "Export as Markdown"))
                            .font(.control)
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Theme.infoFill, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
