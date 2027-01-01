import Foundation

public struct CommandResult: Sendable, Equatable {
    public let status: Int32
    public let output: String
    public var succeeded: Bool { status == 0 }

    public init(status: Int32, output: String) {
        self.status = status
        self.output = output
    }
}

public protocol CommandRunning: Sendable {
    /// `stdin` is for secrets: arguments are visible to every program on this Mac.
    func run(_ tool: String, _ args: [String], stdin: Data?, timeout: TimeInterval) async -> CommandResult
}

extension CommandRunning {
    func run(_ tool: String, _ args: [String], timeout: TimeInterval) async -> CommandResult {
        await run(tool, args, stdin: nil, timeout: timeout)
    }
}

/// Runs a CLI such as `opencode` or `claude` without going through a shell (arguments are never re-parsed).
/// The executable is located once through the user's login shell, because an app launched from Finder has a minimal PATH.
public struct ShellCommandRunner: CommandRunning {
    public init() {}

    private static let cache = NSCache<NSString, NSString>()

    static func locate(_ tool: String) -> String? {
        if let hit = cache.object(forKey: tool as NSString) { return hit as String }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "command -v \(tool)"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard let path = out.split(separator: "\n").map(String.init).last(where: { $0.hasPrefix("/") }),
              FileManager.default.isExecutableFile(atPath: path) else { return nil }
        cache.setObject(path as NSString, forKey: tool as NSString)
        return path
    }

    public func run(_ tool: String, _ args: [String], stdin: Data? = nil, timeout: TimeInterval = 90) async -> CommandResult {
        await Task.detached(priority: .userInitiated) {
            guard let exe = Self.locate(tool) else {
                return CommandResult(status: 127, output: L("找不到 `\(tool)` 指令，請確認已安裝並在 PATH 中。", "The `\(tool)` command was not found. Check that it is installed and on your PATH."))
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            if let stdin {
                // Written before the start, so it must fit the pipe's buffer; writing to a child that already
                // exited would kill the app with SIGPIPE.
                guard stdin.count <= 16 * 1024 else { return CommandResult(status: 65, output: L("內容太長（上限 16 KB）。", "The text is too long (16 KB at most).")) }
                let input = Pipe()
                do {
                    try input.fileHandleForWriting.write(contentsOf: stdin)
                    try input.fileHandleForWriting.close()
                } catch { return CommandResult(status: 74, output: error.localizedDescription) }
                p.standardInput = input
            } else {
                p.standardInput = FileHandle.nullDevice
            }
            do { try p.run() } catch { return CommandResult(status: 126, output: error.localizedDescription) }
            let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            killer.cancel()
            var text = String(decoding: data, as: UTF8.self)
                .replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if text.count > 1500 { text = String(text.suffix(1500)) }
            return CommandResult(status: p.terminationStatus, output: text)
        }.value
    }
}

public enum ToolingActionError: LocalizedError, Equatable {
    case notAllowed(String)
    case invalidInput(String)
    case alreadyExists(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notAllowed(let m), .invalidInput(let m), .alreadyExists(let m), .failed(let m): m
        }
    }
}

/// How an item can be removed. Nil means "not removable from here" (the UI hides the button).
public enum RemovalMethod: Equatable, Sendable {
    case trash                 // moved to the macOS Trash (restorable)
    case cli(String)           // human-readable command that will run
    case editOpenCodeConfig    // delete one key from opencode.json (backup first)
}

public enum NewMCP: Sendable, Equatable {
    case remote(url: String, headers: [String: String])
    case local(command: String, env: [String: String])
}

