import Foundation
import XCTest
@testable import QuotaBarCore

private struct FakeCredentials: CredentialSource {
    let json: String
    init(oauth: [String: Any]) {
        json = String(decoding: try! JSONSerialization.data(withJSONObject: ["claudeAiOauth": oauth]), as: UTF8.self)
    }
    func keychain(service: String, account: String?) -> String? { json }
    func file(_ path: String) -> Data? { nil }
    func env(_ key: String) -> String? { nil }
}

private final class RenewableCredentials: CredentialSource, @unchecked Sendable {
    var current: FakeCredentials
    init(_ current: FakeCredentials) { self.current = current }
    func keychain(service: String, account: String?) -> String? { current.json }
    func file(_ path: String) -> Data? { nil }
    func env(_ key: String) -> String? { nil }
}

private final class FakeTransport: HTTPTransport, @unchecked Sendable {
    let status: Int
    let body: String
    private(set) var calls = 0
    init(status: Int, body: String) { self.status = status; self.body = body }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        calls += 1
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

final class ClaudeAvailabilityTests: XCTestCase {
    private func run(oauth: [String: Any], status: Int = 200, body: String = "{}") async -> (Error?, Int) {
        let transport = FakeTransport(status: status, body: body)
        let runtime = ClaudeRuntime(http: HTTPClient(transport: transport), credentials: FakeCredentials(oauth: oauth))
        do {
            _ = try await runtime.fetchResult()
            return (nil, transport.calls)
        } catch {
            return (error, transport.calls)
        }
    }

    func testTokenWithoutUsageScopeIsNotSentToTheAPI() async {
        let (error, calls) = await run(oauth: ["accessToken": "tok-demo", "scopes": ["user:inference"]])
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(error as? ProviderError, .notAvailable(Bilingual(ClaudeMapper.missingScopeMessage)))
    }

    func testMissingScopesListStillQueries() async {
        let (error, calls) = await run(oauth: ["accessToken": "tok-demo"],
                                       body: #"{"five_hour":{"utilization":12},"seven_day":{"utilization":3}}"#)
        XCTAssertEqual(calls, 1)
        XCTAssertNil(error)
    }

    func testEmptyOrMalformedScopesStillQuery() async {
        let ok = #"{"five_hour":{"utilization":1}}"#
        for scopes in [[], "user:inference user:profile"] as [Any] {
            let (error, calls) = await run(oauth: ["accessToken": "tok-demo", "scopes": scopes], body: ok)
            XCTAssertEqual(calls, 1)
            XCTAssertNil(error)
        }
    }

    func testExpiredTokenIsNotSentToTheAPI() async {
        let past = (Date().timeIntervalSince1970 - 60) * 1000
        let (error, calls) = await run(oauth: ["accessToken": "tok-demo", "expiresAt": past], status: 429)
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(error as? ProviderError, .unauthorized(Bilingual(ClaudeMapper.expiredTokenMessage)))
    }

    func testValidOrUnreadableExpiryStillQueries() async {
        let future = (Date().timeIntervalSince1970 + 3600) * 1000
        for expiry in [future, future / 1000, 0, "soon", NSNull()] as [Any] {
            let (error, calls) = await run(oauth: ["accessToken": "tok-demo", "expiresAt": expiry],
                                           body: #"{"five_hour":{"utilization":1}}"#)
            XCTAssertEqual(calls, 1)
            XCTAssertNil(error)
        }
    }

    /// A manual refresh can hit the expired token while the cached numbers are still fresh.
    @MainActor
    func testRenewedTokenIsPickedUpWithoutWaitingForTheRefreshInterval() async throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        addTeardownBlock { try? FileManager.default.removeItem(at: cache) }
        try JSONEncoder().encode([ProviderSnapshot(provider: .claude, lines: [], fetchedAt: Date())]).write(to: cache)
        func login(expiresIn: TimeInterval) -> FakeCredentials {
            FakeCredentials(oauth: ["accessToken": "tok-demo",
                                    "expiresAt": (Date().timeIntervalSince1970 + expiresIn) * 1000])
        }
        let credentials = RenewableCredentials(login(expiresIn: -60))
        let transport = FakeTransport(status: 200, body: #"{"five_hour":{"utilization":7}}"#)
        let settings = SettingsStore(defaults: MemoryDefaults())
        settings.refreshMinutes = 30
        let store = SnapshotStore(runtimes: [ClaudeRuntime(http: HTTPClient(transport: transport), credentials: credentials)],
                                  settings: settings, cacheURL: cache, networkRestoreDelay: 0.05)

        await store.refresh(manual: true)
        let expired = try XCTUnwrap(store.states[.claude])
        XCTAssertEqual(expired.error, ClaudeMapper.expiredTokenMessage)
        XCTAssertFalse(store.shouldFetch(.claude, state: expired, manual: false, now: Date()))
        XCTAssertTrue(store.shouldFetch(.claude, state: expired, manual: false, now: Date().addingTimeInterval(61)))

        credentials.current = login(expiresIn: 3600)
        store.networkChanged(online: false)
        store.networkChanged(online: true) // ends the 60 s pause early
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(store.states[.claude]?.error)
        XCTAssertEqual(store.states[.claude]?.snapshot?.lines.first?.usedPercent, 7)
        XCTAssertEqual(transport.calls, 1)
    }

    func testNullSessionWindowWithOtherWindowStillShows() throws {
        let lines = try ClaudeMapper.map(["five_hour": NSNull(), "seven_day": ["utilization": 40]])
        XCTAssertEqual(lines.map(\.id), ["seven_day"])
    }

    func testFreeAccountWithNullWindowsIsNotAvailable() async {
        let (error, _) = await run(oauth: ["accessToken": "tok-demo", "scopes": ["user:inference", "user:profile"]],
                                   body: #"{"five_hour":null,"seven_day":null}"#)
        XCTAssertEqual(error as? ProviderError, .notAvailable(Bilingual(ClaudeMapper.noSubscriptionMessage)))
    }

    func testScopeDenied403IsNotAvailable() async {
        let body = #"{"type":"error","error":{"type":"permission_error","message":"OAuth token does not meet scope requirement user:profile"}}"#
        let (error, _) = await run(oauth: ["accessToken": "tok-demo"], status: 403, body: body)
        XCTAssertEqual(error as? ProviderError, .notAvailable(Bilingual(ClaudeMapper.missingScopeMessage)))
    }

    func testOther403StillMeansExpiredLogin() async {
        let (error, _) = await run(oauth: ["accessToken": "tok-demo"], status: 403, body: "{}")
        guard case .unauthorized = error as? ProviderError else { return XCTFail("\(String(describing: error))") }
    }

    func testUnrecognisedBodyIsStillAParseError() {
        XCTAssertThrowsError(try ClaudeMapper.map(["unexpected": 1])) { XCTAssertEqual($0 as? ProviderError, .parse) }
    }
}
