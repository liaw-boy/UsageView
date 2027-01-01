import AppKit
import Foundation

public struct ConversationMessage: Sendable, Identifiable {
    public let id: String
    public let role: String
    public let text: String
    public let timestamp: Date?

    public init(id: String = UUID().uuidString, role: String, text: String, timestamp: Date? = nil) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
    }

    public var formattedTimestamp: String {
        guard let ts = timestamp else { return "" }
        let cal = Calendar.current
        let f = DateFormatter()
        if cal.isDateInToday(ts) {
            f.dateFormat = "HH:mm:ss"
        } else {
            f.dateFormat = "MM/dd HH:mm"
        }
        return f.string(from: ts)
    }
}

public struct ConversationSession: Identifiable, Sendable {
    public let id: String
    public let provider: ProviderID
    public let projectName: String
    public let projectPath: String
    public let prompt: String
    public let createdAt: Date
    public let updatedAt: Date
    public let totalSizeBytes: Int64
    public let mainFilePath: String
    public let subagentDirPath: String?
    public let tokenCount: Int
    public let costUSD: Double
    public let messageCount: Int

    public init(
        id: String,
        provider: ProviderID,
        projectName: String,
        projectPath: String,
        prompt: String,
        createdAt: Date,
        updatedAt: Date,
        totalSizeBytes: Int64,
        mainFilePath: String,
        subagentDirPath: String? = nil,
        tokenCount: Int = 0,
        costUSD: Double = 0.0,
        messageCount: Int = 0
    ) {
        self.id = id
        self.provider = provider
        self.projectName = projectName
        self.projectPath = projectPath
        self.prompt = prompt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.totalSizeBytes = totalSizeBytes
        self.mainFilePath = mainFilePath
        self.subagentDirPath = subagentDirPath
        self.tokenCount = tokenCount
        self.costUSD = costUSD
        self.messageCount = messageCount
    }

    public var formattedSize: String { Self.formatSize(totalSizeBytes) }

    public static func formatSize(_ size: Int64) -> String {
        let bytes = Double(size)
        if bytes >= 1024 * 1024 * 1024 {
            return String(format: "%.2f GB", bytes / (1024 * 1024 * 1024))
        } else if bytes >= 1024 * 1024 {
            return String(format: "%.1f MB", bytes / (1024 * 1024))
        } else if bytes >= 1024 {
            return String(format: "%.0f KB", bytes / 1024)
        } else {
            return "\(size) B"
        }
    }

    public var formattedRelativeTime: String {
        let secs = max(0, Int(Date().timeIntervalSince(updatedAt)))
        let m = secs / 60
        let h = m / 60
        let d = h / 24
        if d > 30 {
            let months = d / 30
            return L("\(months) 個月前", "\(months)mo ago")
        } else if d > 0 {
            return L("\(d) 天前", "\(d)d ago")
        } else if h > 0 {
            return L("\(h) 小時前", "\(h)h ago")
        } else if m > 0 {
            return L("\(m) 分鐘前", "\(m)m ago")
        } else {
            return L("剛剛", "just now")
        }
    }
}

