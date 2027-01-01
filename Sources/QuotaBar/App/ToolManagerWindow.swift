import AppKit
import QuotaBarCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - View

struct ToolManagerView: View {
    @State private var inventory = ToolingInventory()
    @State private var tool: ToolID = .opencode
    @State private var kind: ToolingKind = .skill
    @State private var loading = false
    @State private var busy: String?
    @State private var pendingRemoval: ToolingItem?
    @State private var message: (title: String, body: String)?
    @State private var toast: Toast?
    @State private var showingAdd = false

    private let actions = ToolingActions()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(title: L("工具管理", "Tools"), subtitle: L("三個工具的 Skill、MCP、Plugin 與 Agent", "Skills, MCP servers, plugins and agents")) {
                headerActions
            }
            toolPicker
            kindTabs
            ZStack { content.id("\(tool)-\(kind)").transition(.opacity) } // stacked, so lists cross-fade in place
        }
        .animation(Motion.quick, value: tool)
        .animation(Motion.quick, value: kind)
        .pageFrame(scrolls: false)
        .background(Theme.panelBackground)
        .task { await reload() }
        .overlay { if let busy { busyOverlay(busy) } }
        .toast($toast)
        .confirmationDialog(
            pendingRemoval.map { L("確定要移除「\($0.name)」？", "Remove “\($0.name)”?") } ?? "",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible
        ) {
            if let item = pendingRemoval {
                Button(L("移除", "Remove"), role: .destructive) { Task { await perform(L("移除中…", "Removing…")) { try await actions.remove(item) } } }
            }
            Button(L("取消", "Cancel"), role: .cancel) { pendingRemoval = nil }
        } message: {
            if let item = pendingRemoval { Text(removalExplanation(item)) }
        }
        .alert(message?.title ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button(L("好", "OK")) { message = nil }
        } message: {
            Text(message?.body ?? "")
        }
        .sheet(isPresented: $showingAdd) {
            AddSheet(tool: tool, kind: kind) { result in
                showingAdd = false
                if let result { Task { await perform(L("處理中…", "Working…"), work: result) } }
            }
        }
    }

    // MARK: Data

    private func reload() async {
        loading = true
        inventory = await Task.detached(priority: .userInitiated) { ToolingScanner.scan() }.value
        loading = false
    }

    private func perform(_ label: String, work: @escaping () async throws -> String) async {
        busy = label
        defer { busy = nil }
        do {
            let output = try await work()
            pendingRemoval = nil
            await reload()
            // Only what needs reading (a CLI's own output) stops the user; the rest is a passing note.
            if output.count <= 60, !output.contains("\n") {
                toast = Toast(text: output.isEmpty ? L("已完成", "Done") : output)
            } else {
                message = (L("完成", "Done"), output)
            }
        } catch {
            pendingRemoval = nil
            await reload() // a failed command may still have changed something
            message = (L("失敗", "Failed"), error.localizedDescription)
        }
    }

    private func removalExplanation(_ item: ToolingItem) -> String {
        var lines: [String] = []
        switch actions.removalMethod(for: item) {
        case .trash:
            lines.append(L("會移到「垃圾桶」，可以復原。", "It moves to the Trash, so you can restore it."))
            if let loc = item.location { lines.append((loc as NSString).abbreviatingWithTildeInPath) }
        case .cli(let command):
            lines.append(L("會執行：\(command)", "This runs: \(command)"))
        case .editOpenCodeConfig:
            lines.append(L("會從 opencode.json 刪除這個設定（先自動備份原檔）。", "This deletes the entry from opencode.json (after a backup)."))
        case .none:
            lines.append(L("無法從這裡移除。", "It can't be removed from here."))
        }
        if !item.sharedWith.isEmpty {
            lines.append(L("注意：這個項目與 \(item.sharedWith.map(\.displayName).joined(separator: "、")) 共用，移除後那邊也會消失。", "Note: this item is shared with \(item.sharedWith.map(\.displayName).joined(separator: ", ")) and will disappear there too."))
        }
        // OpenCode watches its config files and reloads automatically; the others need a restart.
        lines.append(item.tool == .opencode
            ? L("OpenCode 會自動重新載入設定，不需要重開（必要時用 /reload）。", "OpenCode reloads its settings by itself (use /reload if needed).")
            : L("變更通常需要重新啟動 \(item.tool.displayName) 才會生效。", "You usually need to restart \(item.tool.displayName) for this to take effect."))
        return lines.joined(separator: "\n")
    }

    // MARK: Sidebar

    private var toolPicker: some View {
        HStack(spacing: 4) {
            ForEach(ToolID.allCases) { t in
                let selected = tool == t
                let missing = inventory.notInstalled.contains(t)
                Button { tool = t } label: {
                    HStack(spacing: 6) {
                        Text(t.displayName)
                        if missing {
                            Text(L("未安裝", "Not installed")).font(.note).foregroundStyle(Theme.ink.opacity(0.6))
                        }
                    }
                    .font(.figure)
                    .foregroundStyle(Theme.ink.opacity(selected ? 1 : 0.6))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(selected ? Theme.ink : .clear).frame(height: 2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer()
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.ink.opacity(0.07)).frame(height: 1) }
    }

    // MARK: Header

    private var canAdd: Bool {
        guard !inventory.notInstalled.contains(tool), tool != .codex else { return false }
        return kind != .agent
    }

    private var kindTabs: some View {
        HStack(spacing: 4) {
            ForEach(ToolingKind.allCases) { k in
                let selected = kind == k
                Button { kind = k } label: {
                    HStack(spacing: 5) {
                        Text(k.title)
                        Text("\(inventory.count(for: tool, kind: k))")
                            .font(.control)
                            .foregroundStyle(Theme.ink.opacity(0.6))
                    }
                    .font(.control)
                    .foregroundStyle(selected ? Theme.ink : Theme.ink.opacity(0.6))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(selected ? Theme.accent(.claude).opacity(0.22) : Theme.ink.opacity(0.05), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer()
        }
    }

    private var headerActions: some View {
        HStack(spacing: 8) {
            if loading { ProgressView().controlSize(.small) }
            Button { Task { await reload() } } label: {
                Label(L("重新掃描", "Rescan"), systemImage: "arrow.clockwise")
                    .font(.control)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Theme.cardBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.ink.opacity(0.85))
            if canAdd {
                Button { showingAdd = true } label: {
                    Label(L("新增", "Add"), systemImage: "plus")
                        .font(.control)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Theme.ink.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.ink.opacity(0.9))
            }
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        let items = inventory.items(for: tool, kind: kind)
        if inventory.notInstalled.contains(tool) {
            placeholder(L("找不到 \(tool.displayName) 的設定資料夾，看起來尚未安裝。", "No settings folder for \(tool.displayName). It doesn't seem to be installed."))
        } else if items.isEmpty {
            placeholder(L("沒有已安裝的 \(kind.title)。", "Nothing installed under \(kind.title)."))
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    let groups = Self.grouped(items)
                    ForEach(groups, id: \.title) { group in
                        if groups.count > 1 || group.readOnly {
                            sectionHeader(group.title, count: group.items.count)
                        }
                        ForEach(group.items) { row($0) }
                    }
                    ForEach(inventory.warnings, id: \.self) { w in
                        Label(w, systemImage: "exclamationmark.triangle.fill").font(.note).foregroundStyle(Theme.alert)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    /// Manageable items first, then read-only ones by where they come from.
    static func grouped(_ items: [ToolingItem]) -> [(title: String, readOnly: Bool, items: [ToolingItem])] {
        let order: [(title: String, readOnly: Bool, match: (String?) -> Bool)] = [
            (L("可管理", "Can be managed"), false, { $0 == nil }),
            (L("來自 Plugin（唯讀）", "From plugins (read-only)"), true, { $0?.hasPrefix("Plugin") == true }),
            (L("來自專案（唯讀）", "From projects (read-only)"), true, { $0.map { $0.hasPrefix("專案") || $0.hasPrefix("Project") } == true }), // untranslated
            (L("其他來源（唯讀）", "Other sources (read-only)"), true, { _ in true }),
        ]
        var rest = items
        return order.compactMap { g in
            let picked = rest.filter { g.match($0.source) }
            rest.removeAll { g.match($0.source) }
            return picked.isEmpty ? nil : (g.title, g.readOnly, picked)
        }
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(count)")
        }
        .font(.control)
        .foregroundStyle(Theme.ink.opacity(0.6))
        .padding(.horizontal, 4)
        .padding(.top, 6)
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14))
            .foregroundStyle(Theme.ink.opacity(0.6))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ item: ToolingItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.figure)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    statusBadge(item.status)
                    if let source = item.source {
                        badge(source, tint: Theme.ink.opacity(0.65)).help(L("唯讀：請到來源處管理", "Read-only: manage it where it comes from"))
                    }
                    ForEach(item.sharedWith) { other in
                        badge(L("與 \(other.displayName) 共用", "Shared with \(other.displayName)"), tint: Theme.accent(.antigravity))
                    }
                }
                if !item.detail.isEmpty {
                    Text(item.detail)
                        .font(.note)
                        .foregroundStyle(Theme.ink.opacity(0.65))
                        .lineLimit(2)
                }
                if let loc = item.location {
                    Text((loc as NSString).abbreviatingWithTildeInPath)
                        .font(.note)
                        .foregroundStyle(Theme.ink.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)

            if actions.canAuthorize(item) {
                iconButton("key.fill", help: L("在「終端機」開始 OAuth 授權", "Start OAuth authorization in Terminal")) {
                    Task { await perform(L("開啟終端機…", "Opening Terminal…")) { try actions.authorize(item) } }
                }
            }
            if actions.canToggle(item) {
                iconButton(item.status == .enabled ? "pause.circle" : "play.circle",
                           help: item.status == .enabled ? L("停用", "Turn off") : L("啟用", "Turn on")) {
                    Task { await perform(L("套用中…", "Applying…")) { try await actions.setEnabled(item, enabled: item.status != .enabled) } }
                }
            }
            if let loc = item.location {
                iconButton("folder", help: L("在 Finder 顯示", "Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: loc)])
                }
            }
            if actions.removalMethod(for: item) != nil {
                iconButton("trash", help: L("移除", "Remove"), tint: Theme.critical) {
                    pendingRemoval = item
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 0.8))
    }

    private func iconButton(_ systemName: String, help: String, tint: Color = Theme.ink.opacity(0.6),
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.note)
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .help(help)
        .accessibilityLabel(help)
    }

    @ViewBuilder
    private func statusBadge(_ s: ToolingStatus) -> some View {
        switch s {
        case .enabled: badge(L("啟用", "On"), tint: Theme.positive)
        case .disabled: badge(L("停用", "Off"), tint: Theme.ink.opacity(0.65))
        case .unknown: EmptyView()
        }
    }

    private func badge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.control)
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(tint.opacity(0.15), in: Capsule())
            .fixedSize()
    }

    private func busyOverlay(_ label: String) -> some View {
        ZStack {
            Theme.panelBackground.opacity(0.7)
            VStack(spacing: 8) {
                ProgressView()
                Text(label).font(.note).foregroundStyle(Theme.ink)
            }
            .padding(20)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 12))
        }
        .ignoresSafeArea()
    }
}

