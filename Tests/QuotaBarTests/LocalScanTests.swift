import Foundation
import XCTest
@testable import QuotaBarCore

final class LocalScanTests: XCTestCase {
    func testLogTimestampsKeepTheirMeaning() {
        XCTAssertEqual(Parse.date("2030-06-12T10:00:00Z"), Date(timeIntervalSince1970: 1_907_488_800))
        XCTAssertEqual(Parse.date("2030-06-12T18:00:00+08:00"), Date(timeIntervalSince1970: 1_907_488_800))
        for text in ["2030-06-12T10:00:00.5Z", "2030-06-12T10:00:00.500000Z", "2030-06-12T10:00:00.5+00:00"] {
            XCTAssertEqual(Parse.date(text)?.timeIntervalSince1970 ?? 0, 1_907_488_800.5, accuracy: 0.001, text)
        }
        for bad in ["", "2030-06-12", "2030-13-40T10:00:00Z", "soon"] { XCTAssertNil(Parse.date(bad), bad) }
    }

    /// The scan runs every 30 seconds: unchanged logs reuse the last summary, but every kind of change must be seen.
    func testRepeatedScanSeesNewLinesNewFilesDeletedFilesAndANewDay() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("scan-\(UUID().uuidString)")
        let project = home.appendingPathComponent("projects/-demo")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let old = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
        setenv("CLAUDE_CONFIG_DIR", home.path, 1)
        defer {
            if let old { setenv("CLAUDE_CONFIG_DIR", old, 1) } else { unsetenv("CLAUDE_CONFIG_DIR") }
            try? FileManager.default.removeItem(at: home)
        }
        let now = Date()
        func line(_ id: Int) -> String {
            #"{"type":"assistant","timestamp":"\#(now.formatted(.iso8601))","requestId":"r\#(id)","message":{"id":"msg_\#(id)","model":"claude-sonnet-4-6","usage":{"input_tokens":10,"output_tokens":5}}}"# + "\n"
        }
        let first = project.appendingPathComponent("a.jsonl"), second = project.appendingPathComponent("b.jsonl")
        let scanner = LocalUsageScanner(cacheURL: home.appendingPathComponent("cache.json"))
        func today(_ date: Date = now) async -> Int? { await scanner.scan(provider: .claude, now: date)?.todayTokens }

        try line(1).write(to: first, atomically: true, encoding: .utf8)
        var tokens = await today()
        XCTAssertEqual(tokens, 15)
        tokens = await today()
        XCTAssertEqual(tokens, 15)
        try (line(1) + line(2)).write(to: first, atomically: true, encoding: .utf8)
        tokens = await today()
        XCTAssertEqual(tokens, 30)
        try line(3).write(to: second, atomically: true, encoding: .utf8)
        tokens = await today()
        XCTAssertEqual(tokens, 45)
        tokens = await today(now.addingTimeInterval(86_400))
        XCTAssertEqual(tokens, 0, "yesterday's usage is not today's")
        try FileManager.default.removeItem(at: first)
        tokens = await today()
        XCTAssertEqual(tokens, 15)
    }

    /// The cache holds a month of records: rewriting it for every new log kept the CPU busy while a CLI was working.
    func testNewLogsDoNotRewriteTheWholeCacheEachTime() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("save-\(UUID().uuidString)")
        let project = home.appendingPathComponent("projects/-demo")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let old = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
        setenv("CLAUDE_CONFIG_DIR", home.path, 1)
        defer {
            if let old { setenv("CLAUDE_CONFIG_DIR", old, 1) } else { unsetenv("CLAUDE_CONFIG_DIR") }
            try? FileManager.default.removeItem(at: home)
        }
        let now = Date(), cache = home.appendingPathComponent("cache.json")
        let scanner = LocalUsageScanner(cacheURL: cache)
        func line(_ id: Int) -> String {
            #"{"type":"assistant","timestamp":"\#(now.formatted(.iso8601))","requestId":"r\#(id)","message":{"id":"msg_\#(id)","model":"claude-sonnet-4-6","usage":{"input_tokens":10,"output_tokens":5}}}"# + "\n"
        }
        func addLog(_ id: Int, at date: Date) async throws -> Int? {
            try line(id).write(to: project.appendingPathComponent("\(id).jsonl"), atomically: true, encoding: .utf8)
            return await scanner.scan(provider: .claude, now: date)?.monthTokens
        }
        var tokens = try await addLog(1, at: now)
        let saved = try Data(contentsOf: cache)
        tokens = try await addLog(2, at: now.addingTimeInterval(30))
        XCTAssertEqual(tokens, 30, "the numbers are current even when the cache is not")
        XCTAssertEqual(try Data(contentsOf: cache), saved)
        _ = await scanner.scan(provider: .claude, now: now.addingTimeInterval(16 * 60))
        let second = try Data(contentsOf: cache)
        XCTAssertGreaterThan(second.count, saved.count, "a skipped save is caught up without another new log")

        let relaunched = LocalUsageScanner(cacheURL: cache)
        try line(3).write(to: project.appendingPathComponent("3.jsonl"), atomically: true, encoding: .utf8)
        tokens = await relaunched.scan(provider: .claude, now: now)?.monthTokens
        XCTAssertEqual(tokens, 45)
        XCTAssertEqual(try Data(contentsOf: cache), second, "a launch does not rewrite the cache it just read")

        let later = now.addingTimeInterval(20 * 60)
        _ = try await addLog(4, at: later)
        try FileManager.default.removeItem(at: project.appendingPathComponent("4.jsonl"))
        tokens = await scanner.scan(provider: .claude, now: later, automatic: true)?.monthTokens
        XCTAssertEqual(tokens, 60, "a timer right after a scan gets the previous summary")
        tokens = await scanner.scan(provider: .claude, now: later)?.monthTokens
        XCTAssertEqual(tokens, 45, "a refresh the user asked for reads the logs")
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: later))!
        let lastMoment = tomorrow.addingTimeInterval(-0.00001)
        _ = await scanner.scan(provider: .claude, now: lastMoment)
        tokens = await scanner.scan(provider: .claude, now: tomorrow, automatic: true)?.todayTokens
        XCTAssertEqual(tokens, 0, "yesterday's usage is not shown as today's after midnight")
    }

    func testAutomaticScansStayWithinTheirBudget() {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        func tooSoon(_ seconds: Double, after elapsed: Double) -> Bool {
            LocalUsageScanner.isTooSoon(lastAt: now.addingTimeInterval(-elapsed), seconds: seconds, now: now)
        }
        XCTAssertFalse(tooSoon(0.05, after: 30), "a cheap scan runs on every check")
        XCTAssertTrue(tooSoon(0.4, after: 30))
        XCTAssertFalse(tooSoon(0.4, after: 90))
        XCTAssertFalse(tooSoon(60, after: 301), "numbers are never older than 5 minutes")
        XCTAssertFalse(tooSoon(60, after: -900), "nor stuck after the clock was set back")
    }
}
