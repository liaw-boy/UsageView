import Foundation

/// Scans local CLI / IDE conversation logs on disk (100% offline, read-only) to compute Today and 30-Day
/// token counts and API-equivalent USD spend for Claude, Codex, and Antigravity.
public actor LocalUsageScanner {
    public static let shared = LocalUsageScanner()

    public struct Record: Codable, Sendable {
        public let timestamp: Date
        public let tokens: Int
        public let costUSD: Double
        public let dedupKey: String?
        public let isSidechain: Bool
        public let model: String?
        public let vendor: String?
        /// Folder name of the working directory the request came from (nil when the source doesn't say).
        public let project: String?
        /// What prompt caching saved versus paying the full input price; negative when a cache write was never reused.
        public let cacheSavedUSD: Double

        public init(
            timestamp: Date,
            tokens: Int,
            costUSD: Double,
            dedupKey: String? = nil,
            isSidechain: Bool = false,
            model: String? = nil,
            vendor: String? = nil,
            project: String? = nil,
            cacheSavedUSD: Double = 0
        ) {
            self.timestamp = timestamp
            self.tokens = tokens
            self.costUSD = costUSD
            self.dedupKey = dedupKey
            self.isSidechain = isSidechain
            self.model = model
            self.vendor = vendor
            self.project = project
            self.cacheSavedUSD = cacheSavedUSD
        }

        public enum CodingKeys: String, CodingKey {
            case timestamp, tokens, costUSD, dedupKey, isSidechain, model, vendor, project, cacheSavedUSD
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.timestamp = try c.decode(Date.self, forKey: .timestamp)
            self.tokens = try c.decode(Int.self, forKey: .tokens)
            self.costUSD = try c.decode(Double.self, forKey: .costUSD)
            self.dedupKey = try c.decodeIfPresent(String.self, forKey: .dedupKey)
            self.isSidechain = try c.decodeIfPresent(Bool.self, forKey: .isSidechain) ?? false
            self.model = try c.decodeIfPresent(String.self, forKey: .model)
            self.vendor = try c.decodeIfPresent(String.self, forKey: .vendor)
            self.project = try c.decodeIfPresent(String.self, forKey: .project)
            self.cacheSavedUSD = try c.decodeIfPresent(Double.self, forKey: .cacheSavedUSD) ?? 0
        }
    }

    private struct CachedFile: Codable, Sendable {
        let mtime: Date
        let size: Int64
        let records: [Record]
        /// Bytes covered by `records`, for logs that can resume from there; nil in caches written before v0.13.2.
        var parsedBytes: Int?
    }

    private var fileCache: [String: CachedFile] = [:]
    private var loadedDiskCache = false
    private let diskCacheURL: URL
    /// The files and day each summary was made from: the 30-second check reuses it until one of them changes.
    /// No stamp: a file could not be read, so the next check tries again.
    private var lastScan: [ProviderID: (stamp: Int?, summary: LocalSpendSummary?)] = [:]
    private var lastCost: [ProviderID: (at: Date, seconds: TimeInterval)] = [:]
    private var lastSave: Date?
    private var needsSave = false
    private var readFailed = false
    private let geminiRoot: URL

    /// `cacheURL` and `geminiRoot` are for tests.
    public init(cacheURL: URL? = nil, geminiRoot: URL? = nil) {
        self.geminiRoot = geminiRoot ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini")
        diskCacheURL = cacheURL ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QuotaBar/local-spend-cache-v7.json")
    }

    private func ensureDiskCacheLoaded(now: Date) {
        guard !loadedDiskCache else { return }
        loadedDiskCache = true
        // Our own superseded caches (records hold their cost and tokens, so a price or parser change needs a new cache).
        let cacheDir = diskCacheURL.deletingLastPathComponent()
        for v in 1...6 {
            try? FileManager.default.removeItem(at: cacheDir.appendingPathComponent("local-spend-cache-v\(v).json"))
        }
        if let data = try? Data(contentsOf: diskCacheURL),
           let decoded = try? JSONDecoder().decode([String: CachedFile].self, from: data) {
            fileCache = decoded
            lastSave = now
        }
    }

    /// Writes every record of the last 30 days, so not for each new log. A quit in between only costs re-reading those logs.
    private func saveDiskCacheIfDue(now: Date) {
        guard needsSave else { return }
        if let lastSave, abs(now.timeIntervalSince(lastSave)) < 15 * 60 { return }
        lastSave = now // also when the write fails: try again in 15 minutes, not on every check
        fileCache = fileCache.filter { $0.value.mtime >= now.addingTimeInterval(-31 * 86_400) } // older files are never looked up again
        do {
            try FileManager.default.createDirectory(at: diskCacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(fileCache).write(to: diskCacheURL, options: .atomic)
            needsSave = false
        } catch {
            debugLog("usage cache not saved: \(error.localizedDescription)")
        }
    }

    /// While a CLI is working its log changes before every 30-second check, and a month of records takes a while to add up:
    /// spend at most about half a percent of the time on that, and never show numbers older than 5 minutes.
    static func isTooSoon(lastAt: Date, seconds: TimeInterval, now: Date) -> Bool {
        abs(now.timeIntervalSince(lastAt)) < min(seconds * 200, 5 * 60)
    }

    /// `automatic`: a timer asked, so the previous summary will do if another scan would cost too much.
    /// `saved`: what is on screen, kept when nothing can be read; nil as an answer means there is no usage.
    public func scan(provider: ProviderID, now: Date = Date(), automatic: Bool = false, saved: LocalSpendSummary? = nil) -> LocalSpendSummary? {
        if automatic, let last = lastCost[provider], let summary = lastScan[provider]?.summary,
           Calendar.current.isDate(last.at, inSameDayAs: now), Self.isTooSoon(lastAt: last.at, seconds: last.seconds, now: now) { return summary.carriedOver(to: now) }
        let start = ContinuousClock.now
        var databaseBusy = false
        // That time went by waiting, not working: it must not postpone the next try.
        defer { lastCost[provider] = (now, databaseBusy ? 0 : (ContinuousClock.now - start) / .seconds(1)) }
        ensureDiskCacheLoaded(now: now)
        defer { saveDiskCacheIfDue(now: now) }
        guard let since = Calendar.current.date(byAdding: .day, value: -29, to: Calendar.current.startOfDay(for: now))
        else { return nil }

        let files = switch provider {
        case .claude: claudeFiles(since: since)
        case .codex: codexFiles(since: since)
        case .antigravity: antigravityFiles(since: since)
        case .opencode: [URL(fileURLWithPath: OpenCodeDatabase.defaultPath())]
        }
        let stamp = Self.stamp(files, since: since)
        if let last = lastScan[provider], last.stamp == stamp { return last.summary }

        readFailed = false
        let records: [Record]
        switch provider {
        case .claude:
            records = scanClaude(files)
        case .codex:
            records = files.flatMap { cachedRecords(for: $0) { data, _, _ in (Self.parseCodexJSONL(data), nil) } }
        case .antigravity:
            records = files.flatMap(cachedAntigravityRecords)
        case .opencode:
            var rows: [OpenCodeUsageRecord] = []
            do {
                rows = try OpenCodeDatabase.read(since: since)
            } catch {
                // Busy or damaged: keep the last numbers and try again on a later check. No database at all: no usage.
                if OpenCodeDatabase.exists() {
                    databaseBusy = error == .busy
                    let kept = (lastScan[provider]?.summary ?? saved)?.carriedOver(to: now)
                    lastScan[provider] = (nil, kept)
                    return kept
                }
            }
            records = rows.map {
                Record(timestamp: $0.timestamp, tokens: $0.tokens, costUSD: $0.costUSD, model: $0.modelID,
                       vendor: $0.providerID.isEmpty ? nil : $0.providerID, project: Self.projectName($0.directory))
            }
        }
        var summary = Self.summarize(records, provider: provider, now: now)
        if readFailed, summary == nil { summary = (lastScan[provider]?.summary ?? saved)?.carriedOver(to: now) }
        lastScan[provider] = (readFailed ? nil : stamp, summary)
        return summary
    }

    /// Changes when a file is added, removed or written (SQLite may write only its `-wal` file), or when the day changes.
    private static func stamp(_ files: [URL], since: Date) -> Int {
        var hasher = Hasher()
        hasher.combine(since)
        for path in files.flatMap({ $0.pathExtension == "db" ? [$0.path, $0.path + "-wal"] : [$0.path] }) {
            let attrs = try? FileManager.default.attributesOfItem(atPath: path)
            hasher.combine(path)
            hasher.combine(attrs?[.modificationDate] as? Date)
            hasher.combine((attrs?[.size] as? NSNumber)?.int64Value)
        }
        return hasher.finalize()
    }

    /// Pure aggregation of raw records into the Today / 7D / 30D summary (plus heatmap, sub-agent share and projects).
    public static func summarize(_ records: [Record], provider: ProviderID, now: Date = Date(),
                                 calendar cal: Calendar = .current) -> LocalSpendSummary? {
        let startOfToday = cal.startOfDay(for: now)
        guard let startOfWeek = cal.date(byAdding: .day, value: -6, to: startOfToday),
              let since = cal.date(byAdding: .day, value: -29, to: startOfToday) else { return nil }
        guard !records.isEmpty else { return nil }

        var todayCost = 0.0
        var todayTok = 0
        var weekCost = 0.0
        var weekTok = 0
        var monthCost = 0.0
        var monthTok = 0

        struct ModelAcc {
            var name = ""
            var vendor: String?
            var todayCost: Double = 0
            var todayTok: Int = 0
            var weekCost: Double = 0
            var weekTok: Int = 0
            var monthCost: Double = 0
            var monthTok: Int = 0
        }

        var modelAcc: [String: ModelAcc] = [:]
        var dailyAcc: [String: (tok: Int, cost: Double)] = [:]
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX") // Gregorian years, whatever calendar the system uses
        dateFormatter.dateFormat = "yyyy-MM-dd"
        dateFormatter.timeZone = cal.timeZone
        var hourly = [Int](repeating: 0, count: 7 * 24)
        var hourlyReq = [Int](repeating: 0, count: 7 * 24)
        let gridStart = cal.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday
        var sidechain = 0
        var cacheSaved = 0.0
        var projectAcc: [String: (week: Double, cost: Double, tok: Int)] = [:]
        // Neighbouring records mostly share a day and a model; formatting either per record dominated the scan.
        var day = DateInterval(start: .distantPast, duration: 0)
        var dayStr = ""
        var modelNames: [String?: String] = [:]

        for r in records where r.timestamp >= since && (0..<Parse.maxTokens).contains(r.tokens) && r.costUSD.isFinite {
            if r.timestamp < day.start || r.timestamp >= day.end {
                day = cal.dateInterval(of: .day, for: r.timestamp) ?? DateInterval(start: r.timestamp, duration: 0)
                dayStr = dateFormatter.string(from: r.timestamp)
            }
            if r.timestamp >= gridStart, r.timestamp <= now,
               let d = cal.dateComponents([.day], from: gridStart, to: day.start).day, (0..<7).contains(d) {
                let i = d * 24 + cal.component(.hour, from: r.timestamp)
                hourly[i] += r.tokens
                hourlyReq[i] += 1
            }
            if r.isSidechain { sidechain += r.tokens }
            if let name = r.project, !name.isEmpty {
                var p = projectAcc[name] ?? (0, 0, 0)
                p.cost += r.costUSD
                p.tok += r.tokens
                if r.timestamp >= startOfWeek { p.week += r.costUSD }
                projectAcc[name] = p
            }
            cacheSaved += r.cacheSavedUSD
            monthCost += r.costUSD
            monthTok += r.tokens

            let mName = modelNames[r.model] ?? Self.cleanModelName(r.model, provider: provider)
            modelNames[r.model] = mName
            let accKey = (r.vendor ?? "") + "\u{1F}" + mName
            var acc = modelAcc[accKey] ?? ModelAcc(name: mName, vendor: r.vendor)
            acc.monthCost += r.costUSD
            acc.monthTok += r.tokens

            var d = dailyAcc[dayStr] ?? (0, 0.0)
            d.tok += r.tokens
            d.cost += r.costUSD
            dailyAcc[dayStr] = d

            if r.timestamp >= startOfWeek {
                weekCost += r.costUSD
                weekTok += r.tokens
                acc.weekCost += r.costUSD
                acc.weekTok += r.tokens
            }
            if r.timestamp >= startOfToday {
                todayCost += r.costUSD
                todayTok += r.tokens
                acc.todayCost += r.costUSD
                acc.todayTok += r.tokens
            }
            modelAcc[accKey] = acc
        }

        let modelList = modelAcc.values.map { v in
            ModelSpendBreakdown(
                model: v.name,
                vendor: v.vendor,
                todayCostUSD: v.todayCost,
                todayTokens: v.todayTok,
                weekCostUSD: v.weekCost,
                weekTokens: v.weekTok,
                monthCostUSD: v.monthCost,
                monthTokens: v.monthTok
            )
        }.sorted { ($0.monthCostUSD, $0.monthTokens) > ($1.monthCostUSD, $1.monthTokens) }

        let historyList = dailyAcc.map { dateStr, val in
            DailyUsageItem(date: dateStr, tokens: val.tok, costUSD: val.cost)
        }.sorted { $0.date > $1.date }

        let summary = LocalSpendSummary(
            todayCostUSD: todayCost,
            todayTokens: todayTok,
            weekCostUSD: weekCost,
            weekTokens: weekTok,
            monthCostUSD: monthCost,
            monthTokens: monthTok,
            models: modelList,
            dailyHistory: historyList,
            hourlyTokens: hourly,
            hourlyRequests: hourlyReq,
            hourlyAnchorDay: dateFormatter.string(from: startOfToday),
            sidechainTokens: sidechain,
            projects: projectAcc.map { ProjectSpend(name: $0.key, weekCostUSD: $0.value.week,
                                                    monthCostUSD: $0.value.cost, monthTokens: $0.value.tok) }
                .sorted { ($0.monthCostUSD, $0.monthTokens) > ($1.monthCostUSD, $1.monthTokens) },
            cacheSavedUSD: cacheSaved
        )
        return summary.hasAnyUsage ? summary : nil
    }

    public static func cleanModelName(_ raw: String?, provider: ProviderID) -> String {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            switch provider {
            case .antigravity: return "Gemini Pro"
            case .claude: return "Claude Sonnet"
            case .codex: return "Codex"
            case .opencode: return "OpenCode"
            }
        }
        let l = normalizedModelID(raw)
        if l.contains("gemini-4-neon") || l.contains("gemini 4 neon") { return "Gemini 4 Neon" }
        if l.contains("gemini-4-carbon") || l.contains("gemini 4 carbon") { return "Gemini 4 Carbon" }
        if l.contains("gemini-4-argon") || l.contains("gemini 4 argon") { return "Gemini 4 Argon" }
        if l.contains("gemini-4-hydrogen") || l.contains("gemini 4 hydrogen") { return "Gemini 4 Hydrogen" }
        if l.contains("gemini-4-helium") || l.contains("gemini-helium") { return "Gemini 4 Helium" }
        if l.contains("gemini-3.8-flash") || l.contains("gemini 3.8 flash") { return "Gemini 3.8 Flash" }
        if l.contains("gemini-3.1-pro") || l.contains("gemini-3-pro") { return "Gemini 3.1 Pro" }
        if l.contains("gemini-2.5-pro") { return "Gemini 2.5 Pro" }
        if l.contains("gemini-2.5-flash") { return "Gemini 2.5 Flash" }
        if l.hasPrefix("gemini-"), l.contains("-flash"), let v = l.split(separator: "-").dropFirst().first, Double(v) != nil {
            return "Gemini \(v) Flash" + (l.contains("flash-lite") ? "-Lite" : "")
        }
        // Other vendors have "flash" and "mini" models too.
        let isGemini = provider == .antigravity || l.contains("gemini")
        if isGemini, l.contains("flash") { return "Gemini Flash" }
        if isGemini, l.contains("argon") { return "Gemini Argon" }
        if l.contains("gemini") { return "Gemini Pro" }
        if let claude = ClaudeModel(l) { return claude.displayName }
        if l.hasPrefix("gpt-4o") { return "GPT-4o" }
        if l.hasPrefix("gpt-") {
            // "gpt-5.3-codex" → "GPT-5.3 Codex"; dates and effort suffixes are dropped.
            let parts = l.split(separator: "-")
            let variants = ["codex", "mini", "nano", "pro", "astra", "sol", "terra", "luna"]
            let named = parts.dropFirst(2).filter { variants.contains(String($0)) }.map(\.capitalized)
            if parts.count > 1 { return (["GPT-\(parts[1])"] + named).joined(separator: " ") }
        }
        if l.contains("mini"), provider == .codex || l.contains("codex") { return "Codex Mini" }
        return raw
    }

    /// "openai/GPT-5.4 Mini" → "gpt-5.4-mini": lowercased, without a vendor prefix, dashes for spaces.
    static func normalizedModelID(_ raw: String) -> String {
        (raw.split(separator: "/").last.map(String.init) ?? raw).lowercased().replacingOccurrences(of: " ", with: "-")
    }

    // MARK: - 1. Claude (`~/.claude/projects/**/*.jsonl`)

    private func claudeFiles(since: Date) -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var roots: [URL] = []
        if let envDir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !envDir.isEmpty {
            roots.append(URL(fileURLWithPath: (envDir as NSString).expandingTildeInPath).appendingPathComponent("projects"))
        } else {
            roots.append(home.appendingPathComponent(".claude/projects"))
            roots.append(home.appendingPathComponent(".config/claude/projects"))
        }

        return discoverFiles(under: roots, ext: "jsonl", modifiedSince: since)
    }

    private func scanClaude(_ files: [URL]) -> [Record] {
        var raw: [Record] = []
        for file in files {
            raw.append(contentsOf: cachedRecords(for: file, parser: Self.resumeClaudeJSONL))
        }
        // Deduplicate by (message.id, requestId) keeping highest token count / non-sidechain
        var byKey: [String: Int] = [:]
        var deduped: [Record] = []
        for r in raw {
            guard let key = r.dedupKey else {
                deduped.append(r)
                continue
            }
            if let idx = byKey[key] {
                let existing = deduped[idx]
                if (!r.isSidechain && existing.isSidechain) || r.tokens > existing.tokens {
                    deduped[idx] = r
                }
            } else {
                byKey[key] = deduped.count
                deduped.append(r)
            }
        }
        return deduped
    }

    /// Claude logs are append-only and each line stands alone, so a grown file only needs its new lines parsed.
    /// Stops at the last newline: a half-written final line is picked up once it is complete.
    /// shortcut: a file rewritten in place to the same or larger size keeps old records, compare a content hash if Claude Code ever does that.
    static func resumeClaudeJSONL(_ data: Data, previous: [Record], parsedBytes: Int?) -> (records: [Record], parsedBytes: Int?) {
        let newline = UInt8(ascii: "\n")
        var start = 0
        var records: [Record] = []
        if let done = parsedBytes, done > 0, done <= data.count, data[data.startIndex + done - 1] == newline {
            start = done
            records = previous
        }
        guard let end = data[(data.startIndex + start)...].lastIndex(of: newline).map({ $0 + 1 }) else { return (records, start) }
        records += parseClaudeJSONL(data[(data.startIndex + start)..<end])
        return (records, end - data.startIndex)
    }

    static func parseClaudeJSONL(_ data: Data) -> [Record] {
        let usageMarker = Data(#""usage":{"#.utf8)
        let assistantMarker = Data(#""type":"assistant""#.utf8)
        var out: [Record] = []
        var cursor = data.startIndex

        // Single-pass search for `"usage":{` across memory-mapped file buffer:
        // skips multi-megabyte base64/tool-output lines without splitting the entire file!
        while let usageRange = data.range(of: usageMarker, in: cursor..<data.endIndex) {
            cursor = usageRange.upperBound

            // Find the start and end of the enclosing line (bounded lookback/lookahead)
            let lineStart = data[..<usageRange.lowerBound].lastIndex(of: UInt8(ascii: "\n")).map { data.index(after: $0) }
                ?? data.startIndex
            let lineEnd = data[usageRange.upperBound...].firstIndex(of: UInt8(ascii: "\n")) ?? data.endIndex

            // Header window (first 1KB of line) + tail window (from 512B before `"usage":{` to end of line)
            let headerEnd = min(lineEnd, lineStart + 1024)
            let headerSlice = data[lineStart..<headerEnd]
            let tailStart = max(lineStart, usageRange.lowerBound - 512)
            let tailSlice = data[tailStart..<lineEnd]

            guard headerSlice.range(of: assistantMarker) != nil || tailSlice.range(of: assistantMarker) != nil else {
                continue
            }

            let objStart = data.index(usageRange.lowerBound, offsetBy: 8) // points to `{`
            guard let usageSlice = extractBalancedJSONObject(in: data[objStart..<lineEnd], from: objStart),
                  let usage = (try? JSONSerialization.jsonObject(with: Data(usageSlice))) as? [String: Any],
                  let input = usage["input_tokens"] as? NSNumber, let inTok = Parse.tokens(input),
                  let output = usage["output_tokens"] as? NSNumber, let outTok = Parse.tokens(output)
            else { continue }

            let cacheCreateObj = usage["cache_creation"] as? [String: Any]
            guard let cacheWrite5m = Parse.tokens(cacheCreateObj?["ephemeral_5m_input_tokens"] as? NSNumber
                      ?? usage["cache_creation_input_tokens"]),
                  let cacheWrite1h = Parse.tokens(cacheCreateObj?["ephemeral_1h_input_tokens"]),
                  let cacheRead = Parse.tokens(usage["cache_read_input_tokens"])
            else { continue }
            let totalTokens = inTok + cacheWrite5m + cacheWrite1h + cacheRead + outTok
            guard totalTokens > 0 else { continue }

            guard let tsRaw = extractJSONStringValue(key: #""timestamp":""#, in: headerSlice)
                ?? extractJSONStringValue(key: #""timestamp":""#, in: tailSlice),
                  let ts = Parse.date(tsRaw)
            else { continue }

            let model = extractJSONStringValue(key: #""model":""#, in: tailSlice)
                ?? extractJSONStringValue(key: #""model":""#, in: headerSlice)
                ?? "claude-sonnet-4-6"
            if model == "<synthetic>" { continue }
            let isFast = (usage["speed"] as? String) == "fast"

            let cost = ModelRateTable.estimateClaudeCost(
                model: model,
                input: inTok,
                cacheWrite5m: cacheWrite5m,
                cacheWrite1h: cacheWrite1h,
                cacheRead: cacheRead,
                output: outTok,
                isFast: isFast
            )
            let uncached = ModelRateTable.estimateClaudeCost(
                model: model, input: inTok + cacheWrite5m + cacheWrite1h + cacheRead,
                cacheWrite5m: 0, cacheWrite1h: 0, cacheRead: 0, output: outTok, isFast: isFast
            )

            let msgID = (extractJSONStringValue(key: #""id":"msg_"#, in: tailSlice)
                ?? extractJSONStringValue(key: #""id":"msg_"#, in: headerSlice)).map { "msg_" + $0 }
            let reqID = extractJSONStringValue(key: #""requestId":""#, in: headerSlice)
                ?? extractJSONStringValue(key: #""requestId":""#, in: tailSlice)
            let key = msgID.map { "\($0)|\(reqID ?? "")" }
            let sidechain = headerSlice.range(of: Data(#""isSidechain":true"#.utf8)) != nil
            let cwd = extractJSONStringValue(key: #""cwd":""#, in: headerSlice, maxLength: 1024)
                ?? extractJSONStringValue(key: #""cwd":""#, in: tailSlice, maxLength: 1024)
            out.append(Record(timestamp: ts, tokens: totalTokens, costUSD: cost, dedupKey: key, isSidechain: sidechain,
                              model: model, project: projectName(cwd), cacheSavedUSD: uncached - cost))
        }
        return out
    }

    private static func extractBalancedJSONObject(in slice: Data.SubSequence, from braceStart: Data.Index) -> Data.SubSequence? {
        var depth = 0
        var inString = false
        var escaped = false
        var idx = braceStart
        let maxEnd = min(slice.endIndex, braceStart + 65_536) // server tools add one `iterations` entry per step
        while idx < maxEnd {
            let b = slice[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if b == UInt8(ascii: "\\") {
                    escaped = true
                } else if b == UInt8(ascii: "\"") {
                    inString = false
                }
            } else {
                if b == UInt8(ascii: "\"") {
                    inString = true
                } else if b == UInt8(ascii: "{") {
                    depth += 1
                } else if b == UInt8(ascii: "}") {
                    depth -= 1
                    if depth == 0 {
                        return slice[braceStart...idx]
                    }
                }
            }
            idx = slice.index(after: idx)
        }
        return nil
    }

    /// Last path component of a working directory; JSON-escaped slashes (`\/`) are tolerated.
    static func projectName(_ path: String?) -> String? {
        guard let path = path?.replacingOccurrences(of: "\\/", with: "/"), path.hasPrefix("/") else { return nil }
        let name = (path as NSString).lastPathComponent
        return name.isEmpty || name == "/" ? nil : name
    }

    private static func extractJSONStringValue(key: String, in slice: Data.SubSequence, maxLength: Int = 128) -> String? {
        let pattern = Data(key.utf8)
        guard let found = slice.range(of: pattern) else { return nil }
        let start = found.upperBound
        let limit = min(slice.endIndex, start + maxLength)
        var end = start
        while end < limit && slice[end] != UInt8(ascii: "\"") {
            end = slice.index(after: end)
        }
        guard end < limit else { return nil }
        return String(decoding: slice[start..<end], as: UTF8.self)
    }

    // MARK: - 2. Codex (`~/.codex/sessions/**/*.jsonl`)

    private func codexFiles(since: Date) -> [URL] {
        let homePath = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? "~/.codex"
        let base = URL(fileURLWithPath: (homePath as NSString).expandingTildeInPath)
        let roots = [
            base.appendingPathComponent("sessions"),
            base.appendingPathComponent("archived_sessions"),
        ]
        return discoverFiles(under: roots, ext: "jsonl", modifiedSince: since)
    }

    static func parseCodexJSONL(_ data: Data) -> [Record] {
        var out: [Record] = []
        var currentModel = "gpt-5.3-codex"
        var currentProject: String?
        var previous = [0, 0, 0, 0]
        var hasPrevTotal = false
        /// Input, cached input, output and reasoning output; nil when one of them can't be real.
        func counts(_ usage: [String: Any], missing: [Int] = [0, 0, 0, 0]) -> [Int]? {
            let keys = ["input_tokens", "cached_input_tokens", "output_tokens", "reasoning_output_tokens"]
            let all = zip(keys, missing).compactMap { Parse.tokens(usage[$0], missing: $1) }
            return all.count == keys.count ? all : nil
        }

        let sessionMetaMarker = Data(#""session_meta""#.utf8)
        let turnContextMarker = Data(#""turn_context""#.utf8)
        let tokenCountMarker = Data(#""token_count""#.utf8)

        for line in data.split(separator: UInt8(ascii: "\n")) {
            // Fast-path byte filter: skip huge tool outputs / world_state lines without JSON decoding.
            guard line.range(of: tokenCountMarker) != nil
                || line.range(of: turnContextMarker) != nil
                || line.range(of: sessionMetaMarker) != nil
            else { continue }

            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let type = obj["type"] as? String
            else { continue }
            let payload = obj["payload"] as? [String: Any]
            if type == "session_meta" || type == "turn_context", let p = projectName(payload?["cwd"] as? String) {
                currentProject = p
            }

            if type == "turn_context", let m = (payload?["model"] ?? payload?["model_name"]) as? String, !m.isEmpty {
                currentModel = m
                continue
            }
            guard type == "event_msg",
                  payload?["type"] as? String == "token_count",
                  let tsRaw = obj["timestamp"] as? String,
                  let ts = Parse.date(tsRaw)
            else { continue }

            let info = payload?["info"] as? [String: Any]
            let used: [Int]
            let total = info?["total_token_usage"] as? [String: Any]
            if let last = info?["last_token_usage"] as? [String: Any] {
                if let total {
                    guard let sum = counts(total, missing: previous) else { continue }
                    // Codex emits duplicate token_count events with identical cumulative totals; skip repeats.
                    if hasPrevTotal && sum == previous { continue }
                    previous = sum
                    hasPrevTotal = true
                }
                guard let counted = counts(last) else { continue }
                used = counted
            } else if let total, let sum = counts(total) {
                used = zip(sum, previous).map { max(0, $0 - $1) }
                previous = sum
                hasPrevTotal = true
            } else {
                continue
            }
            let inTok = used[0], cachedTok = used[1], outTok = used[2], reasonTok = used[3]

            // In OpenAI / Codex responses, `output_tokens` already includes `reasoning_output_tokens`
            // (`input_tokens + output_tokens == total_tokens`); only fall back to `reasonTok` if `outTok` is 0.
            let effectiveOut = outTok > 0 ? outTok : reasonTok
            let tokens = inTok + effectiveOut
            guard tokens > 0 else { continue }
            let model = (payload?["model"] as? String) ?? (info?["model"] as? String) ?? currentModel
            let cost = ModelRateTable.estimateCodexCost(
                model: model,
                input: max(0, inTok - cachedTok),
                cached: min(cachedTok, inTok),
                output: effectiveOut
            )
            let uncached = ModelRateTable.estimateCodexCost(model: model, input: inTok, cached: 0, output: effectiveOut)
            out.append(Record(timestamp: ts, tokens: tokens, costUSD: cost, dedupKey: nil, isSidechain: false, model: model,
                              project: currentProject, cacheSavedUSD: uncached - cost))
        }
        return out
    }

    // MARK: - 3. Antigravity (`~/.gemini/antigravity*/conversations/*.db`)

    private func antigravityFiles(since: Date) -> [URL] {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: geminiRoot.path) else { return [] }
        let convDirs = entries
            .filter { $0.hasPrefix("antigravity") && !$0.lowercased().contains("backup") }
            .sorted()
            .map { geminiRoot.appendingPathComponent($0).appendingPathComponent("conversations") }

        var dbFiles: [URL] = []
        var seenCanonical = Set<String>()
        for dir in convDirs {
            for file in discoverFiles(under: [dir], ext: "db", modifiedSince: since) {
                let canon = file.resolvingSymlinksInPath().path
                if seenCanonical.insert(canon).inserted {
                    dbFiles.append(file)
                }
            }
        }
        return dbFiles
    }

    private func cachedAntigravityRecords(for dbURL: URL) -> [Record] {
        let path = dbURL.path
        let attrs = (try? FileManager.default.attributesOfItem(atPath: path)) ?? [:]
        let walAttrs = (try? FileManager.default.attributesOfItem(atPath: path + "-wal")) ?? [:]
        let mtime = max(
            (attrs[.modificationDate] as? Date) ?? .distantPast,
            (walAttrs[.modificationDate] as? Date) ?? .distantPast
        )
        let size = ((attrs[.size] as? NSNumber)?.int64Value ?? 0) + ((walAttrs[.size] as? NSNumber)?.int64Value ?? 0)

        if let cached = fileCache[path], cached.mtime == mtime, cached.size == size {
            return cached.records
        }
        guard let parsed = Self.parseAntigravityDB(path: path) else {
            readFailed = true
            return fileCache[path]?.records ?? []
        }
        fileCache[path] = CachedFile(mtime: mtime, size: size, records: parsed)
        needsSave = true
        return parsed
    }

    /// nil when the database can't be read; empty when it holds no usage.
    private static func parseAntigravityDB(path: String) -> [Record]? {
        return autoreleasepool {
            guard let columns = runSQLite(path: path, sql: """
                SELECT (SELECT count(*) FROM pragma_table_info('gen_metadata') WHERE name IN ('idx', 'data')),
                       (SELECT count(*) FROM pragma_table_info('steps') WHERE name IN ('idx', 'metadata'));
                """)?.split(separator: "|"), columns.count == 2 else { return nil }
            guard columns[0] == "2" else { return [] } // a new or different database, not a failure
            let stepCol = columns[1] == "2"
                ? " || '|' || COALESCE((SELECT CASE WHEN length(metadata) <= 32768 THEN hex(metadata) ELSE '' END FROM steps WHERE idx = g.idx), '')"
                : ""
            let sql = """
            SELECT CASE WHEN length(g.data) <= 65536 THEN hex(g.data) ELSE '' END\(stepCol)
            FROM gen_metadata g WHERE g.data IS NOT NULL ORDER BY g.idx;
            """
            guard let rawText = runSQLite(path: path, sql: sql) else { return nil }

            var out: [Record] = []
            for line in rawText.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "|", omittingEmptySubsequences: false)
                guard let hexSub = parts.first, !hexSub.isEmpty,
                      let blob = ProtoDecode.bytes(fromHex: String(hexSub))
                else { continue }
                let stepBlob: [UInt8]? = (parts.count > 1 && !parts[1].isEmpty)
                    ? ProtoDecode.bytes(fromHex: String(parts[1]))
                    : nil
                guard let ev = ProtoDecode.decodeGeneration(blob: blob, stepBlob: stepBlob) else { continue }
                let total = ev.inputTokens + ev.cacheReadTokens + ev.outputTokens
                guard total > 0 else { continue }
                let model = ev.modelID ?? ev.label ?? "gemini-3.1-pro"
                let timestamp = Date(timeIntervalSince1970: TimeInterval(ev.timestampSeconds))
                let cost = ModelRateTable.estimateAntigravityCost(
                    model: model, input: ev.inputTokens, cacheRead: ev.cacheReadTokens, output: ev.outputTokens, at: timestamp)
                let uncached = ModelRateTable.estimateAntigravityCost(
                    model: model, input: ev.inputTokens + ev.cacheReadTokens, cacheRead: 0, output: ev.outputTokens, at: timestamp)
                out.append(Record(
                    timestamp: timestamp,
                    tokens: total,
                    costUSD: cost,
                    dedupKey: nil,
                    isSidechain: false,
                    model: model,
                    cacheSavedUSD: uncached - cost
                ))
            }
            return out
        }
    }

    /// nil when the query failed; an empty answer is "".
    private static func runSQLite(path: String, sql: String) -> String? {
        // A WAL-mode DB with no -shm file cannot be opened with plain -readonly (idle CLI sessions),
        // so fall back to a read-only immutable snapshot, which needs no side files.
        if let out = execSQLite(target: path, sql: sql) { return out }
        return OpenCodeDatabase.immutableURI(path).flatMap { execSQLite(target: $0, sql: sql) }
    }

    private static func execSQLite(target: String, sql: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        p.arguments = ["-readonly", "-batch", "-noheader", target, sql]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - File Discovery & Cache

    /// `parser` gets the file plus what the previous parse produced, and returns how far it read (nil: always reparse).
    private func cachedRecords(for url: URL, parser: (Data, [Record], Int?) -> (records: [Record], parsedBytes: Int?)) -> [Record] {
        let path = url.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return [] }
        let mtime = (attrs[.modificationDate] as? Date) ?? .distantPast
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let cached = fileCache[path]
        if let cached, cached.mtime == mtime, cached.size == size {
            return cached.records
        }
        guard size > 0, size <= 1_000_000_000 else { return [] }
        let parsed: (records: [Record], parsedBytes: Int?)? = autoreleasepool {
            guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
            return parser(data, cached?.records ?? [], cached?.parsedBytes)
        }
        guard let result = parsed else {
            readFailed = true
            return cached?.records ?? []
        }
        fileCache[path] = CachedFile(mtime: mtime, size: size, records: result.records, parsedBytes: result.parsedBytes)
        needsSave = true
        return result.records
    }

    private func discoverFiles(under roots: [URL], ext: String, modifiedSince since: Date) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        for root in roots {
            let resolved = root.resolvingSymlinksInPath()
            guard let enumerator = fm.enumerator(
                at: resolved,
                includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let fileURL as URL in enumerator where fileURL.pathExtension == ext {
                if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                   vals.isRegularFile == true {
                    // For .db files, also check the -wal modification time
                    var mtime = vals.contentModificationDate ?? .distantPast
                    if ext == "db",
                       let walAttrs = try? fm.attributesOfItem(atPath: fileURL.path + "-wal"),
                       let walMtime = walAttrs[.modificationDate] as? Date {
                        mtime = max(mtime, walMtime)
                    }
                    if mtime >= since {
                        found.append(fileURL)
                    }
                }
            }
        }
        return found.sorted { $0.path < $1.path }
    }
}

/// Family and version read from a Claude model ID ("claude-opus-5-6", "claude-3-7-sonnet-20250219", "claude-opus-4-20250514").
struct ClaudeModel {
    let family: String
    /// Nil when the ID names no version (e.g. the alias "sonnet").
    let version: Double?
    private let familyFirst: Bool

    init?(_ id: String) {
        let parts = id.lowercased().split { !$0.isLetter && !$0.isNumber }
        guard let at = parts.firstIndex(where: { ["opus", "sonnet", "haiku", "fable", "mythos"].contains($0) }) else { return nil }
        // Longer numbers are release dates, not versions.
        func leadingNumbers(_ s: ArraySlice<Substring>) -> [Substring] {
            Array(s.prefix { $0.count <= 2 && Int($0) != nil }.prefix(2))
        }
        let after = leadingNumbers(parts[(at + 1)...])
        let numbers = after.isEmpty ? leadingNumbers(parts[..<at].drop { Int($0) == nil }) : after
        family = String(parts[at])
        familyFirst = !after.isEmpty
        version = numbers.isEmpty ? nil : Double(numbers.joined(separator: "."))
    }

    var displayName: String {
        guard let version else { return "Claude \(family.capitalized)" }
        let v = version == version.rounded() ? String(Int(version)) : String(version)
        return familyFirst ? "Claude \(family.capitalized) \(v)" : "Claude \(v) \(family.capitalized)"
    }
}

// MARK: - Official API Model Pricing Table (USD per 1M tokens, checked 2026-12-22)

/// Standard-tier list prices. Data-residency surcharges, cache storage and OpenAI / Gemini cache-write fees are not
/// included because the local logs do not record them.
enum ModelRateTable {
    static func estimateClaudeCost(
        model: String,
        input: Int,
        cacheWrite5m: Int,
        cacheWrite1h: Int,
        cacheRead: Int,
        output: Int,
        isFast: Bool
    ) -> Double {
        let parsed = ClaudeModel(model)
        let v = parsed?.version ?? .infinity // unversioned or unknown: newest known rate
        let (inRate, outRate, readMultiplier): (Double, Double, Double)
        switch parsed?.family {
        case "opus":
            (inRate, outRate, readMultiplier) = v < 4.5 ? (15, 75, 0.1) : v < 5.5 ? (5, 25, 0.1) : (4, 20, 0.05)
        case "fable", "mythos":
            (inRate, outRate, readMultiplier) = v < 5.1 ? (10, 50, 0.1) : v < 5.2 ? (10, 50, 0.025) : (8, 40, 0.025)
        case "haiku" where v < 5.5:
            (inRate, outRate, readMultiplier) = (1, 5, 0.1)
        case "haiku":
            let isLong = input + cacheWrite5m + cacheWrite1h + cacheRead > 100_000
            (inRate, outRate, readMultiplier) = isLong ? (0.5, 2.5, 0.1) : (0.1, 0.5, 0.1)
        default:
            (inRate, outRate, readMultiplier) = v < 5 ? (3, 15, 0.1) : v < 5.5 ? (2, 10, 0.1) : (2, 10, 0.05)
        }
        let usd = (
            Double(input) * inRate +
            Double(cacheWrite5m) * inRate * 1.25 +
            Double(cacheWrite1h) * inRate * 2.0 +
            Double(cacheRead) * inRate * readMultiplier +
            Double(output) * outRate
        ) / 1_000_000.0
        return isFast ? usd * 2 : usd
    }

    /// First matching prefix wins, so variants come before their base model.
    private static let codexRates: [(prefix: String, input: Double, cached: Double, output: Double, hasLongTier: Bool)] = [
        ("gpt-6-astra", 10, 1, 50, true), ("gpt-6-sol", 2, 0.2, 10, true), ("gpt-6-luna", 0.1, 0.01, 0.5, true),
        ("gpt-6.1-terra", 1, 0.05, 5, true), ("gpt-6.1-sol", 2, 0.1, 10, true), ("gpt-6.2-sol", 2, 0.1, 10, true),
        ("gpt-6.2-astra", 8, 0.4, 40, true), ("gpt-6.3-astra", 8, 0.4, 40, true),
        ("gpt-5.6-luna", 0.2, 0.02, 1.2, true), ("gpt-5.6-terra", 2, 0.2, 12, true), ("gpt-5.6", 5, 0.5, 30, true),
        ("gpt-5.5-pro", 30, 30, 180, true), ("gpt-5.5", 5, 0.5, 30, true),
        ("gpt-5.4-pro", 30, 30, 180, true), ("gpt-5.4-mini", 0.75, 0.075, 4.5, false), ("gpt-5.4-nano", 0.2, 0.02, 1.25, false),
        ("gpt-5.4", 2.5, 0.25, 15, true),
        ("gpt-5.3", 1.75, 0.175, 14, false), ("gpt-5.2-pro", 21, 21, 168, false), ("gpt-5.2", 1.75, 0.175, 14, false),
        ("gpt-5.1-codex-mini", 0.25, 0.025, 2, false), ("gpt-5-codex-mini", 0.25, 0.025, 2, false),
        ("gpt-5.1", 1.25, 0.125, 10, false), ("gpt-5-pro", 15, 15, 120, false), ("gpt-5-mini", 0.25, 0.025, 2, false),
        ("gpt-5-nano", 0.05, 0.005, 0.4, false), ("gpt-5", 1.25, 0.125, 10, false),
    ]

    static func estimateCodexCost(model: String, input: Int, cached: Int, output: Int) -> Double {
        let m = LocalUsageScanner.normalizedModelID(model)
        let known = codexRates.first { m.hasPrefix($0.prefix) }
        // Models without a published price keep a rough estimate.
        let rate = known ?? (m.contains("mini") ? ("", 0.40, 0.10, 1.60, false) : ("", 2.50, 0.25, 10, false))
        let isLong = rate.hasLongTier && input + cached > 272_000
        return ((Double(input) * rate.input + Double(cached) * rate.cached) * (isLong ? 2 : 1)
            + Double(output) * rate.output * (isLong ? 1.5 : 1)) / 1_000_000.0
    }

    private static let argonPriceChange = Date(timeIntervalSince1970: 1_796_083_200) // 2026-12-01 UTC
    private static let flashPriceChange = Date(timeIntervalSince1970: 1_798_761_600) // 2027-01-01 UTC

    static func estimateAntigravityCost(model: String, input: Int, cacheRead: Int, output: Int, at date: Date) -> Double {
        let m = LocalUsageScanner.normalizedModelID(model)
        if m.contains("claude") || ClaudeModel(m) != nil {
            return estimateClaudeCost(model: m, input: input, cacheWrite5m: 0, cacheWrite1h: 0, cacheRead: cacheRead, output: output, isFast: false)
        }
        let isLong = input + cacheRead > 200_000
        let (inRate, cacheRate, outRate): (Double, Double, Double)
        if m.contains("argon") {
            (inRate, cacheRate, outRate) = date < argonPriceChange ? (2, 0.10, 10) : (4, 0.20, 20)
        } else if m.contains("carbon") {
            (inRate, cacheRate, outRate) = (4, 0.20, 20)
        } else if m.contains("neon") {
            (inRate, cacheRate, outRate) = (3, 0.15, 15)
        } else if m.contains("hydrogen") || m.contains("helium") {
            (inRate, cacheRate, outRate) = (1.5, 0.075, 7.5)
        } else if m.contains("2.5-flash") {
            (inRate, cacheRate, outRate) = (0.30, 0.03, 2.5)
        } else if m.contains("flash") {
            (inRate, cacheRate, outRate) = date < flashPriceChange ? (0.75, 0.075, 3.75) : (1.5, 0.15, 7.5)
        } else if m.contains("2.5-pro") {
            (inRate, cacheRate, outRate) = isLong ? (2.5, 0.25, 15) : (1.25, 0.125, 10)
        } else {
            // Gemini 3.1 Pro
            (inRate, cacheRate, outRate) = isLong ? (4, 0.40, 18) : (2, 0.20, 12)
        }
        return (Double(input) * inRate + Double(cacheRead) * cacheRate + Double(output) * outRate) / 1_000_000.0
    }
}

// MARK: - Lightweight Protobuf Decoder for Antigravity Local Conversation DB

enum ProtoDecode {
    struct Generation {
        let modelID: String?
        let label: String?
        let inputTokens: Int
        let outputTokens: Int
        let cacheReadTokens: Int
        let timestampSeconds: Int64
    }

    static func bytes(fromHex hex: String) -> [UInt8]? {
        guard hex.utf8.count.isMultiple(of: 2) else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(hex.utf8.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let b = UInt8(hex[idx..<next], radix: 16) else { return nil }
            out.append(b)
            idx = next
        }
        return out
    }

    static func decodeGeneration(blob: [UInt8], stepBlob: [UInt8]?) -> Generation? {
        guard let wrapped = bytesField(1, in: blob),
              let usage = bytesField(4, in: wrapped)
        else { return nil }
        let counts = [1, 2, 3, 5].map { varintField($0, in: usage) ?? 0 }
        guard counts.allSatisfy({ $0 < Parse.maxTokens }) else { return nil } // damaged record
        let sysPrompt = Int(counts[0]), inTok = Int(counts[1]), outTok = Int(counts[2]), cacheTok = Int(counts[3])
        guard inTok > 0 || outTok > 0 || cacheTok > 0 else { return nil }

        let modelID = stringField(19, in: wrapped)
        let label = stringField(21, in: wrapped)
        let embeddedTS = bytesField(9, in: wrapped).flatMap { bytesField(4, in: $0) }.flatMap { varintField(1, in: $0) }
        let stepTS = stepBlob.flatMap { bytesField(1, in: $0) }.flatMap { varintField(1, in: $0) }
        guard let ts = embeddedTS ?? stepTS, ts > 0, ts < 1 << 40 else { return nil }

        return Generation(
            modelID: modelID,
            label: label,
            inputTokens: sysPrompt + inTok,
            outputTokens: outTok,
            cacheReadTokens: cacheTok,
            timestampSeconds: Int64(ts)
        )
    }

    private static func decodeVarint(_ bytes: [UInt8], at offset: Int) -> (UInt64, Int)? {
        var val: UInt64 = 0
        for i in 0..<10 {
            let pos = offset + i
            guard pos < bytes.count else { return nil }
            let b = bytes[pos]
            val |= UInt64(b & 0x7f) << (i * 7)
            if (b & 0x80) == 0 { return (val, pos + 1) }
        }
        return nil
    }

    private static func bytesField(_ target: UInt64, in bytes: [UInt8]) -> [UInt8]? {
        var offset = 0
        while offset < bytes.count {
            guard let (tag, next) = decodeVarint(bytes, at: offset) else { return nil }
            let fieldNum = tag >> 3
            switch tag & 0x7 {
            case 0:
                guard let (_, after) = decodeVarint(bytes, at: next) else { return nil }
                offset = after
            case 2:
                guard let (len, start) = decodeVarint(bytes, at: next),
                      len <= UInt64(bytes.count - start) else { return nil }
                if fieldNum == target { return Array(bytes[start..<(start + Int(len))]) }
                offset = start + Int(len)
            case 1:
                offset = next + 8
            case 5:
                offset = next + 4
            default:
                return nil
            }
        }
        return nil
    }

    private static func varintField(_ target: UInt64, in bytes: [UInt8]) -> UInt64? {
        var offset = 0
        while offset < bytes.count {
            guard let (tag, next) = decodeVarint(bytes, at: offset) else { return nil }
            let fieldNum = tag >> 3
            switch tag & 0x7 {
            case 0:
                guard let (v, after) = decodeVarint(bytes, at: next) else { return nil }
                if fieldNum == target { return v }
                offset = after
            case 2:
                guard let (len, start) = decodeVarint(bytes, at: next),
                      len <= UInt64(bytes.count - start) else { return nil }
                offset = start + Int(len)
            case 1:
                offset = next + 8
            case 5:
                offset = next + 4
            default:
                return nil
            }
        }
        return nil
    }

    private static func stringField(_ target: UInt64, in bytes: [UInt8]) -> String? {
        guard let b = bytesField(target, in: bytes),
              let s = String(bytes: b, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty else { return nil }
        return s
    }
}
