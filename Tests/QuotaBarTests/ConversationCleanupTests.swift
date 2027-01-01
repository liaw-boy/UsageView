import Foundation
import XCTest
@testable import QuotaBarCore

final class ConversationCleanupTests: XCTestCase {
    override class func setUp() { AppLanguage.isEnglish = false } // the expected texts are the Chinese ones


    private func session(_ id: String, provider: ProviderID = .claude, daysOld: Double, mb: Int, now: Date) -> ConversationSession {
        ConversationSession(
            id: id, provider: provider, projectName: "demo", projectPath: "/tmp/demo", prompt: "p",
            createdAt: now, updatedAt: now.addingTimeInterval(-daysOld * 86400),
            totalSizeBytes: Int64(mb) * 1024 * 1024, mainFilePath: "/tmp/\(id).jsonl"
        )
    }

    func testCleanupCandidatesRespectConfiguredAgeAndSize() {
        let now = Date()
        let all = [
            session("old-big", daysOld: 20, mb: 80, now: now),
            session("old-small", daysOld: 20, mb: 5, now: now),
            session("new-big", daysOld: 2, mb: 500, now: now),
            session("codex-old-big", provider: .codex, daysOld: 40, mb: 60, now: now),
        ]
        let defaults = ConversationManager.cleanupCandidates(from: all, minAgeDays: 14, minSizeMB: 50, now: now).map(\.id)
        XCTAssertEqual(Set(defaults), ["old-big", "codex-old-big"])

        let loose = ConversationManager.cleanupCandidates(from: all, minAgeDays: 1, minSizeMB: 1, now: now).map(\.id)
        XCTAssertEqual(Set(loose), Set(all.map(\.id)))

        let strict = ConversationManager.cleanupCandidates(from: all, minAgeDays: 30, minSizeMB: 50, now: now).map(\.id)
        XCTAssertEqual(strict, ["codex-old-big"])
    }

    @MainActor
    func testCleanupSettingsDefaultsPersistAndClamp() {
        let defaults = MemoryDefaults()
        let fresh = SettingsStore(defaults: defaults)
        XCTAssertEqual(fresh.cleanupMinAgeDays, 14)
        XCTAssertEqual(fresh.cleanupMinSizeMB, 50)

        fresh.cleanupMinAgeDays = 30
        fresh.cleanupMinSizeMB = 100
        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.cleanupMinAgeDays, 30)
        XCTAssertEqual(reloaded.cleanupMinSizeMB, 100)

