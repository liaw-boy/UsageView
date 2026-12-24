import Foundation
import XCTest
@testable import QuotaBarCore

final class ClaudeSessionScanTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("claude-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("projects/-demo"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    private func write(_ path: String, _ lines: [[String: Any]]) throws {
        let data = try lines.map { try JSONSerialization.data(withJSONObject: $0) + Data("\n".utf8) }.reduce(Data(), +)
        try data.write(to: home.appendingPathComponent(path))
    }

    /// Only prompts typed in the terminal reach history.jsonl; IDE, scheduled and long-running work does not.
    func testSessionStillActiveInItsLogIsNotACleanupCandidate() async throws {
        let now = Date(), day = 86_400.0
        try write("history.jsonl", [["sessionId": "s1", "display": "start", "project": "/demo", "timestamp": (now.timeIntervalSince1970 - 40 * day) * 1000]])
        try write("projects/-demo/s1.jsonl", [
            ["type": "user", "timestamp": now.addingTimeInterval(-40 * day).formatted(.iso8601), "message": ["content": "start"]],
            ["type": "assistant", "timestamp": now.addingTimeInterval(-day).formatted(.iso8601), "message": ["content": "done"]],
            ["type": "summary", "summary": "no time on this line"],
        ])
        let sessions = await ConversationManager(claudeHome: home).scanClaudeSessions()
        XCTAssertEqual(sessions.count, 1)
        XCTAssertTrue(ConversationManager.cleanupCandidates(from: sessions, minAgeDays: 30, minSizeMB: 0, now: now).isEmpty)
    }

    func testSessionEndingInAHugeLineIsNotJudgedByItsOldPrompt() async throws {
        let old = Date().addingTimeInterval(-40 * 86_400)
        try write("history.jsonl", [["sessionId": "s4", "display": "start", "project": "/demo", "timestamp": old.timeIntervalSince1970 * 1000]])
        try write("projects/-demo/s4.jsonl", [
            ["type": "user", "timestamp": old.formatted(.iso8601), "message": ["content": "start"]],
            ["type": "user", "timestamp": Date().formatted(.iso8601), "message": ["content": String(repeating: "x", count: 5 * 1024 * 1024)]],
        ])
        let sessions = await ConversationManager(claudeHome: home).scanClaudeSessions()
        XCTAssertEqual(sessions.count, 1)
        XCTAssertTrue(ConversationManager.cleanupCandidates(from: sessions, minAgeDays: 30, minSizeMB: 0).isEmpty)
    }

    func testOldSessionWhoseFileWasOnlyTouchedStaysACandidate() async throws {
        let old = Date().addingTimeInterval(-40 * 86_400)
        try write("projects/-demo/s2.jsonl", [["type": "user", "timestamp": old.formatted(.iso8601), "message": ["content": "start"]]])
        let sessions = await ConversationManager(claudeHome: home).scanClaudeSessions()
        XCTAssertEqual(ConversationManager.cleanupCandidates(from: sessions, minAgeDays: 30, minSizeMB: 0).count, 1)
    }

    func testTitleKeepsQuotesAndSkipsInjectedText() async throws {
        try write("projects/-demo/s3.jsonl", [
            ["type": "user", "isMeta": true, "message": ["content": "injected"]],
            ["type": "user", "message": ["content": "Fix the \"login\" button\nplease"]],
        ])
        let sessions = await ConversationManager(claudeHome: home).scanClaudeSessions()
        XCTAssertEqual(sessions.first?.prompt, "Fix the \"login\" button please")
    }
}
