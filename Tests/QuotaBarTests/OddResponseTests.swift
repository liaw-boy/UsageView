import Foundation
import XCTest
@testable import QuotaBarCore

/// Values no provider should send. Before they were checked, each of these ended the app.
final class OddResponseTests: XCTestCase {
    func testNumbersOutsideAnySaneRangeAreIgnored() {
        for bad in ["nan", "inf", "-inf", "1e300"] { XCTAssertNil(Parse.number(bad), bad) }
        XCTAssertNil(Parse.number(1e300))
        XCTAssertEqual(Parse.number("12.5"), 12.5)
        XCTAssertEqual(Parse.number(1_900_000_000), 1_900_000_000)
    }

    private func field(_ number: UInt64, varint value: UInt64) -> [UInt8] { varint(number << 3) + varint(value) }
    private func field(_ number: UInt64, bytes: [UInt8]) -> [UInt8] { varint(number << 3 | 2) + varint(UInt64(bytes.count)) + bytes }
    private func varint(_ value: UInt64) -> [UInt8] {
        var v = value, out: [UInt8] = []
        while v > 0x7F { out.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
        return out + [UInt8(v)]
    }

    private func generation(input: UInt64, seconds: UInt64) -> [UInt8] {
        let usage = field(1, varint: 5) + field(2, varint: input) + field(3, varint: 7)
        return field(1, bytes: field(4, bytes: usage) + field(9, bytes: field(4, bytes: field(1, varint: seconds))))
    }

    func testAntigravityUsageRecordWithHugeNumbersIsSkipped() throws {
        let ok = try XCTUnwrap(ProtoDecode.decodeGeneration(blob: generation(input: 10, seconds: 1_900_000_000), stepBlob: nil))
        XCTAssertEqual(ok.inputTokens, 15)
        XCTAssertEqual(ok.timestampSeconds, 1_900_000_000)
        XCTAssertNil(ProtoDecode.decodeGeneration(blob: generation(input: .max, seconds: 1_900_000_000), stepBlob: nil))
        XCTAssertNil(ProtoDecode.decodeGeneration(blob: generation(input: 10, seconds: .max), stepBlob: nil))
        XCTAssertNil(ProtoDecode.decodeGeneration(blob: varint(.max), stepBlob: nil), "huge field number")
        XCTAssertNil(ProtoDecode.decodeGeneration(blob: varint(1 << 3 | 2) + varint(.max), stepBlob: nil), "huge length")
    }
}