        defaults.set(-5, forKey: "cleanupMinAgeDays")
        defaults.set(999_999, forKey: "cleanupMinSizeMB")
        let clamped = SettingsStore(defaults: defaults)
        XCTAssertEqual(clamped.cleanupMinAgeDays, 1)
        XCTAssertEqual(clamped.cleanupMinSizeMB, 5000)
    }

    func testCodexScannerFindsSessionsAndArchivedWithMetadata() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("codex-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let dayDir = home.appendingPathComponent("sessions/2026/01/02")
        let archived = home.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)

        let rollout = """
        {"type":"session_meta","timestamp":"2026-01-02T03:04:05.000Z","payload":{"cwd":"/work/demo-app","timestamp":"2026-01-02T03:04:05.000Z"}}
        {"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>ignored</environment_context>"}]}}
        {"type":"event_msg","payload":{"type":"user_message","message":"Add a login page"}}

        """
        try rollout.write(to: dayDir.appendingPathComponent("rollout-2026-01-02T03-04-05-aaaa1111.jsonl"), atomically: true, encoding: .utf8)
        try "{\"type\":\"session_meta\",\"payload\":{}}\n".write(to: archived.appendingPathComponent("rollout-old.jsonl"), atomically: true, encoding: .utf8)
        try "not a session".write(to: dayDir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

        let found = await ConversationManager(codexHome: home).scanCodexSessions()
        XCTAssertEqual(found.count, 2)
        XCTAssertTrue(found.allSatisfy { $0.provider == .codex && $0.subagentDirPath == nil })

        let main = try XCTUnwrap(found.first { $0.id.hasSuffix("aaaa1111") })
        XCTAssertEqual(main.projectName, "demo-app")
        XCTAssertEqual(main.projectPath, "/work/demo-app")
        XCTAssertEqual(main.prompt, "Add a login page")
        XCTAssertGreaterThan(main.totalSizeBytes, 0)

        let fallback = try XCTUnwrap(found.first { $0.id == "rollout-old" })
        XCTAssertEqual(fallback.projectName, "Codex")
        XCTAssertTrue(fallback.prompt.hasPrefix("對話"))
    }

    func testMoveToTrashRejectsPathsOutsideDataFoldersAndSymlinks() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("trash-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let home = root.appendingPathComponent("codex")
        let outside = root.appendingPathComponent("outside.jsonl")
        let link = home.appendingPathComponent("sessions/link.jsonl")
        try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "data".write(to: outside, atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)

        let manager = ConversationManager(codexHome: home)
        let now = Date()
        for path in [outside.path, link.path] {
            let s = ConversationSession(
                id: "x", provider: .codex, projectName: "demo", projectPath: "", prompt: "p",
                createdAt: now, updatedAt: now, totalSizeBytes: 4, mainFilePath: path
            )
            do {
                _ = try await manager.moveToTrash(session: s)
                XCTFail("should reject \(path)")
            } catch {}
        }
        XCTAssertTrue(fm.fileExists(atPath: outside.path))
        XCTAssertTrue(fm.fileExists(atPath: link.path))
    }

    func testTrashedConversationCanBePutBackWithoutOverwriting() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("undo-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let convs = root.appendingPathComponent("antigravity/conversations")
        let brain = root.appendingPathComponent("antigravity/brain/demo-undo")
        try fm.createDirectory(at: convs, withIntermediateDirectories: true)
        try fm.createDirectory(at: brain, withIntermediateDirectories: true)
        let db = convs.appendingPathComponent("demo-undo.db"), wal = convs.appendingPathComponent("demo-undo.db-wal")
        try Data("12345".utf8).write(to: db)
        try Data("678".utf8).write(to: wal)
        try Data("90".utf8).write(to: brain.appendingPathComponent("note.txt"))
        let session = ConversationSession(
            id: "demo-undo", provider: .antigravity, projectName: "demo", projectPath: "", prompt: "p",
            createdAt: Date(), updatedAt: Date(), totalSizeBytes: 10, mainFilePath: db.path, subagentDirPath: brain.path
        )
        let manager = ConversationManager(geminiRoot: root)

        let first = await manager.batchMoveToTrash(sessions: [session])
        XCTAssertEqual(first.count, 1)
        XCTAssertGreaterThanOrEqual(first.freedBytes, 10)
        XCTAssertFalse(fm.fileExists(atPath: db.path) || fm.fileExists(atPath: wal.path) || fm.fileExists(atPath: brain.path))
        let failures = await manager.restore(first.moves)
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(try String(contentsOf: db, encoding: .utf8), "12345")
        XCTAssertEqual(try String(contentsOf: wal, encoding: .utf8), "678")
        XCTAssertTrue(fm.fileExists(atPath: brain.appendingPathComponent("note.txt").path))

        // A file written since then wins over the trashed one.
        let second = try await manager.moveToTrash(session: session)
        defer { for move in second.moves { try? fm.removeItem(at: move.trashed) } }
        try Data("new".utf8).write(to: db)
        let blocked = await manager.restore(second.moves)
        XCTAssertEqual(blocked, 2)
        XCTAssertEqual(try String(contentsOf: db, encoding: .utf8), "new")
        XCTAssertFalse(fm.fileExists(atPath: wal.path), "SQLite would replay the old log into the new database")
    }

    /// Deleted, written again by the CLI, deleted again: one undo holds both copies.
    func testUndoOfTheSameConversationTwiceKeepsDatabaseAndLogTogether() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("twice-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let convs = root.appendingPathComponent("antigravity/conversations")
        try fm.createDirectory(at: convs, withIntermediateDirectories: true)
        let db = convs.appendingPathComponent("demo-twice.db"), wal = convs.appendingPathComponent("demo-twice.db-wal")
        let session = ConversationSession(
            id: "demo-twice", provider: .antigravity, projectName: "demo", projectPath: "", prompt: "p",
            createdAt: Date(), updatedAt: Date(), totalSizeBytes: 1, mainFilePath: db.path
        )
        let manager = ConversationManager(geminiRoot: root)
        try Data("first".utf8).write(to: db)
        var moves = try await manager.moveToTrash(session: session).moves
        try Data("second".utf8).write(to: db)
        try Data("second log".utf8).write(to: wal)
        moves += try await manager.moveToTrash(session: session).moves
        defer { for move in moves { try? fm.removeItem(at: move.trashed) } }

        let failures = await manager.restore(moves)
        XCTAssertEqual(failures, 2)
        XCTAssertEqual(try String(contentsOf: db, encoding: .utf8), "first")
        XCTAssertFalse(fm.fileExists(atPath: wal.path))
    }

    /// A second click, or a file the CLI already removed, must not count as another deletion.
    func testTrashingAConversationThatIsGoneFails() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gone-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("sessions/a.jsonl")
        try FileManager.default.createDirectory(at: main.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("data".utf8).write(to: main)
        let session = ConversationSession(
            id: "a", provider: .codex, projectName: "demo", projectPath: "", prompt: "p",
            createdAt: Date(), updatedAt: Date(), totalSizeBytes: 4, mainFilePath: main.path
        )
        let manager = ConversationManager(codexHome: root)
        let first = try await manager.moveToTrash(session: session)
        defer { for move in first.moves { try? FileManager.default.removeItem(at: move.trashed) } }
        do {
            _ = try await manager.moveToTrash(session: session)
            XCTFail("nothing was left to move")
        } catch CocoaError.fileNoSuchFile {}
        let again = await manager.batchMoveToTrash(sessions: [session])
        XCTAssertEqual(again.count, 0)
    }

    func testConversationStaysWholeWhenOnePartCannotBeTrashed() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("partial-" + UUID().uuidString)
        let main = root.appendingPathComponent("sessions/a.jsonl"), locked = root.appendingPathComponent("locked")
        let sub = locked.appendingPathComponent("sub")
        try fm.createDirectory(at: main.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try "data".write(to: main, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? fm.removeItem(at: root)
        }
        let session = ConversationSession(
            id: "a", provider: .codex, projectName: "demo", projectPath: "", prompt: "p",
            createdAt: Date(), updatedAt: Date(), totalSizeBytes: 4, mainFilePath: main.path, subagentDirPath: sub.path
        )
        let result = await ConversationManager(codexHome: root).batchMoveToTrash(sessions: [session])
        XCTAssertEqual(result.count, 0)
        XCTAssertTrue(result.moves.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: main.path), "the conversation itself must not disappear when its subfolder stays")
    }

    /// The confirmation can stay open for hours while a CLI goes on with one of the listed conversations.
    func testCleanupSkipsConversationsWrittenAfterTheScan() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("resumed-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let scannedAt = Date().addingTimeInterval(-600), before = scannedAt.addingTimeInterval(-86_400)
        func conversation(_ id: String, written: String?) throws -> ConversationSession {
            let db = root.appendingPathComponent("antigravity/conversations/\(id).db")
            let folder = root.appendingPathComponent("antigravity/brain/\(id)")
            try fm.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let parts = ["main": db.path, "wal": db.path + "-wal", "shm": db.path + "-shm", "folder": folder.path + "/note.txt"]
            for (name, path) in parts {
                try Data("x".utf8).write(to: URL(fileURLWithPath: path))
                try fm.setAttributes([.modificationDate: name == written ? Date() : before], ofItemAtPath: path)
            }
            return ConversationSession(id: id, provider: .antigravity, projectName: "demo", projectPath: "", prompt: "p",
                                       createdAt: before, updatedAt: before, totalSizeBytes: 4, mainFilePath: db.path, subagentDirPath: folder.path)
        }
        let resumed = try ["main", "wal", "folder"].map { (part: String) in try conversation("demo-\(part)", written: part) }
        let idle = try [conversation("demo-idle", written: nil), conversation("demo-read", written: "shm")]
        let result = await ConversationManager(geminiRoot: root).batchMoveToTrash(sessions: resumed + idle, scannedAt: scannedAt)
        defer { for move in result.moves { try? fm.removeItem(at: move.trashed) } }
        XCTAssertEqual(result.count, 2)
        XCTAssertTrue(resumed.allSatisfy { fm.fileExists(atPath: $0.mainFilePath) })
        XCTAssertFalse(idle.contains { fm.fileExists(atPath: $0.mainFilePath) })
    }

    /// The folder lets files out but not back in, so undoing a half-done deletion fails.
    func testFailedRollbackIsReported() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("rollback-" + UUID().uuidString)
        let main = root.appendingPathComponent("sessions/\(UUID().uuidString).jsonl"), locked = root.appendingPathComponent("locked")
        let sub = locked.appendingPathComponent("sub")
        try fm.createDirectory(at: main.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        func chmod(_ arguments: String...) throws {
            let p = try Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: arguments)
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0)
        }
        try Data("data".utf8).write(to: main)
        try chmod("+a", "everyone deny add_file", main.deletingLastPathComponent().path)
        defer {
            try? chmod("-N", main.deletingLastPathComponent().path)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? fm.removeItem(at: root)
            let trash = try? fm.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            if let trash { try? fm.removeItem(at: trash.appendingPathComponent(main.lastPathComponent)) }
        }
        let session = ConversationSession(
            id: "a", provider: .codex, projectName: "demo", projectPath: "", prompt: "p",
            createdAt: Date(), updatedAt: Date(), totalSizeBytes: 4, mainFilePath: main.path, subagentDirPath: sub.path
        )
        let result = await ConversationManager(codexHome: root).batchMoveToTrash(sessions: [session])
        XCTAssertEqual(result.count, 0)
        XCTAssertEqual(result.stranded, 1)
    }

    func testAntigravityScannerFindsStandardSessionsAndSkipsBackups() async throws {
        let fm = FileManager.default
        let geminiRoot = fm.temporaryDirectory.appendingPathComponent("gemini-" + UUID().uuidString)
        defer { try? fm.removeItem(at: geminiRoot) }

        let convDir = geminiRoot.appendingPathComponent("antigravity/conversations")
        let brainLogs = geminiRoot.appendingPathComponent("antigravity/brain/conv-1234/.system_generated/logs")
        let backupConvDir = geminiRoot.appendingPathComponent("antigravity-backup/conversations")
        try fm.createDirectory(at: convDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: brainLogs, withIntermediateDirectories: true)
        try fm.createDirectory(at: backupConvDir, withIntermediateDirectories: true)

        try Data("sqlite-bytes".utf8).write(to: convDir.appendingPathComponent("conv-1234.db"))
        try Data("wal-bytes".utf8).write(to: convDir.appendingPathComponent("conv-1234.db-wal"))
        try Data("backup-bytes".utf8).write(to: backupConvDir.appendingPathComponent("old-backup.db"))
        let transcript = """
        {"type":"USER_INPUT","created_at":"2026-05-01T10:00:00Z","content":"<USER_REQUEST>Fix the build</USER_REQUEST>"}
        {"type":"PLANNER_RESPONSE","created_at":"2026-05-01T10:01:00Z","content":"Build fixed."}
        """
        try transcript.write(to: brainLogs.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

        let manager = ConversationManager(geminiRoot: geminiRoot)
        let found = await manager.scanAntigravitySessions()
        XCTAssertEqual(found.count, 1)
        let session = try XCTUnwrap(found.first)
        XCTAssertEqual(session.id, "conv-1234")
        XCTAssertEqual(session.prompt, "Fix the build")
        XCTAssertNotNil(session.subagentDirPath)

        let preview = await manager.loadPreviewMessages(session: session, limit: 10)
        XCTAssertEqual(preview.map(\.role), ["User", "Antigravity"])
        XCTAssertEqual(preview.map(\.text), ["Fix the build", "Build fixed."])
    }

    func testCodexPreviewAndExportMessages() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("codex-preview-" + UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let dayDir = home.appendingPathComponent("sessions/2026/05/01")
        try fm.createDirectory(at: dayDir, withIntermediateDirectories: true)

        let rollout = """
        {"type":"session_meta","timestamp":"2026-05-01T10:00:00Z","payload":{"cwd":"/work/demo-app"}}
        {"type":"response_item","timestamp":"2026-05-01T10:00:01Z","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>skip me</environment_context>"}]}}
        {"type":"response_item","timestamp":"2026-05-01T10:00:02Z","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Explain this crash"}]}}
        {"type":"response_item","timestamp":"2026-05-01T10:00:05Z","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"The crash is caused by a nil unwrap."}]}}
        """
        try rollout.write(to: dayDir.appendingPathComponent("rollout-test.jsonl"), atomically: true, encoding: .utf8)

        let manager = ConversationManager(codexHome: home)
        let sessions = await manager.scanCodexSessions()
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.prompt, "Explain this crash")

        let preview = await manager.loadPreviewMessages(session: session, limit: 10)
        XCTAssertEqual(preview.map(\.role), ["User", "Codex"])
        XCTAssertEqual(preview.map(\.text), ["Explain this crash", "The crash is caused by a nil unwrap."])

        let exported = await manager.loadAllMessagesForExport(session: session)
        XCTAssertEqual(exported.count, 2)
    }
}
