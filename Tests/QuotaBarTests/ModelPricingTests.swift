import Foundation
import XCTest
@testable import QuotaBarCore

final class ModelPricingTests: XCTestCase {
    private let m = 1_000_000

    private func claude(_ model: String, input: Int = 0, write5m: Int = 0, write1h: Int = 0, read: Int = 0,
                        output: Int = 0, fast: Bool = false) -> Double {
        ModelRateTable.estimateClaudeCost(model: model, input: input, cacheWrite5m: write5m, cacheWrite1h: write1h,
                                          cacheRead: read, output: output, isFast: fast)
    }

    func testClaudeRatesFollowTheOfficialTable() {
        // model, input, cache read, output (USD per million tokens)
        let table: [(String, Double, Double, Double)] = [
            ("claude-opus-5-6", 4, 0.20, 20), ("claude-opus-5-5", 4, 0.20, 20), ("claude-opus-5", 5, 0.50, 25),
            ("claude-opus-4-8", 5, 0.50, 25), ("claude-opus-4-5-20251101", 5, 0.50, 25),
            ("claude-opus-4-1-20250805", 15, 1.50, 75), ("claude-opus-4-20250514", 15, 1.50, 75),
            ("claude-sonnet-5-6", 2, 0.10, 10), ("claude-sonnet-5-5-medium", 2, 0.10, 10), ("claude-sonnet-5", 2, 0.20, 10),
            ("claude-sonnet-4-6", 3, 0.30, 15), ("claude-3-7-sonnet-20250219", 3, 0.30, 15),
            ("claude-fable-5-2", 8, 0.20, 40), ("claude-mythos-5-1", 10, 0.25, 50), ("claude-fable-5", 10, 1, 50),
            ("claude-haiku-4-5-20251001", 1, 0.10, 5),
            ("claude-opus-9", 4, 0.20, 20), // newer than the table: newest known rate
        ]
        for (model, input, read, output) in table {
            XCTAssertEqual(claude(model, input: m), input, accuracy: 1e-9, model)
            XCTAssertEqual(claude(model, read: m), read, accuracy: 1e-9, model)
            XCTAssertEqual(claude(model, output: m), output, accuracy: 1e-9, model)
        }
        XCTAssertEqual(claude("claude-opus-5-6", write5m: m), 5, accuracy: 1e-9)
        XCTAssertEqual(claude("claude-opus-5-6", write1h: m), 8, accuracy: 1e-9)
        XCTAssertEqual(claude("claude-opus-5-6", output: m, fast: true), 40, accuracy: 1e-9)
    }

    func testHaikuLongPromptsCountCachedTokens() {
        XCTAssertEqual(claude("claude-haiku-5-5", input: 100_000), 0.01, accuracy: 1e-9)
        XCTAssertEqual(claude("claude-haiku-5-5", input: 1, read: 60_000, output: m), 0.5006001, accuracy: 1e-9)
        XCTAssertEqual(claude("claude-haiku-5-5", input: 10_000, write1h: 1, read: 90_000), 0.005 + 0.000001 + 0.0045, accuracy: 1e-9)
    }

    func testCodexRates() {
        func cost(_ model: String, _ input: Int, _ cached: Int, _ output: Int) -> Double {
            ModelRateTable.estimateCodexCost(model: model, input: input, cached: cached, output: output)
        }
        XCTAssertEqual(cost("gpt-5.3-codex", 0, 0, m), 14, accuracy: 1e-9)
        XCTAssertEqual(cost("gpt-5", m, 0, 0), 1.25, accuracy: 1e-9)
        XCTAssertEqual(cost("gpt-5.1-codex", 0, 0, m), 10, accuracy: 1e-9)
        XCTAssertEqual(cost("gpt-5.4-mini", 0, 0, m), 4.5, accuracy: 1e-9)
        XCTAssertEqual(cost("gpt-5.5-pro", 0, 0, 100_000), 18, accuracy: 1e-9)
        XCTAssertEqual(cost("gpt-6.1-sol", 200_000, 72_000, 0), 0.4 + 0.0072, accuracy: 1e-9)
        XCTAssertEqual(cost("gpt-6.1-sol", 200_000, 72_001, m), 0.8 + 0.0144002 + 15, accuracy: 1e-9, "long context")
        XCTAssertEqual(cost("gpt-5.3-codex", m, 0, 0), 1.75, accuracy: 1e-9, "no long tier")
    }