/// The only place that changes anything on disk or runs external commands for tool management.
/// Everything is validated here, nothing is deleted permanently, and edited config files are backed up first.
public struct ToolingActions: Sendable {
    public let home: URL
    public let env: [String: String]
    public let runner: CommandRunning

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                env: [String: String] = ProcessInfo.processInfo.environment,
                runner: CommandRunning = ShellCommandRunner()) {
        self.home = home
        self.env = env
        self.runner = runner
    }

    // MARK: - Roots

    private func expand(_ p: String) -> URL { URL(fileURLWithPath: (p as NSString).expandingTildeInPath) }

    var openCodeBase: URL {
        env["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : expand($0).appendingPathComponent("opencode") }
            ?? home.appendingPathComponent(".config/opencode")
    }
    var claudeBase: URL { env["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : expand($0) } ?? home.appendingPathComponent(".claude") }
    var codexBase: URL { env["CODEX_HOME"].flatMap { $0.isEmpty ? nil : expand($0) } ?? home.appendingPathComponent(".codex") }

    /// Folders whose direct children we are willing to move to the Trash.
    var trashableRoots: [URL] {
        [openCodeBase.appendingPathComponent("skills"), openCodeBase.appendingPathComponent("agents"),
         openCodeBase.appendingPathComponent("plugins"),
         claudeBase.appendingPathComponent("skills"), claudeBase.appendingPathComponent("agents"),
         codexBase.appendingPathComponent("skills"), home.appendingPathComponent(".agents/skills")]
    }

    public func skillsRoot(for tool: ToolID) -> URL {
        switch tool {
        case .opencode: openCodeBase.appendingPathComponent("skills")
        case .claudeCode: claudeBase.appendingPathComponent("skills")
        case .codex: codexBase.appendingPathComponent("skills")
        }
    }

    // MARK: - Capabilities

    public func removalMethod(for item: ToolingItem) -> RemovalMethod? {
        // Project / plugin / synced items are list-only; e.g. a project MCP must never reach `claude mcp remove --scope user`.
        guard item.source == nil else { return nil }
        switch (item.tool, item.kind) {
        case (_, .skill), (_, .agent):
            return isDirectChildOfTrashableRoot(item.location) ? .trash : nil
        case (.opencode, .plugin):
            if isDirectChildOfTrashableRoot(item.location), item.spec == nil { return .trash }
            return item.spec.map { .cli("opencode plugin remove \($0)") }
        case (.opencode, .mcp):
            return .editOpenCodeConfig
        case (.claudeCode, .mcp):
            return .cli("claude mcp remove --scope user \(item.name)")
        case (.claudeCode, .plugin):
            return .cli("claude plugin uninstall \(item.name)")
        default:
            return nil
        }
    }

    /// Claude Code plugins can be switched on/off without uninstalling.
    public func canToggle(_ item: ToolingItem) -> Bool { item.tool == .claudeCode && item.kind == .plugin && item.source == nil }

    /// Remote OpenCode MCP servers may need OAuth.
    public func canAuthorize(_ item: ToolingItem) -> Bool {
        item.tool == .opencode && item.kind == .mcp && item.detail.hasPrefix("remote")
    }

    private func isDirectChildOfTrashableRoot(_ path: String?) -> Bool {
        guard let path else { return false }
        let url = URL(fileURLWithPath: path)
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        return trashableRoots.contains { $0.standardizedFileURL.path == parent }
    }

    // MARK: - Validation

    public static func validateName(_ name: String) throws {
        guard !name.isEmpty, name.count <= 64,
              name.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.@-]*$"#, options: .regularExpression) != nil
        else { throw ToolingActionError.invalidInput(L("名稱只能使用英數字、-、_、.、@，且不可為空（最長 64 字元）。", "Names can only use letters, digits, -, _, . and @, and can't be empty (64 characters at most).")) }
    }

    public static func validateSpec(_ spec: String) throws {
        guard !spec.isEmpty, !spec.hasPrefix("-"), spec.rangeOfCharacter(from: .whitespacesAndNewlines) == nil, spec.count <= 300
        else { throw ToolingActionError.invalidInput(L("套件名稱不可為空、不可含空白、也不可以 - 開頭。", "The package name can't be empty, contain spaces or start with -.")) }
    }

    public static func validateURL(_ text: String) throws {
        guard let u = URL(string: text), let host = u.host, !host.isEmpty,
              u.scheme == "https" || (u.scheme == "http" && ["localhost", "127.0.0.1"].contains(host))
        else { throw ToolingActionError.invalidInput(L("網址必須是 https://（本機測試可用 http://localhost）。", "The URL must start with https:// (http://localhost is fine for local testing).")) }
    }

    /// "Key: Value" (headers) or "KEY=value" (environment), one per line. Errors give the line number only: the text may hold a token.
    public static func parsePairs(_ text: String, separator: Character) throws -> [String: String] {
        var out: [String: String] = [:]
        for (i, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            if line.allSatisfy(\.isWhitespace) { continue }
            let parts = line.split(separator: separator, maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, line.first != separator, !parts[0].isEmpty, !parts[1].isEmpty
            else { throw ToolingActionError.invalidInput(L("第 \(i + 1) 行格式不對，請用\(separator == ":" ? "「Key: Value」" : "「KEY=value」")。", "Line \(i + 1) is not in the form \(separator == ":" ? "“Key: Value”" : "“KEY=value”").")) }
            out[parts[0]] = parts[1]
        }
        return out
    }

    // MARK: - Remove

    @discardableResult
    public func remove(_ item: ToolingItem) async throws -> String {
        guard let method = removalMethod(for: item) else {
            throw ToolingActionError.notAllowed(L("這個項目無法從這裡移除，請手動處理。", "This item can't be removed from here. Please do it by hand."))
        }
        switch method {
        case .trash:
            guard let path = item.location else { throw ToolingActionError.notAllowed(L("找不到項目位置。", "The item's location was not found.")) }
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            return L("已移到垃圾桶，可從垃圾桶復原。", "Moved to the Trash. You can restore it from there.")
        case .editOpenCodeConfig:
            let file = try fileURL(item)
            // `spec` is the parent path plus the name, and the name may contain dots itself.
            let parent = item.spec?.dropLast(item.name.count + 1).split(separator: ".").map(String.init) ?? ["mcp", "servers"]
            try removeConfigKey(path: parent + [item.name], in: file)
            return L("已從 \(file.lastPathComponent) 移除 \(item.name)（已備份原檔，註解與排版保留）。", "Removed \(item.name) from \(file.lastPathComponent) (original backed up, comments and layout kept).")
        case .cli:
            switch (item.tool, item.kind) {
            case (.opencode, .plugin):
                try Self.validateSpec(item.spec ?? "")
                return try await check(runner.run("opencode", ["plugin", "remove", item.spec ?? ""], timeout: 120))
            case (.claudeCode, .mcp):
                try Self.validateName(item.name)
                return try await check(runner.run("claude", ["mcp", "remove", "--scope", "user", item.name], timeout: 60))
            case (.claudeCode, .plugin):
                try Self.validateSpec(item.name)
                return try await check(runner.run("claude", ["plugin", "uninstall", item.name], timeout: 120))
            default:
                throw ToolingActionError.notAllowed(L("不支援的移除方式。", "This kind of removal is not supported."))
            }
        }
    }

    private func check(_ r: CommandResult) throws -> String {
        guard r.succeeded else { throw ToolingActionError.failed(r.output.isEmpty ? L("指令失敗（代碼 \(r.status)）", "The command failed (code \(r.status))") : r.output) }
        return r.output.isEmpty ? L("完成。", "Done.") : r.output
    }

    func fileURL(_ item: ToolingItem) throws -> URL {
        guard let path = item.location, FileManager.default.fileExists(atPath: path) else {
            throw ToolingActionError.failed(L("找不到設定檔。", "The settings file was not found."))
        }
        // Only OpenCode's own config files may be edited, whatever the item claims as its location.
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard url.deletingLastPathComponent().path == openCodeBase.standardizedFileURL.path,
              ["opencode.json", "opencode.jsonc"].contains(url.lastPathComponent)
        else { throw ToolingActionError.notAllowed(L("只能編輯 OpenCode 的設定檔。", "Only OpenCode's settings file can be edited.")) }
        return url
    }

    /// Deletes one key from an OpenCode config file. OpenCode has no `mcp remove` command and its docs say to
    /// delete the entry by hand, so the edit is surgical: comments, key order and formatting all survive.
    func removeConfigKey(path: [String], in file: URL) throws {
        let text = try String(contentsOf: file, encoding: .utf8)
        let updated = try JSONCText.removingKey(path: path, in: text)
        try Self.backup(file)
        try Self.overwrite(file, with: updated)
    }

    private static func overwrite(_ file: URL, with text: String) throws {
        // An atomic write would replace a link with a new file that has the link's own mode, readable by everyone.
        let file = file.resolvingSymlinksInPath()
        let original = (try? FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions]) as? NSNumber
        try Data(text.utf8).write(to: file, options: .atomic)
        // An atomic write replaces the inode; keep the original's (often 0600) permissions.
        if let original { try? FileManager.default.setAttributes([.posixPermissions: original], ofItemAtPath: file.path) }
    }

    @discardableResult
    static func backup(_ file: URL) throws -> URL {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds] // two edits within one second must not collide
        let stamp = f.string(from: Date()).replacingOccurrences(of: ":", with: "")
        let dest = file.deletingLastPathComponent().appendingPathComponent("\(file.lastPathComponent).usageview-bak-\(stamp)")
        try FileManager.default.copyItem(at: file.resolvingSymlinksInPath(), to: dest) // copy the content, not a link
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
        return dest
    }

    // MARK: - Toggle / authorize

    @discardableResult
    public func setEnabled(_ item: ToolingItem, enabled: Bool) async throws -> String {
        guard canToggle(item) else { throw ToolingActionError.notAllowed(L("這個項目不能切換啟用狀態。", "This item can't be turned on or off.")) }
        try Self.validateSpec(item.name)
        return try await check(runner.run("claude", ["plugin", enabled ? "enable" : "disable", item.name], timeout: 60))
    }

    /// OAuth is interactive: the authorization link is printed by the CLI and must stay visible, so the command
    /// is handed to Terminal.app instead of being captured in a pipe (OpenCode's own docs warn about hiding it).
    @discardableResult
    public func authorize(_ item: ToolingItem, opener: (String) -> Bool = ToolingActions.openInTerminal) throws -> String {
        guard canAuthorize(item) else { throw ToolingActionError.notAllowed(L("這個項目不需要授權。", "This item doesn't need authorization.")) }
        try Self.validateName(item.name)
        guard opener("opencode mcp auth \(item.name)") else {
            throw ToolingActionError.failed(L("無法開啟「終端機」，請手動執行：opencode mcp auth \(item.name)", "Could not open Terminal. Run this yourself: opencode mcp auth \(item.name)"))
        }
        return L("已在「終端機」開始授權流程，請在那裡完成瀏覽器登入。完成後可按「重新掃描」。", "Authorization started in Terminal. Finish signing in with your browser there, then press Rescan.")
    }

    public static func openInTerminal(_ command: String) -> Bool {
        let script = """
        tell application "Terminal"
            activate
            do script "\(command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))"
        end tell
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    // MARK: - Add

    /// Copies a local skill folder (must contain SKILL.md) into the tool's skills folder. Never overwrites.
    @discardableResult
    public func installSkill(from source: URL, for tool: ToolID) throws -> String {
        let name = source.lastPathComponent
        try Self.validateName(name)
        guard FileManager.default.fileExists(atPath: source.appendingPathComponent("SKILL.md").path) else {
            throw ToolingActionError.invalidInput(L("所選資料夾裡沒有 SKILL.md，不是有效的 skill。", "The folder has no SKILL.md, so it is not a valid skill."))
        }
        let root = skillsRoot(for: tool)
        let dest = root.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: dest.path) else {
            throw ToolingActionError.alreadyExists(L("\(tool.displayName) 已經有同名的 skill「\(name)」，不會覆蓋。", "\(tool.displayName) already has a skill named “\(name)”. It will not be overwritten."))
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: dest)
        return L("已安裝到 \((dest.path as NSString).abbreviatingWithTildeInPath)", "Installed to \((dest.path as NSString).abbreviatingWithTildeInPath)")
    }

    @discardableResult
    public func addPlugin(_ spec: String, for tool: ToolID) async throws -> String {
        let spec = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        try Self.validateSpec(spec)
        switch tool {
        case .opencode: return try await check(runner.run("opencode", ["plugin", "add", spec], timeout: 180))
        case .claudeCode: return try await check(runner.run("claude", ["plugin", "install", spec], timeout: 180))
        case .codex: throw ToolingActionError.notAllowed(L("Codex 暫不支援從這裡新增 plugin。", "Adding Codex plugins from here is not supported yet."))
        }
    }

    /// Header and env values never become command-line arguments, which every program on this Mac can read:
    /// Claude Code takes the server on stdin; OpenCode gets placeholders that are then replaced in its config file.
    /// With OpenCode a secret inside the URL or the command itself is still visible, and OpenCode logs it.
    @discardableResult
    public func addMCP(name: String, spec: NewMCP, for tool: ToolID) async throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try Self.validateName(name)
        switch (tool, spec) {
        case (.opencode, .remote(let url, let headers)):
            try Self.validateURL(url)
            return try await addToOpenCode(["--url", url], flag: "--header", secrets: headers, trailing: [name])
        case (.opencode, .local(let command, let env)):
            return try await addToOpenCode([], flag: "--env", secrets: env, trailing: [name, "--"] + Self.splitCommand(command))
        case (.claudeCode, .remote(let url, let headers)):
            try Self.validateURL(url)
            return try await addToClaude(name, ["type": "http", "url": url, "headers": headers])
        case (.claudeCode, .local(let command, let env)):
            let parts = try Self.splitCommand(command)
            return try await addToClaude(name, ["type": "stdio", "command": parts[0], "args": Array(parts.dropFirst()), "env": env])
        case (.codex, _):
            throw ToolingActionError.notAllowed(L("Codex 暫不支援從這裡新增 MCP。", "Adding Codex MCP servers from here is not supported yet."))
        }
    }

    private func addToClaude(_ name: String, _ server: [String: Any]) async throws -> String {
        let r = await runner.run("claude", ["mcp", "add-json", name, "-", "--scope", "user"],
                                 stdin: try JSONSerialization.data(withJSONObject: server), timeout: 60)
        guard r.succeeded || r.output.isEmpty else {
            throw ToolingActionError.failed(L("\(r.output)\n（若訊息提到 JSON 格式錯誤，請先更新 Claude Code：舊版不能用安全的方式接收金鑰。）", "\(r.output)\n(If this mentions malformed JSON, update Claude Code first: older versions can't take keys safely.)"))
        }
        return try check(r)
    }

    private func addToOpenCode(_ args: [String], flag: String, secrets: [String: String], trailing: [String]) async throws -> String {
        let entries = secrets.sorted { $0.key < $1.key }.map { (key: $0.key, value: $0.value, placeholder: "usageview-\(UUID().uuidString)") }
        let result = await runner.run("opencode", ["mcp", "add", "--global"] + args
            + entries.flatMap { [flag, "\($0.key)=\($0.placeholder)"] } + trailing, timeout: 60)
        // Also after a failure: a command that timed out may already have written the placeholders.
        let stored = try entries.isEmpty || storeSecrets(entries.map { ($0.placeholder, $0.value) })
        let output = try check(result)
        guard stored else { throw Self.secretsNotStored }
        return output
    }

    private static var secretsNotStored: ToolingActionError { .failed(
        L("已新增，但標頭或環境變數沒有寫入 OpenCode 的設定檔，目前是無效的代號；請用同一個名稱再新增一次。", "Added, but the headers or variables did not reach OpenCode's settings file, which now holds a placeholder that does not work. Add it again under the same name.")) }

    /// False when no OpenCode config file holds the placeholders.
    private func storeSecrets(_ entries: [(placeholder: String, value: String)]) throws -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes // OpenCode does not resolve {file:~\/x}
        let folders = [env["OPENCODE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : expand($0) }, openCodeBase].compactMap { $0 }
        for file in folders.flatMap({ [$0.appendingPathComponent("opencode.jsonc"), $0.appendingPathComponent("opencode.json")] }) {
            let file = file.resolvingSymlinksInPath()
            guard var text = try? String(contentsOf: file, encoding: .utf8),
                  entries.allSatisfy({ text.contains("\"\($0.placeholder)\"") }) else { continue }
            do {
                for e in entries {
                    text = text.replacingOccurrences(of: "\"\(e.placeholder)\"", with: String(decoding: try encoder.encode(e.value), as: UTF8.self))
                }
                // OpenCode creates the file readable by everyone; `overwrite` keeps the mode set here.
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                try Self.overwrite(file, with: text)
            } catch { throw Self.secretsNotStored }
            return true
        }
        return false
    }

    public static func splitCommand(_ text: String) throws -> [String] {
        let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = parts.first, !first.hasPrefix("-") else {
            throw ToolingActionError.invalidInput(L("請輸入要執行的指令，例如 npx -y some-mcp-server。", "Enter the command to run, such as npx -y some-mcp-server."))
        }
        return parts
    }
}
