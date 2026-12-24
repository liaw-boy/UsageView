import Foundation
import XCTest
@testable import QuotaBarCore

final class JSONCTextTests: XCTestCase {

    func testParsesCommentsAndTrailingCommas() throws {
        let text = """
        {
          // leading comment
          "a": 1, /* inline */
          "b": { "c": "x// not a comment", },
        }
        """
        let obj = try XCTUnwrap(JSONCText.object(text))
        XCTAssertEqual(obj["a"] as? Int, 1)
        XCTAssertEqual((obj["b"] as? [String: Any])?["c"] as? String, "x// not a comment")
    }

    func testRemovingNestedKeyKeepsCommentsOrderAndSiblings() throws {
        let text = """
        {
          "$schema": "https://opencode.ai/config.json",
          // keep this comment
          "mcp": {
            "servers": {
              "keep": { "type": "local", "command": ["npx", "a"] },
              "drop": {
                "type": "remote",
                "url": "https://e.com/mcp"
              }
            }
          },
          "model": "anthropic/x"
        }
        """
        let out = try JSONCText.removingKey(path: ["mcp", "servers", "drop"], in: text)
        XCTAssertFalse(out.contains("drop"))
        XCTAssertTrue(out.contains("// keep this comment"))
        XCTAssertTrue(out.contains("\"keep\""))
        XCTAssertTrue(out.contains("\"model\": \"anthropic/x\""))
        // Still valid and structurally correct
        let obj = try XCTUnwrap(JSONCText.object(out))
        let servers = try XCTUnwrap((obj["mcp"] as? [String: Any])?["servers"] as? [String: Any])
        XCTAssertEqual(Array(servers.keys), ["keep"])
    }

    func testRemovingFirstKeyLeavesValidJSON() throws {
        let text = #"{"mcp":{"servers":{"a":{"type":"local"},"b":{"type":"remote"}}}}"#
        let out = try JSONCText.removingKey(path: ["mcp", "servers", "a"], in: text)
        let servers = try XCTUnwrap((JSONCText.object(out)?["mcp"] as? [String: Any])?["servers"] as? [String: Any])
        XCTAssertEqual(Array(servers.keys), ["b"])
    }

    func testRemovingOnlyKeyLeavesEmptyObject() throws {
        let text = #"{"mcp":{"servers":{"only":{"type":"local"}}}}"#
        let out = try JSONCText.removingKey(path: ["mcp", "servers", "only"], in: text)
        let servers = try XCTUnwrap((JSONCText.object(out)?["mcp"] as? [String: Any])?["servers"] as? [String: Any])
        XCTAssertTrue(servers.isEmpty)
    }

    func testRemovingLegacyTopLevelShape() throws {
        let text = #"{"mcp":{"a":{"type":"local"},"b":{"type":"local"}}}"#
        let out = try JSONCText.removingKey(path: ["mcp", "b"], in: text)
        XCTAssertEqual(Array(try XCTUnwrap(JSONCText.object(out)?["mcp"] as? [String: Any]).keys), ["a"])
    }

    func testKeyLookalikesInsideStringsAreIgnored() throws {
        let text = #"{"mcp":{"servers":{"a":{"note":"\"drop\": here"},"drop":{"type":"local"}}}}"#
        let out = try JSONCText.removingKey(path: ["mcp", "servers", "drop"], in: text)
        let servers = try XCTUnwrap((JSONCText.object(out)?["mcp"] as? [String: Any])?["servers"] as? [String: Any])
        XCTAssertEqual(Array(servers.keys), ["a"])
        XCTAssertTrue(out.contains(#"\"drop\": here"#))
    }

    func testRemovingTheLastKeyKeepsOtherComments() throws {
        func removing(_ text: String) throws -> String {
            let out = try JSONCText.removingKey(path: ["drop"], in: text)
            XCTAssertNotNil(JSONCText.object(out), out)
            return out
        }
        XCTAssertEqual(try removing("{\n  \"a\": 1, // about a\n  \"drop\": 2 // about drop\n}"), "{\n  \"a\": 1 // about a\n}")
        XCTAssertEqual(try removing("{\n  \"a\": 1,\n  // heading\n  \"drop\": 2\n}"), "{\n  \"a\": 1\n  // heading\n}")
        XCTAssertEqual(try removing("{\n  \"a\": 1,\n  \"drop\": 2\n}"), "{\n  \"a\": 1\n}")
        XCTAssertEqual(try removing("{\"a\": 1, \"drop\": 2}"), "{\"a\": 1}")
        // Block comments over several lines, ending or starting on the entry's own line.
        XCTAssertTrue(try removing("{\n  \"a\": 1,\n  /* two\n  lines */ \"drop\": 2\n}").contains("/* two\n  lines */"))
        XCTAssertThrowsError(try removing("{\n  \"a\": 1,\n  \"drop\": 2, /* x */ /* two\n  lines */\n  \"b\": 3\n}"), "refused rather than broken")
        XCTAssertTrue(try removing("{\n  \"drop\": 2, /* two\n  lines */\n  \"a\": 1\n}").contains("/* two\n  lines */"))
    }

    func testMissingKeyThrowsAndMalformedThrows() {
        XCTAssertThrowsError(try JSONCText.removingKey(path: ["mcp", "servers", "nope"], in: #"{"mcp":{"servers":{}}}"#))
        XCTAssertThrowsError(try JSONCText.removingKey(path: ["mcp"], in: "{ not json"))
    }

    func testLineCommentsInWindowsLineEndingFiles() throws {
        let text = "{\r\n  // servers\r\n  \"mcp\": {\r\n    \"demo\": { \"type\": \"local\" },\r\n    \"other\": {}\r\n  }\r\n}\r\n"
        XCTAssertNotNil(JSONCText.object(text)?["mcp"])
        XCTAssertEqual(try JSONCText.removingKey(path: ["mcp", "demo"], in: text),
                       "{\r\n  // servers\r\n  \"mcp\": {\r\n    \"other\": {}\r\n  }\r\n}\r\n")
    }
}