public actor ConversationManager {
    public static let shared = ConversationManager()

    private let codexHomeOverride: URL?
    private let geminiRootOverride: URL?
    private let claudeHome: URL

    /// The arguments are for tests; by default `$CODEX_HOME` (or `~/.codex`), `~/.gemini` and `~/.claude` are used.
    public init(codexHome: URL? = nil, geminiRoot: URL? = nil, claudeHome: URL? = nil) {
        self.claudeHome = claudeHome ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
        codexHomeOverride = codexHome
        geminiRootOverride = geminiRoot
    }

    /// Sessions the one-tap cleanup may move to the Trash: not updated for `minAgeDays` and at least `minSizeMB` big.
    public static func cleanupCandidates(from sessions: [ConversationSession], minAgeDays: Int, minSizeMB: Int,
                                         now: Date = Date()) -> [ConversationSession] {
        let cutoff = now.addingTimeInterval(-Double(minAgeDays) * 86400)
        let minBytes = Int64(minSizeMB) * 1024 * 1024
        return sessions.filter { $0.updatedAt < cutoff && $0.totalSizeBytes >= minBytes }
    }

    public struct StorageStats: Sendable {
        public var totalBytes: Int64 = 0
        public var claudeBytes: Int64 = 0
        public var antigravityBytes: Int64 = 0
        public var codexBytes: Int64 = 0
        public var claudeCount: Int = 0
        public var antigravityCount: Int = 0
        public var codexCount: Int = 0

        public init(
            totalBytes: Int64 = 0,
            claudeBytes: Int64 = 0,
            antigravityBytes: Int64 = 0,
            claudeCount: Int = 0,
            antigravityCount: Int = 0,
            codexBytes: Int64 = 0,
            codexCount: Int = 0
        ) {
            self.codexBytes = codexBytes
            self.codexCount = codexCount
            self.totalBytes = totalBytes
            self.claudeBytes = claudeBytes
            self.antigravityBytes = antigravityBytes
            self.claudeCount = claudeCount
            self.antigravityCount = antigravityCount
        }

        public var formattedTotal: String {
            formatBytes(totalBytes)
        }
        public var formattedClaude: String {
            formatBytes(claudeBytes)
        }
        public var formattedAntigravity: String {
            formatBytes(antigravityBytes)
        }
        public var formattedCodex: String {
            formatBytes(codexBytes)
        }

        private func formatBytes(_ b: Int64) -> String {
            let bytes = Double(b)
            if bytes >= 1024 * 1024 * 1024 {
                return String(format: "%.2f GB", bytes / (1024 * 1024 * 1024))
            } else if bytes >= 1024 * 1024 {
                return String(format: "%.1f MB", bytes / (1024 * 1024))
            } else {
                return String(format: "%.0f KB", bytes / 1024)
            }
        }
    }

    // MARK: - Scan All

    public func scanAll() -> (sessions: [ConversationSession], stats: StorageStats) {
        var sessions: [ConversationSession] = []
        var stats = StorageStats()

        // 1. Claude
        let claudeSessions = scanClaudeSessions()
        sessions.append(contentsOf: claudeSessions)
        for s in claudeSessions {
            stats.claudeBytes += s.totalSizeBytes
            stats.claudeCount += 1
        }

        // 2. Antigravity
        let antigravitySessions = scanAntigravitySessions()
        sessions.append(contentsOf: antigravitySessions)
        for s in antigravitySessions {
            stats.antigravityBytes += s.totalSizeBytes
            stats.antigravityCount += 1
        }

        // 3. Codex
        let codexSessions = scanCodexSessions()
        sessions.append(contentsOf: codexSessions)
        for s in codexSessions {
            stats.codexBytes += s.totalSizeBytes
            stats.codexCount += 1
        }

        stats.totalBytes = stats.claudeBytes + stats.antigravityBytes + stats.codexBytes
        return (sessions, stats)
    }

    // MARK: - Claude Scanner

    func scanClaudeSessions() -> [ConversationSession] {
        let historyURL = claudeHome.appendingPathComponent("history.jsonl")
        var historyMap: [String: (prompt: String, project: String, createdAt: Date, updatedAt: Date)] = [:]

        if let historyData = try? Data(contentsOf: historyURL) {
            for line in historyData.split(separator: UInt8(ascii: "\n")) {
                guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                      let sid = obj["sessionId"] as? String, !sid.isEmpty
                else { continue }
                let prompt = (obj["display"] as? String) ?? ""
                let proj = (obj["project"] as? String) ?? ""
                let tsNum = (obj["timestamp"] as? NSNumber)?.doubleValue ?? 0
                let ts = tsNum > 0 ? Date(timeIntervalSince1970: tsNum / 1000.0) : Date()

                if let existing = historyMap[sid] {
                    let latestTs = max(existing.updatedAt, ts)
                    historyMap[sid] = (
                        existing.prompt.isEmpty ? prompt : existing.prompt,
                        existing.project.isEmpty ? proj : existing.project,
                        existing.createdAt,
                        latestTs
                    )
                } else {
                    historyMap[sid] = (prompt, proj, ts, ts)
                }
            }
        }

        let projectsURL = claudeHome.appendingPathComponent("projects")
        guard let pEntries = try? FileManager.default.contentsOfDirectory(at: projectsURL, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return []
        }

        var results: [ConversationSession] = []

        for pDir in pEntries {
            guard (try? pDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let dirName = pDir.lastPathComponent
            let decodedProject = decodeClaudeProjectName(dirName)

            guard let files = try? FileManager.default.contentsOfDirectory(at: pDir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else {
                continue
            }

            for file in files where file.pathExtension == "jsonl" {
                let sid = file.deletingPathExtension().lastPathComponent
                let mainSize = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let mainMtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()

                // Check subagents dir: <project>/<sid>/
                let subDir = pDir.appendingPathComponent(sid)
                var subSize: Int64 = 0
                var subDirExists = false
                var latestFileMtime = mainMtime

                if (try? subDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    subDirExists = true
                    if let enumerator = FileManager.default.enumerator(at: subDir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) {
                        for case let subFile as URL in enumerator {
                            guard subFile.lastPathComponent != ".DS_Store" else { continue }
                            if let vals = try? subFile.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) {
                                subSize += Int64(vals.fileSize ?? 0)
                                if subFile.pathExtension == "jsonl", let m = vals.contentModificationDate, m > latestFileMtime {
                                    latestFileMtime = m
                                }
                            }
                        }
                    }
                }

                let totalSize = Int64(mainSize) + subSize
                let hInfo = historyMap[sid]
                var prompt = hInfo?.prompt ?? ""
                let projPath = hInfo?.project ?? decodedProject
                let createdAt = hInfo?.createdAt ?? mainMtime
                // Times written by Claude Code itself, never corrupted by Finder opening. history.jsonl only has prompts
                // typed in the terminal, so the log's own last time decides whether the session is really old. Without one (a huge last line), the file's
                // own time does: too new is harmless, too old would offer a conversation in use for cleanup.
                let updatedAt = max(hInfo?.updatedAt ?? .distantPast, lastClaudeTimestamp(in: file) ?? latestFileMtime)

                // If prompt is empty, read the first user prompt from the file
                if prompt.isEmpty {
                    prompt = extractFirstClaudePrompt(from: file) ?? ""
                }
                if prompt.isEmpty {
                    prompt = L("對話 \(sid.prefix(8))", "Chat \(sid.prefix(8))")
                }

                let projName = (projPath as NSString).lastPathComponent

                results.append(ConversationSession(
                    id: sid,
                    provider: .claude,
                    projectName: projName.isEmpty ? "Claude" : projName,
                    projectPath: projPath,
                    prompt: prompt,
                    createdAt: createdAt,
                    updatedAt: updatedAt,
                    totalSizeBytes: totalSize,
                    mainFilePath: file.path,
                    subagentDirPath: subDirExists ? subDir.path : nil,
                    tokenCount: 0,
                    costUSD: 0.0,
                    messageCount: 0
                ))
            }
        }

        return results
    }

    private func decodeClaudeProjectName(_ dirName: String) -> String {
        // e.g. -Users-alice-work-demo-app
        var s = dirName
        if s.hasPrefix("-") { s.removeFirst() }
        let parts = s.split(separator: "-").map(String.init)
        if parts.count >= 2, parts[0] == "Users" {
            return "/" + parts.joined(separator: "/")
        }
        return dirName
    }

    private func lastClaudeTimestamp(in url: URL) -> Date? {
        // The second, larger read is for sessions that end in one very long line.
        for maxBytes in [64 * 1024, 4 * 1024 * 1024] {
            for line in readTrailingLines(url: url, maxBytes: maxBytes).reversed() {
                if let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let d = Parse.date(obj["timestamp"]) { return d }
            }
        }
        return nil
    }

    private func extractFirstClaudePrompt(from url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let lines = handle.readData(ofLength: 256 * 1024).split(separator: UInt8(ascii: "\n")).map { Data($0) }
        return parseClaudeMessages(lines: lines).first { $0.role == "User" }.flatMap { Self.cleanPrompt($0.text) }
    }

    // MARK: - Codex Scanner

    private func codexHomeURL() -> URL {
        if let codexHomeOverride { return codexHomeOverride }
        let env = ProcessInfo.processInfo.environment["CODEX_HOME"].map { ($0 as NSString).expandingTildeInPath }
        let path = env.flatMap { $0.hasPrefix("/") ? $0 : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// One session = one rollout `.jsonl` file under `sessions/` or `archived_sessions/`.
    func scanCodexSessions() -> [ConversationSession] {
        let fm = FileManager.default
        let base = codexHomeURL()
        var results: [ConversationSession] = []

        for root in ["sessions", "archived_sessions"] {
            let rootURL = base.appendingPathComponent(root, isDirectory: true)
            guard let enumerator = fm.enumerator(at: rootURL, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]) else { continue }
            for case let file as URL in enumerator where file.pathExtension == "jsonl" {
                guard let vals = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                      vals.isRegularFile == true
                else { continue }
                let mtime = vals.contentModificationDate ?? Date()
                let meta = readCodexMeta(from: file)
                let sid = file.deletingPathExtension().lastPathComponent
                let projPath = meta.cwd ?? ""
                let projName = (projPath as NSString).lastPathComponent
                results.append(ConversationSession(
                    id: sid,
                    provider: .codex,
                    projectName: projName.isEmpty ? "Codex" : projName,
                    projectPath: projPath,
                    prompt: meta.prompt ?? L("對話 \(sid.suffix(8))", "Chat \(sid.suffix(8))"),
                    createdAt: meta.createdAt ?? mtime,
                    updatedAt: mtime,
                    totalSizeBytes: Int64(vals.fileSize ?? 0),
                    mainFilePath: file.path
                ))
            }
        }
        return results
    }

    /// Reads only the head of the file: working directory, start time and the first user message.
    private func readCodexMeta(from url: URL) -> (cwd: String?, createdAt: Date?, prompt: String?) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return (nil, nil, nil) }
        defer { try? handle.close() }
        let chunk = handle.readData(ofLength: 256 * 1024)
        var cwd: String?, createdAt: Date?, prompt: String?

        for line in chunk.split(separator: UInt8(ascii: "\n")) {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let type = obj["type"] as? String,
                  let payload = obj["payload"] as? [String: Any]
            else { continue }

            if type == "session_meta" {
                cwd = cwd ?? payload["cwd"] as? String
                createdAt = createdAt ?? Parse.date(payload["timestamp"] ?? obj["timestamp"])
            } else if prompt == nil, type == "event_msg", payload["type"] as? String == "user_message",
                      let msg = payload["message"] as? String {
                prompt = Self.cleanPrompt(msg)
            } else if prompt == nil, type == "response_item", payload["role"] as? String == "user",
                      let parts = payload["content"] as? [[String: Any]] {
                let text = parts.compactMap { $0["text"] as? String }.joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                // Skip injected context blocks (environment / instructions), keep real user text.
                if !text.isEmpty, !text.hasPrefix("<") { prompt = Self.cleanPrompt(text) }
            }
            if cwd != nil, createdAt != nil, prompt != nil { break }
        }
        return (cwd, createdAt, prompt)
    }

    private static func cleanPrompt(_ raw: String) -> String? {
        let t = raw.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : String(t.prefix(200))
    }

    // MARK: - Antigravity Scanner

    private func geminiRootURL() -> URL {
        geminiRootOverride ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini", isDirectory: true)
    }

    func scanAntigravitySessions() -> [ConversationSession] {
        let fm = FileManager.default
        let geminiDir = geminiRootURL()
        guard let entries = try? fm.contentsOfDirectory(atPath: geminiDir.path) else {
            return []
        }

        // Scan all ~/.gemini/antigravity* folders (e.g. antigravity, antigravity-cli, antigravity-ide), skipping backups.
        let agyRoots = entries
            .filter { $0.hasPrefix("antigravity") && !$0.lowercased().contains("backup") }
            .sorted()
            .map { geminiDir.appendingPathComponent($0, isDirectory: true) }

        var results: [ConversationSession] = []
        var seenCanonical = Set<String>()

        for root in agyRoots {
            let convDir = root.appendingPathComponent("conversations", isDirectory: true)
            let brainBase = root.appendingPathComponent("brain", isDirectory: true)

            guard let files = try? fm.contentsOfDirectory(at: convDir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else {
                continue
            }

            for file in files where file.pathExtension == "db" {
                let canon = file.resolvingSymlinksInPath().path
                guard seenCanonical.insert(canon).inserted else { continue }

                let cid = file.deletingPathExtension().lastPathComponent
                let dbSize = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                var latestMtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()

                var extraSize: Int64 = 0

                // Check db-wal and db-shm
                for suffix in ["-wal", "-shm"] {
                    let sideURL = URL(fileURLWithPath: file.path + suffix)
                    if let vals = try? sideURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) {
                        extraSize += Int64(vals.fileSize ?? 0)
                        if let m = vals.contentModificationDate, m > latestMtime { latestMtime = m }
                    }
                }

                // Check brain dir: <root>/brain/<cid>
                let brainDir = brainBase.appendingPathComponent(cid)
                var brainDirExists = false
                if (try? brainDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    brainDirExists = true
                    if let enumerator = fm.enumerator(at: brainDir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) {
                        for case let subFile as URL in enumerator {
                            guard subFile.lastPathComponent != ".DS_Store" else { continue }
                            if let vals = try? subFile.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) {
                                extraSize += Int64(vals.fileSize ?? 0)
                                if let m = vals.contentModificationDate, m > latestMtime {
                                    latestMtime = m
                                }
                            }
                        }
                    }
                }

                let totalSize = Int64(dbSize) + extraSize

                // Read first prompt and true last timestamp from transcript
                var prompt = ""
                var trueLastDate: Date? = nil
                // Antigravity transcripts carry no project path, so leave it empty.
                let projectPath = ""
                let transcriptURL = brainDir.appendingPathComponent(".system_generated/logs/transcript.jsonl")

                if let tData = try? Data(contentsOf: transcriptURL) {
                    let lines = tData.split(separator: UInt8(ascii: "\n"))
                    for line in lines.reversed() {
                        guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                              let ca = obj["created_at"] as? String,
                              let d = Parse.date(ca)
                        else { continue }
                        trueLastDate = d
                        break
                    }
                    for line in lines {
                        guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                              let type = obj["type"] as? String, type == "USER_INPUT",
                              let content = obj["content"] as? String
                        else { continue }

                        if content.contains("<USER_REQUEST>") {
                            let parts = content.components(separatedBy: "<USER_REQUEST>")
                            if parts.count > 1 {
                                let sub = parts[1].components(separatedBy: "</USER_REQUEST>").first ?? ""
                                prompt = sub.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                        } else {
                            prompt = content.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                        break
                    }
                }

                if prompt.isEmpty {
                    prompt = L("對話 \(cid.prefix(8))", "Chat \(cid.prefix(8))")
                }

                let projName = (projectPath as NSString).lastPathComponent
                let updatedAt = trueLastDate ?? latestMtime

                results.append(ConversationSession(
                    id: cid,
                    provider: .antigravity,
                    projectName: projName.isEmpty ? "Antigravity" : projName,
                    projectPath: projectPath,
                    prompt: prompt,
                    createdAt: updatedAt,
                    updatedAt: updatedAt,
                    totalSizeBytes: totalSize,
                    mainFilePath: file.path,
                    subagentDirPath: brainDirExists ? brainDir.path : nil,
                    tokenCount: 0,
                    costUSD: 0.0,
                    messageCount: 0
                ))
            }
        }

        return results
    }

    // MARK: - Safe Delete / Trash Action

    /// What one trash action moved, so it can be undone.
    public struct TrashResult: Sendable {
        public struct Move: Sendable {
            let original: URL
            let trashed: URL
        }

        public var freedBytes: Int64 = 0
        public var count = 0
        public var moves: [Move] = []
        /// Files of conversations that could be neither moved completely nor put back.
        public var stranded = 0
    }

    public struct RollbackFailed: LocalizedError {
        let files: Int
        public var errorDescription: String? {
            L("只移動了一部分，且有 \(files) 個檔案無法自動放回。請打開「垃圾桶」，在檔案上按右鍵選「放回原處」；原處已有同名檔案時，請先不要放回。", "Only part of it was moved, and files that could not be put back automatically: \(files). Open the Trash, right-click each file and choose Put Back. If a file with the same name is already there, don't put it back yet.")
        }
    }

    /// Moves every file of the session to the macOS Trash, or none of them: when one can't be moved, the others go back.
    public func moveToTrash(session: ConversationSession) throws -> TrashResult {
        // Only ever touch files inside the CLIs' own data folders, never symlinks.
        var paths = [session.mainFilePath] + (session.subagentDirPath.map { [$0] } ?? [])
        for path in paths where !isTrashable(path) {
            throw CocoaError(.fileWriteNoPermission)
        }
        // Already gone (trashed a moment ago, or cleaned up by the CLI): success here would offer an undo that restores nothing.
        guard FileManager.default.fileExists(atPath: session.mainFilePath) else { throw CocoaError(.fileNoSuchFile) }
        if session.provider == .antigravity { paths += ["-wal", "-shm"].map { session.mainFilePath + $0 } }

        var result = TrashResult(count: 1)
        do {
            for path in paths where FileManager.default.fileExists(atPath: path) {
                let url = URL(fileURLWithPath: path)
                let size = Self.size(of: url)
                var trashed: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
                if let trashed { result.moves.append(.init(original: url, trashed: trashed as URL)) }
                result.freedBytes += size
            }
        } catch {
            let stuck = restore(result.moves)
            throw stuck > 0 ? RollbackFailed(files: stuck) : error
        }
        return result
    }

    /// Puts trashed files back where they were and returns how many could not be. Never overwrites a newer file, and
    /// keeps an old `-wal` away from a newer database: SQLite would replay it and lose the new rows.
    @discardableResult
    public func restore(_ moves: [TrashResult.Move]) -> Int {
        var blocked = Set<String>() // by latest outcome: a merged undo can hold the same conversation twice
        var failures = 0
        for move in moves {
            let path = move.original.path
            let isSideFile = path.hasSuffix("-wal") || path.hasSuffix("-shm")
            if isSideFile, blocked.contains(String(path.dropLast(4))) {
                failures += 1
            } else if (try? FileManager.default.moveItem(at: move.trashed, to: move.original)) != nil {
                blocked.remove(path)
            } else {
                blocked.insert(path)
                failures += 1
            }
        }
        return failures
    }

    /// Bytes of a file, or of everything inside a folder.
    private static func size(of url: URL) -> Int64 {
        var total = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let inside = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
        while let file = inside?.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    private func isTrashable(_ path: String) -> Bool {
        let roots = [claudeHome, geminiRootURL(), codexHomeURL()]
            .map { $0.resolvingSymlinksInPath().standardizedFileURL.path + "/" }
        let url = URL(fileURLWithPath: path)
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { return false }
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        return roots.contains { resolved.hasPrefix($0) }
    }

    /// True when the CLI wrote to the conversation after `date`. `-shm` files don't count: reading a database touches them.
    private func wasWritten(_ session: ConversationSession, after date: Date) -> Bool {
        let folder = session.subagentDirPath.flatMap {
            FileManager.default.enumerator(at: URL(fileURLWithPath: $0), includingPropertiesForKeys: [.contentModificationDateKey])
        }
        let files = [session.mainFilePath, session.mainFilePath + "-wal"].map { URL(fileURLWithPath: $0) }
            + (folder?.compactMap { $0 as? URL }.filter { $0.lastPathComponent != ".DS_Store" } ?? [])
        return files.contains {
            ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > date
        }
    }

    /// Sessions that can't be moved, or were written to after `scannedAt`, are skipped; `count` says how many were moved.
    public func batchMoveToTrash(sessions: [ConversationSession], scannedAt: Date = .distantFuture) -> TrashResult {
        var total = TrashResult()
        for session in sessions where !wasWritten(session, after: scannedAt) {
            do {
                let one = try moveToTrash(session: session)
                total.freedBytes += one.freedBytes
                total.count += 1
                total.moves += one.moves
            } catch let error as RollbackFailed {
                total.stranded += error.files
            } catch {}
        }
        return total
    }

    // MARK: - Preview Messages (Latest / Trailing First)

    /// Efficiently reads trailing lines from a file up to maxBytes without loading massive files in full.
    private func readTrailingLines(url: URL, maxBytes: Int = 4 * 1024 * 1024) -> [Data] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        if fileSize == 0 { return [] }

        let readSize = min(UInt64(maxBytes), fileSize)
        let offset = fileSize - readSize
        try? handle.seek(toOffset: offset)
        let data = handle.readData(ofLength: Int(readSize))

        var slices = data.split(separator: UInt8(ascii: "\n"))
        // If we sought into the middle of the file, drop the partial first line
        if offset > 0 && !slices.isEmpty {
            slices.removeFirst()
        }
        return slices.map { Data($0) }
    }

    private func cleanMessageText(_ raw: String) -> String {
        var text = raw

        // Remove <thinking>...</thinking>
        while let rStart = text.range(of: "<thinking>"), let rEnd = text.range(of: "</thinking>") {
            if rStart.lowerBound < rEnd.upperBound {
                text.removeSubrange(rStart.lowerBound..<rEnd.upperBound)
            } else { break }
        }
        // Remove <system-reminder>...</system-reminder>
        while let rStart = text.range(of: "<system-reminder>"), let rEnd = text.range(of: "</system-reminder>") {
            if rStart.lowerBound < rEnd.upperBound {
                text.removeSubrange(rStart.lowerBound..<rEnd.upperBound)
            } else { break }
        }
        // Remove <CONTEXT_SUMMARY>...</CONTEXT_SUMMARY>
        while let rStart = text.range(of: "<CONTEXT_SUMMARY>"), let rEnd = text.range(of: "</CONTEXT_SUMMARY>") {
            if rStart.lowerBound < rEnd.upperBound {
                text.removeSubrange(rStart.lowerBound..<rEnd.upperBound)
            } else { break }
        }
        // Remove <ADDITIONAL_METADATA>...</ADDITIONAL_METADATA>
        while let rStart = text.range(of: "<ADDITIONAL_METADATA>"), let rEnd = text.range(of: "</ADDITIONAL_METADATA>") {
            if rStart.lowerBound < rEnd.upperBound {
                text.removeSubrange(rStart.lowerBound..<rEnd.upperBound)
            } else { break }
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isNoiseMessage(text: String, isUser: Bool) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }

        if isUser {
            // Filter internal task notifications and subagent messages
            if trimmed.hasPrefix("<task-notification") || trimmed.contains("<task-id>") { return true }
            if trimmed.hasPrefix("<agent-message") || trimmed.contains("Another Claude session sent a message:") { return true }
            if trimmed.contains("[Subagent hand-back]") { return true }
            // Filter system injections enclosed in brackets
            if trimmed.hasPrefix("[Earlier usage-limit") || trimmed.hasPrefix("[Usage limit reached") || trimmed.hasPrefix("[Request interrupted") { return true }
            // Filter system notices
            if trimmed.contains("<SYSTEM_MESSAGE>") || trimmed.contains("not actually sent by the user") { return true }
        }

        return false
    }

    private func parseClaudeMessages(lines: [Data]) -> [ConversationMessage] {
        var result: [ConversationMessage] = []
        for line in lines {
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let type = obj["type"] as? String
            else { continue }

            // Skip internal system meta events (harness injections, usage notes, subagents)
            if let isMeta = obj["isMeta"] as? Bool, isMeta { continue }

            let ts = (obj["timestamp"] as? String).flatMap(Parse.date)
            if type == "user" {
                var text = ""
                if let msg = obj["message"] as? [String: Any] {
                    if let s = msg["content"] as? String {
                        text = s
                    } else if let arr = msg["content"] as? [[String: Any]] {
                        text = arr.compactMap { $0["text"] as? String }.joined(separator: "\n")
                    }
                }
                text = cleanMessageText(text)
                if !isNoiseMessage(text: text, isUser: true) {
                    // Avoid consecutive identical messages
                    if result.last?.text != text || result.last?.role != "User" {
                        result.append(ConversationMessage(role: "User", text: text, timestamp: ts))
                    }
                }
            } else if type == "assistant" {
                var text = ""
                if let msg = obj["message"] as? [String: Any] {
                    if let s = msg["content"] as? String {
                        text = s
                    } else if let arr = msg["content"] as? [[String: Any]] {
                        text = arr.compactMap { $0["text"] as? String }.joined(separator: "\n")
                    }
                }
                text = cleanMessageText(text)
                if !isNoiseMessage(text: text, isUser: false) {
                    // Avoid consecutive identical messages (e.g. repeated rate limit errors)
                    if result.last?.text != text || result.last?.role != "Claude" {
                        result.append(ConversationMessage(role: "Claude", text: text, timestamp: ts))
                    }
                }
            }
        }
        return result
    }

    private func parseAntigravityMessages(lines: [Data]) -> [ConversationMessage] {
        var result: [ConversationMessage] = []
        for line in lines {
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let type = obj["type"] as? String
            else { continue }
            let ts = (obj["created_at"] as? String).flatMap(Parse.date)

            if type == "USER_INPUT", let raw = obj["content"] as? String {
                var clean = raw
                if clean.contains("<USER_REQUEST>") {
                    let parts = clean.components(separatedBy: "<USER_REQUEST>")
                    if parts.count > 1 {
                        clean = parts[1].components(separatedBy: "</USER_REQUEST>").first ?? clean
                    }
                }
                clean = cleanMessageText(clean)
                if !isNoiseMessage(text: clean, isUser: true) {
                    if result.last?.text != clean || result.last?.role != "User" {
                        result.append(ConversationMessage(role: "User", text: clean, timestamp: ts))
                    }
                }
            } else if type == "PLANNER_RESPONSE", let raw = obj["content"] as? String, !raw.isEmpty {
                let clean = cleanMessageText(raw)
                if !isNoiseMessage(text: clean, isUser: false) {
                    if result.last?.text != clean || result.last?.role != "Antigravity" {
                        result.append(ConversationMessage(role: "Antigravity", text: clean, timestamp: ts))
                    }
                }
            }
        }
        return result
    }

    private func parseCodexMessages(lines: [Data]) -> [ConversationMessage] {
        var result: [ConversationMessage] = []
        let responseMarker = Data(#""response_item""#.utf8)
        let eventMarker = Data(#""event_msg""#.utf8)

        for line in lines {
            guard line.range(of: responseMarker) != nil || line.range(of: eventMarker) != nil else { continue }
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let type = obj["type"] as? String,
                  let payload = obj["payload"] as? [String: Any]
            else { continue }
            let ts = (obj["timestamp"] as? String).flatMap(Parse.date)

            if type == "event_msg" {
                let pType = payload["type"] as? String
                if pType == "user_message", let raw = payload["message"] as? String {
                    let clean = cleanMessageText(raw)
                    if !isNoiseMessage(text: clean, isUser: true),
                       result.last?.text != clean || result.last?.role != "User" {
                        result.append(ConversationMessage(role: "User", text: clean, timestamp: ts))
                    }
                } else if pType == "agent_message", let raw = payload["message"] as? String {
                    let clean = cleanMessageText(raw)
                    if !isNoiseMessage(text: clean, isUser: false),
                       result.last?.text != clean || result.last?.role != "Codex" {
                        result.append(ConversationMessage(role: "Codex", text: clean, timestamp: ts))
                    }
                }
            } else if type == "response_item",
                      let role = payload["role"] as? String,
                      let parts = payload["content"] as? [[String: Any]] {
                let raw = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
                let clean = cleanMessageText(raw)
                if role == "user" {
                    // Skip injected environment / instructions blocks starting with XML tags.
                    if clean.hasPrefix("<") || isNoiseMessage(text: clean, isUser: true) { continue }
                    if result.last?.text != clean || result.last?.role != "User" {
                        result.append(ConversationMessage(role: "User", text: clean, timestamp: ts))
                    }
                } else if role == "assistant" {
                    if !isNoiseMessage(text: clean, isUser: false),
                       result.last?.text != clean || result.last?.role != "Codex" {
                        result.append(ConversationMessage(role: "Codex", text: clean, timestamp: ts))
                    }
                }
            }
        }
        return result
    }

    /// Loads the latest / most recent conversation messages (chronological order, tail of the conversation).
    public func loadPreviewMessages(session: ConversationSession, limit: Int = 40) -> [ConversationMessage] {
        if session.provider == .claude {
            let url = URL(fileURLWithPath: session.mainFilePath)
            let lines = readTrailingLines(url: url, maxBytes: 4 * 1024 * 1024)
            var parsed = parseClaudeMessages(lines: lines)
            if parsed.count < 8 {
                let largerLines = readTrailingLines(url: url, maxBytes: 16 * 1024 * 1024)
                if largerLines.count > lines.count {
                    parsed = parseClaudeMessages(lines: largerLines)
                }
            }
            return Array(parsed.suffix(limit))
        } else if session.provider == .codex {
            let url = URL(fileURLWithPath: session.mainFilePath)
            let lines = readTrailingLines(url: url, maxBytes: 4 * 1024 * 1024)
            var parsed = parseCodexMessages(lines: lines)
            if parsed.count < 8 {
                let largerLines = readTrailingLines(url: url, maxBytes: 16 * 1024 * 1024)
                if largerLines.count > lines.count {
                    parsed = parseCodexMessages(lines: largerLines)
                }
            }
            return Array(parsed.suffix(limit))
        } else if session.provider == .antigravity {
            if let brain = session.subagentDirPath {
                let tURL = URL(fileURLWithPath: brain).appendingPathComponent(".system_generated/logs/transcript.jsonl")
                let lines = readTrailingLines(url: tURL, maxBytes: 4 * 1024 * 1024)
                var parsed = parseAntigravityMessages(lines: lines)
                if parsed.count < 8 {
                    let largerLines = readTrailingLines(url: tURL, maxBytes: 16 * 1024 * 1024)
                    if largerLines.count > lines.count {
                        parsed = parseAntigravityMessages(lines: largerLines)
                    }
                }
                return Array(parsed.suffix(limit))
            }
        }

        return []
    }

    /// Loads all messages for full export to Markdown.
    public func loadAllMessagesForExport(session: ConversationSession) -> [ConversationMessage] {
        if session.provider == .claude {
            let url = URL(fileURLWithPath: session.mainFilePath)
            guard let data = try? Data(contentsOf: url) else { return [] }
            let lines = data.split(separator: UInt8(ascii: "\n")).map { Data($0) }
            return parseClaudeMessages(lines: lines)
        } else if session.provider == .codex {
            let url = URL(fileURLWithPath: session.mainFilePath)
            guard let data = try? Data(contentsOf: url) else { return [] }
            let lines = data.split(separator: UInt8(ascii: "\n")).map { Data($0) }
            return parseCodexMessages(lines: lines)
        } else if session.provider == .antigravity {
            if let brain = session.subagentDirPath {
                let tURL = URL(fileURLWithPath: brain).appendingPathComponent(".system_generated/logs/transcript.jsonl")
                guard let data = try? Data(contentsOf: tURL) else { return [] }
                let lines = data.split(separator: UInt8(ascii: "\n")).map { Data($0) }
                return parseAntigravityMessages(lines: lines)
            }
        }
        return []
    }

    // MARK: - Export to Markdown

    public func exportToMarkdown(session: ConversationSession, targetURL: URL) throws {
        let msgs = loadAllMessagesForExport(session: session)
        var md = L("""
        # 對話紀錄：\(session.projectName)
        - **服務商**：\(session.provider.displayName)
        - **對話 ID**：`\(session.id)`
        - **專案路徑**：`\(session.projectPath)`
        - **更新時間**：\(session.updatedAt.description)
        - **本地容量**：\(session.formattedSize)

        ---

        """, """
        # Chat: \(session.projectName)
        - **Service**: \(session.provider.displayName)
        - **Chat ID**: `\(session.id)`
        - **Project path**: `\(session.projectPath)`
        - **Updated**: \(session.updatedAt.description)
        - **Size on disk**: \(session.formattedSize)

        ---

        """)

        for m in msgs {
            let rolePrefix = "### \(m.role)"
            let tsStr = m.timestamp.map { " (\($0))" } ?? ""
            md += "\(rolePrefix)\(tsStr)\n\n\(m.text)\n\n---\n\n"
        }

        try md.write(to: targetURL, atomically: true, encoding: .utf8)
    }
}