    func testGeminiRatesUseThePriceOnTheDayOfTheRequest() {
        func cost(_ model: String, _ input: Int, _ read: Int, _ output: Int, _ day: String) -> Double {
            ModelRateTable.estimateAntigravityCost(model: model, input: input, cacheRead: read, output: output,
                                                   at: ISO8601DateFormatter().date(from: day + "T12:00:00Z")!)
        }
        XCTAssertEqual(cost("gemini-3.8-flash", m, m, m, "2026-12-31"), 0.75 + 0.075 + 3.75, accuracy: 1e-9)
        XCTAssertEqual(cost("gemini-3.8-flash", m, m, m, "2027-01-02"), 1.5 + 0.15 + 7.5, accuracy: 1e-9)
        XCTAssertEqual(cost("gemini-4-argon", m, m, m, "2026-11-29"), 2 + 0.1 + 10, accuracy: 1e-9)
        XCTAssertEqual(cost("gemini-4-argon", m, m, m, "2026-12-02"), 4 + 0.2 + 20, accuracy: 1e-9)
        XCTAssertEqual(cost("gemini-4-neon", m, m, m, "2026-12-02"), 3 + 0.15 + 15, accuracy: 1e-9)
        XCTAssertEqual(cost("gemini-4-carbon", m, m, m, "2026-12-02"), 4 + 0.2 + 20, accuracy: 1e-9)
        XCTAssertEqual(cost("gemini-4-hydrogen", m, m, m, "2026-12-02"), 1.5 + 0.075 + 7.5, accuracy: 1e-9)
        XCTAssertEqual(cost("gemini-3.1-pro", 200_000, 0, m, "2026-12-02"), 0.4 + 12, accuracy: 1e-9)
        XCTAssertEqual(cost("gemini-3.1-pro", 200_000, 1, m, "2026-12-02"), 0.8 + 0.0000004 + 18, accuracy: 1e-9)
        XCTAssertEqual(cost("Gemini 2.5 Flash", m, 0, 0, "2026-12-02"), 0.3, accuracy: 1e-9)
        XCTAssertEqual(cost("claude-sonnet-5-5-high", m, m, 0, "2026-12-02"), 2.1, accuracy: 1e-9)
    }

    func testModelNamesKeepTheirVersion() {
        let names = [
            "claude-opus-5-6": "Claude Opus 5.6", "claude-sonnet-5-6": "Claude Sonnet 5.6", "claude-opus-5": "Claude Opus 5",
            "claude-sonnet-5-5-medium": "Claude Sonnet 5.5", "claude-haiku-4-5-20251001": "Claude Haiku 4.5",
            "claude-opus-4-20250514": "Claude Opus 4", "claude-fable-5-2": "Claude Fable 5.2", "claude-sonnet-4.5": "Claude Sonnet 4.5",
            "claude-3-7-sonnet-20250219": "Claude 3.7 Sonnet", "sonnet": "Claude Sonnet",
            "gemini-helium": "Gemini 4 Helium", "gemini-4-helium": "Gemini 4 Helium",
            "gpt-5.3-codex": "GPT-5.3 Codex", "gpt-6.1-sol": "GPT-6.1 Sol", "gpt-5": "GPT-5", "gpt-4o": "GPT-4o",
            "gpt-5.4-mini-2026-03-17": "GPT-5.4 Mini", "openai/gpt-5.4-mini": "GPT-5.4 Mini", "gpt-4.1": "GPT-4.1",
            "Gemini 3.1 Pro (High)": "Gemini 3.1 Pro", "gemini-3-flash-preview": "Gemini 3 Flash",
            "minimax-m2.5": "minimax-m2.5", "deepseek-v4-flash": "deepseek-v4-flash",
        ]
        for (raw, name) in names {
            XCTAssertEqual(LocalUsageScanner.cleanModelName(raw, provider: .claude), name, raw)
        }
    }

    func testCacheSavingsAreNetOfTheWritePremium() throws {
        func record(_ usage: String) throws -> LocalUsageScanner.Record {
            let line = #"{"type":"assistant","timestamp":"2026-11-20T08:00:00.000Z","requestId":"req_demo","message":{"id":"msg_demo","model":"claude-opus-5-5","usage":{"# + usage + "}}}\n"
            return try XCTUnwrap(LocalUsageScanner.parseClaudeJSONL(Data(line.utf8)).first)
        }
        // Opus 5.5 input is $4 per million: a cache read costs 5% of that, a 5-minute write 125%.
        let read = try record(#""input_tokens":0,"cache_read_input_tokens":1000000,"output_tokens":10"#)
        XCTAssertEqual(read.cacheSavedUSD, 3.8, accuracy: 1e-9)
        let write = try record(#""input_tokens":0,"cache_creation_input_tokens":1000000,"output_tokens":10"#)
        XCTAssertEqual(write.cacheSavedUSD, -1, accuracy: 1e-9)
        let plain = try record(#""input_tokens":500,"output_tokens":10"#)
        XCTAssertEqual(plain.cacheSavedUSD, 0, accuracy: 1e-9)

        let now = read.timestamp.addingTimeInterval(3600)
        let summary = try XCTUnwrap(LocalUsageScanner.summarize([read, write], provider: .claude, now: now))
        XCTAssertEqual(summary.cacheSavedUSD, 2.8, accuracy: 1e-9)
        let decoded = try JSONDecoder().decode(LocalSpendSummary.self, from: JSONEncoder().encode(summary))
        XCTAssertEqual(decoded, summary)
    }
}
