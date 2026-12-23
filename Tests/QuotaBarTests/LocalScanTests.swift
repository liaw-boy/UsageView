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
}
