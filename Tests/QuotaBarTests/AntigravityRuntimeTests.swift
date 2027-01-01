import Foundation
import XCTest
@testable import QuotaBarCore

private struct FakeLogin: CredentialSource {
    var access = "tok-demo", refresh: String?
    func keychain(service: String, account: String?) -> String? { nil }
    func file(_ path: String) -> Data? { path.hasSuffix("oauth-token") ? try? JSONSerialization.data(withJSONObject: ["access_token": access].merging(refresh.map { ["refresh_token": $0] } ?? [:]) { a, _ in a }) : nil }
    func env(_ key: String) -> String? { nil }
}

/// Answers the quota request per host; every other request gets an empty object.
private struct HostTransport: HTTPTransport {
    let quota: [String: (status: Int, remaining: Double)]
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        var status = 200, body = "{}"
        if url.path.hasSuffix("retrieveUserQuotaSummary"), let q = quota[url.host!] {
            status = q.status
            if status == 200 {
                body = #"{"groups":[{"displayName":"x","buckets":[{"bucketId":"gemini-weekly","remainingFraction":\#(q.remaining)}]}]}"#
            }
        }
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

final class AntigravityRuntimeTests: XCTestCase {
    override class func setUp() { AppLanguage.isEnglish = false } // the expected texts are the Chinese ones

    private let daily = "daily-cloudcode-pa.googleapis.com", main = "cloudcode-pa.googleapis.com"

    private func fetch(_ quota: [String: (status: Int, remaining: Double)]) async throws -> [MetricLine] {
        try await AntigravityRuntime(http: HTTPClient(transport: HostTransport(quota: quota)), credentials: FakeLogin()).fetch()
    }

    /// The hosts count usage separately, so one host alone can look untouched (0% used).
    func testOneHostFailingTemporarilyIsAnErrorNotZeroUsage() async {
        for (status, expected) in [(503, ProviderError.http(503)), (429, .rateLimited(retryAfter: nil))] {
            for (bad, good) in [(daily, main), (main, daily)] {
                do {
                    let lines = try await fetch([bad: (status, 0), good: (200, 1)])
                    XCTFail("\(bad) \(status) was shown as \(lines.map(\.usedPercent))% used")
                } catch { XCTAssertEqual(error as? ProviderError, expected) }
            }
        }
    }

    func testHostThatDoesNotServeTheAccountIsStillIgnored() async throws {
        let lines = try await fetch([daily: (404, 0), main: (200, 0.6)])
        XCTAssertEqual(lines.first?.usedPercent ?? 0, 40, accuracy: 0.001)
    }

    func testTemporaryRefreshFailureDoesNotAskForANewLogin() async {
        struct Busy: HTTPTransport {
            let status: Int
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
        }
        for (status, expected) in [(503, ProviderError.http(503)), (429, .rateLimited(retryAfter: nil)),
                                   (400, .unauthorized(Bilingual(L("Antigravity 登入已過期，請重新登入", "Antigravity sign-in expired. Please sign in again."))))] {
            let runtime = AntigravityRuntime(http: HTTPClient(transport: Busy(status: status)), credentials: FakeLogin())
            do {
                _ = try await runtime.refreshAccessToken("refresh-demo", clients: [("id-demo", "secret-demo")])
                XCTFail("HTTP \(status) should throw")
            } catch { XCTAssertEqual(error as? ProviderError, expected) }
        }
    }

    func testAnotherAccountNeverUsesThePreviousAccountsTokenOrPlan() async throws {
        /// Quota is only served to the account's own token; the plan names the token that asked.
        struct TwoAccounts: HTTPTransport {
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let token = request.value(forHTTPHeaderField: "Authorization") ?? ""
                let body = switch request.url!.lastPathComponent {
                case "token": #"{"access_token":"tok-first","expires_in":3600}"#
                case "v1internal:loadCodeAssist": #"{"paidTier":{"id":"\#(token.hasSuffix("first") ? "g1-ultra-tier" : "g1-pro-tier")"}}"#
                default: #"{"groups":[{"displayName":"x","buckets":[{"bucketId":"gemini-weekly","remainingFraction":\#(token.hasSuffix("first") ? 0.1 : 0.8)}]}]}"#
                }
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        func runtime(_ access: String, _ refresh: String) -> AntigravityRuntime {
            AntigravityRuntime(http: HTTPClient(transport: TwoAccounts()), credentials: FakeLogin(access: access, refresh: refresh))
        }
        let first = runtime("tok-old", "refresh-first")
        _ = try await first.refreshAccessToken("refresh-first", clients: [("id-demo", "secret-demo")])
        let before = try await first.fetchResult()
        XCTAssertEqual(before.lines.first?.usedPercent ?? 0, 90, accuracy: 0.001, "the refreshed token is reused")
        XCTAssertEqual(before.planName, "Ultra")

        let after = try await runtime("tok-second", "refresh-second").fetchResult()
        XCTAssertEqual(after.lines.first?.usedPercent ?? 0, 20, accuracy: 0.001)
        XCTAssertEqual(after.planName, "Pro")
    }
}