// MARK: - Add sheet

private struct AddSheet: View {
    let tool: ToolID
    let kind: ToolingKind
    /// Returns the work to run, or nil when cancelled.
    let done: ((() async throws -> String)?) -> Void

    private let actions = ToolingActions()

    @State private var name = ""
    @State private var spec = ""
    @State private var isRemote = true
    @State private var url = ""
    @State private var command = ""
    @State private var pairs = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.sectionTitle)
                .foregroundStyle(Theme.ink)

            switch kind {
            case .skill:
                Text(L("選擇一個包含 SKILL.md 的資料夾，會複製到 \(tool.displayName) 的 skills 資料夾（不覆蓋同名項目）。", "Choose a folder that contains SKILL.md. It is copied to \(tool.displayName)'s skills folder (nothing is overwritten)."))
                    .font(.note).foregroundStyle(Theme.ink.opacity(0.7))
                Button(L("選擇資料夾…", "Choose Folder…")) { pickFolder() }
            case .plugin:
                field(L("套件", "Package"), text: $spec, prompt: tool == .opencode ? L("npm 套件或 Git 指定字串", "npm package or Git spec") : "plugin@marketplace")
                Text(tool == .opencode ? L("會執行 opencode plugin add", "Runs opencode plugin add") : L("會執行 claude plugin install", "Runs claude plugin install"))
                    .font(.note).foregroundStyle(Theme.ink.opacity(0.6))
            case .mcp:
                field(L("名稱", "Name"), text: $name, prompt: "my-server")
                Picker("", selection: $isRemote) {
                    Text(L("遠端 (HTTP)", "Remote (HTTP)")).tag(true)
                    Text(L("本機 (stdio)", "Local (stdio)")).tag(false)
                }
                .pickerStyle(.segmented).labelsHidden()
                if isRemote {
                    field(L("網址", "URL"), text: $url, prompt: "https://example.com/mcp")
                    field(L("標頭（選填，一行一個 Key: Value）", "Headers (optional, one Key: Value per line)"), text: $pairs, prompt: "Authorization: Bearer …", multiline: true)
                } else {
                    field(L("指令", "Command"), text: $command, prompt: "npx -y some-mcp-server")
                    field(L("環境變數（選填，一行一個 KEY=value）", "Environment variables (optional, one KEY=value per line)"), text: $pairs, prompt: "API_KEY=…", multiline: true)
                }
                Text(tool == .opencode
                     ? L("建議填 {env:MY_TOKEN} 這種環境變數參照，不要把金鑰寫進設定檔。遠端伺服器多半支援 OAuth，可先留空再用鑰匙按鈕授權。金鑰不要放在網址或指令裡，OpenCode 會把它們寫進紀錄檔。", "Use a reference such as {env:MY_TOKEN} rather than writing a key into the settings file. Most remote servers support OAuth: leave this empty and use the key button afterwards. Never put keys in the URL or command, because OpenCode writes those to its log.")
                     : L("UsageView 不會儲存或顯示機密值，但 \(tool.displayName) 會以明文存進自己的設定檔。請盡量用可隨時撤銷的 token。", "UsageView never stores or shows secrets, but \(tool.displayName) saves them as plain text in its own settings file. Use a token you can revoke."))
                    .font(.note).foregroundStyle(Theme.ink.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            case .agent:
                EmptyView()
            }

            if let error {
                Text(error).font(.note).foregroundStyle(Theme.alert).fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button(L("取消", "Cancel")) { done(nil) }
                if kind != .skill {
                    Button(L("新增", "Add")) { submit() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(18)
        .frame(width: 460)
        .background(Theme.panelBackground)
    }

    private var title: String {
        L("新增 \(tool.displayName) 的 \(kind.title)", "Add to \(tool.displayName): \(kind.title)")
    }

    @ViewBuilder
    private func field(_ label: String, text: Binding<String>, prompt: String, multiline: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.note).foregroundStyle(Theme.ink.opacity(0.75))
            if multiline {
                TextEditor(text: text)
                    .font(.note)
                    .frame(height: 60)
                    .scrollContentBackground(.hidden)
                    .background(Theme.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
            } else {
                TextField(prompt, text: text).textFieldStyle(.roundedBorder)
            }
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("安裝", "Install")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let t = tool
        done({ try ToolingActions().installSkill(from: folder, for: t) })
    }

    private func submit() {
        error = nil
        let t = tool
        switch kind {
        case .plugin:
            let s = spec
            do { try ToolingActions.validateSpec(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
            catch { self.error = error.localizedDescription; return }
            done({ try await ToolingActions().addPlugin(s, for: t) })
        case .mcp:
            let n = name
            do { try ToolingActions.validateName(n.trimmingCharacters(in: .whitespacesAndNewlines)) }
            catch { self.error = error.localizedDescription; return }
            let spec: NewMCP
            let extra: [String: String]
            do { extra = try ToolingActions.parsePairs(pairs, separator: isRemote ? ":" : "=") }
            catch { self.error = error.localizedDescription; return }
            if isRemote {
                do { try ToolingActions.validateURL(url.trimmingCharacters(in: .whitespacesAndNewlines)) }
                catch { self.error = error.localizedDescription; return }
                spec = .remote(url: url.trimmingCharacters(in: .whitespacesAndNewlines), headers: extra)
            } else {
                do { _ = try ToolingActions.splitCommand(command) }
                catch { self.error = error.localizedDescription; return }
                spec = .local(command: command, env: extra)
            }
            done({ try await ToolingActions().addMCP(name: n, spec: spec, for: t) })
        case .skill, .agent:
            done(nil)
        }
    }
}
