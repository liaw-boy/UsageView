import CommonCrypto
import Foundation
import XCTest
@testable import QuotaBarCore

private let user = "11111111-1111-4111-8111-111111111111"
private let organization = "22222222-2222-4222-8222-222222222222"
private let production = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
private let otherClient = "33333333-3333-4333-8333-333333333333"
private let full = "user:inference user:profile"
private let password = Data("demo-password".utf8)

private struct Files: CredentialSource {
    var files: [String: [String: Any]]
    func keychain(service: String, account: String?) -> String? { nil }
    func file(_ path: String) -> Data? { files[path].flatMap { try? JSONSerialization.data(withJSONObject: $0) } }
    func env(_ key: String) -> String? { nil }
}

private final class RecordingFiles: CredentialSource, @unchecked Sendable {
    private(set) var paths: [String] = []
    func keychain(service: String, account: String?) -> String? { nil }
    func file(_ path: String) -> Data? { paths.append(path); return nil }
    func env(_ key: String) -> String? { nil }
}

extension Files: @unchecked Sendable {}

private final class Transport: HTTPTransport, @unchecked Sendable {
    private(set) var tokens: [String?] = []
    let rejected: String?
    init(rejected: String? = nil) { self.rejected = rejected }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        tokens.append(request.value(forHTTPHeaderField: "Authorization"))
        return (Data(#"{"five_hour":{"utilization":7}}"#.utf8),
                HTTPURLResponse(url: request.url!, statusCode: tokens.last == rejected ? 401 : 200, httpVersion: nil, headerFields: nil)!)
    }
}

final class ClaudeDesktopLoginTests: XCTestCase {
    override class func setUp() { AppLanguage.isEnglish = false } // the expected texts are the Chinese ones

    private let now = Date()

    private func entry(_ token: String, expiresIn: TimeInterval = 3600) -> [String: Any] {
        ["token": token, "refreshToken": "must-not-be-used", "expiresAt": (now.timeIntervalSince1970 + expiresIn) * 1000,
         "subscriptionType": "max"]
    }

    private func key(client: String = production, org: String = organization, scopes: String = full, account: String? = nil) -> String {
        (account.map { "acct:\($0)|" } ?? "") + "\(client):\(org):https://api.anthropic.com:\(scopes)"
    }

    private func pick(_ caches: [String: Any]...) -> String? {
        ClaudeDesktopLogin.select(caches, user: user, organization: organization, now: now)?.accessToken
    }

    private func encrypted(_ object: [String: Any]) throws -> String {
        let input = [UInt8](try JSONSerialization.data(withJSONObject: object))
        let key = [UInt8](try XCTUnwrap(ClaudeDesktopLogin.deriveKey(password: password)))
        var output = [UInt8](repeating: 0, count: input.count + 16), length = 0
        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                key, key.count, [UInt8](repeating: 0x20, count: 16), input, input.count, &output, output.count, &length)
        return (Data("v10".utf8) + output.prefix(length)).base64EncodedString()
    }

    private func desktop(account: String = user, cache: String) -> Files {
        Files(files: [ClaudeDesktopLogin.configPath: ["lastKnownAccountUuid": account, "oauth:tokenCacheV2": cache],
                      "~/.claude.json": ["oauthAccount": ["accountUuid": user, "organizationUuid": organization]]])
    }

    func testKeyDerivationMatchesAnIndependentImplementation() {
        // python3 -c "import hashlib;print(hashlib.pbkdf2_hmac('sha1',b'demo-password',b'saltysalt',1003,16).hex())"
        XCTAssertEqual(ClaudeDesktopLogin.deriveKey(password: password)?.map { String(format: "%02x", $0) }.joined(), "044bde0f22081441149386df290631e8")
    }

    func testReadsTheEncryptedLoginOfTheSameAccountOnly() throws {
        let cache = try encrypted([key(account: user): entry("tok-desktop")])
        let read: @Sendable (Bool) -> Data? = { mayAsk in
            XCTAssertFalse(mayAsk, "a background read must never ask")
            return ClaudeDesktopLogin.deriveKey(password: password)
        }
        let login = ClaudeDesktopLogin(credentials: desktop(cache: cache), safeStorageKey: read).login()
        XCTAssertEqual(login?.accessToken, "tok-desktop")
        XCTAssertNotNil(login?.planName)
        XCTAssertNil(ClaudeDesktopLogin(credentials: desktop(account: otherClient, cache: cache), safeStorageKey: read).login())
    }

    func testDamagedDataOrMissingPermissionGivesNoLogin() throws {
        let good = try encrypted([key(): entry("tok-demo")])
        let rightKey: @Sendable (Bool) -> Data? = { _ in ClaudeDesktopLogin.deriveKey(password: password) }
        for cache in ["", "not base64!", Data("v10".utf8).base64EncodedString(), Data("v10short".utf8).base64EncodedString(),
                      Data("v11".utf8 + [UInt8](repeating: 1, count: 32)).base64EncodedString()] {
            XCTAssertNil(ClaudeDesktopLogin(credentials: desktop(cache: cache), safeStorageKey: rightKey).login(), cache)
        }
        XCTAssertNil(ClaudeDesktopLogin(credentials: desktop(cache: good), safeStorageKey: { _ in Data(repeating: 9, count: 16) }).login())
        let denied = ClaudeDesktopLogin(credentials: desktop(cache: good), safeStorageKey: { _ in nil })
        XCTAssertNil(denied.login())
        XCTAssertNotNil(denied.problem(mayAsk: true))
    }

    /// The switch must not turn on when it could never work.
    func testReportsWhyTheLoginCannotBeUsed() throws {
        func problem(_ files: Files, mayAsk: Bool = true) -> String? {
            ClaudeDesktopLogin(credentials: files, safeStorageKey: { asked in
                XCTAssertEqual(asked, mayAsk)
                return ClaudeDesktopLogin.deriveKey(password: password)
            }).problem(mayAsk: mayAsk)?.text
        }
        let good = try encrypted([key(): entry("tok-demo", expiresIn: -60)])
        XCTAssertNil(problem(desktop(cache: good)), "an expired login will be renewed by the desktop app")
        XCTAssertNil(problem(desktop(cache: good), mayAsk: false))
        XCTAssertEqual(problem(desktop(cache: try encrypted([key(org: otherClient): entry("tok-demo")])))?.contains("沒有可查詢額度"), true)
        XCTAssertEqual(problem(desktop(account: otherClient, cache: good))?.contains("不是同一個帳號"), true)
        var noAccount = desktop(cache: good)
        noAccount.files["~/.claude.json"] = [:]
        XCTAssertEqual(problem(noAccount)?.contains("找不到終端機版"), true)
        XCTAssertEqual(problem(Files(files: [:]))?.contains("找不到桌面版"), true)
    }

    /// Off means the desktop app's files are not even opened.
    func testCatalogReadsNothingFromTheDesktopAppWhileOff() async {
        XCTAssertFalse(UserDefaults.standard.bool(forKey: ClaudeDesktopLogin.settingKey))
        let files = RecordingFiles()
        let runtime = ProviderCatalog.all(http: HTTPClient(transport: Transport()), credentials: files).first { $0.id == .claude }
        _ = try? await runtime?.fetchResult()
        XCTAssertTrue(files.paths.contains("~/.claude/.credentials.json"))
        XCTAssertFalse(files.paths.contains(ClaudeDesktopLogin.configPath))
    }

    func testALoginRevokedEarlyAlsoFallsBackOnce() async throws {
        let files = Files(files: ["~/.claude/.credentials.json": ["claudeAiOauth": ["accessToken": "tok-cli"]]])
        let transport = Transport(rejected: "Bearer tok-cli")
        let http = HTTPClient(transport: transport)
        _ = try await ClaudeRuntime(http: http, credentials: files, desktopLogin: { ("tok-desktop", nil, nil, nil) }).fetchResult()
        XCTAssertEqual(transport.tokens, ["Bearer tok-cli", "Bearer tok-desktop"])
        do {
            _ = try await ClaudeRuntime(http: http, credentials: files, desktopLogin: { ("tok-cli", nil, nil, nil) }).fetchResult()
            XCTFail("the same rejected token must not be sent again")
        } catch { XCTAssertEqual(error as? ProviderError, .unauthorized(Bilingual(ClaudeMapper.expiredTokenMessage))) }
        XCTAssertEqual(transport.tokens.count, 3)
    }

    func testSkipsExpiredForeignAndUnusableEntries() {
        XCTAssertNil(pick([key(): entry("expired", expiresIn: 60)]))
        XCTAssertNil(pick([key(org: otherClient): entry("other-organization")]))
        XCTAssertNil(pick([key(account: otherClient): entry("other-account")]))
        XCTAssertNil(pick([key(scopes: "user:inference"): entry("no-usage-scope")]))
        XCTAssertNil(pick(["": entry("x"), "acct:": entry("y"), key(): "text", key(client: otherClient): ["token": ""]]))
    }

    func testPrefersTheCurrentLogin() {
        XCTAssertEqual(pick([key(): entry("main"), key(client: otherClient): entry("other", expiresIn: 9000),
                             key(scopes: "user:profile"): entry("narrow", expiresIn: 9000)]), "main")
        XCTAssertEqual(pick([key(): entry("old", expiresIn: 9000), key(account: user): entry("scoped")]), "scoped")
        XCTAssertEqual(pick([key(): entry("v1", expiresIn: 9000)], [key(): entry("v2")]), "v2")
    }

    /// Two people of one organization on the same Mac: an entry that names no owner may be the other person's.
    func testIgnoresEntriesWithoutAnOwnerOnceOwnersAreNamed() {
        let colleague = key(scopes: "user:profile user:inference user:demo")
        XCTAssertEqual(pick([colleague: entry("colleague", expiresIn: 9000), key(account: user): entry("mine")]), "mine")
        XCTAssertNil(pick([colleague: entry("colleague")], [key(account: otherClient): entry("theirs")]))
    }

    func testADeletedLoginIsNotRevivedFromTheOlderCopy() {
        XCTAssertNil(pick([key(): entry("v1")], [key(account: user): NSNull()]))
        XCTAssertNil(pick([key(): entry("legacy"), key(account: user): NSNull()]))
    }

    /// The desktop login only fills in when the command line login can't be used.
    func testRuntimeFallsBackOnlyWhenNeeded() async throws {
        func runtime(_ expiresIn: TimeInterval?, _ transport: Transport, desktop: ClaudeLogin?) -> ClaudeRuntime {
            var files: [String: [String: Any]] = [:]
            if let expiresIn {
                files["~/.claude/.credentials.json"] = ["claudeAiOauth": [
                    "accessToken": "tok-cli", "expiresAt": (Date().timeIntervalSince1970 + expiresIn) * 1000]]
            }
            return ClaudeRuntime(http: HTTPClient(transport: transport), credentials: Files(files: files), desktopLogin: { desktop })
        }
        let borrowed: ClaudeLogin = ("tok-desktop", "Max", nil, nil)
        for (expiresIn, expected) in [(3600, "Bearer tok-cli"), (-60, "Bearer tok-desktop"), (nil, "Bearer tok-desktop")] as [(TimeInterval?, String)] {
            let transport = Transport()
            _ = try await runtime(expiresIn, transport, desktop: borrowed).fetchResult()
            XCTAssertEqual(transport.tokens, [expected])
        }
        let transport = Transport()
        do {
            _ = try await runtime(-60, transport, desktop: nil).fetchResult()
            XCTFail("an expired login must not be used")
        } catch { XCTAssertEqual(error as? ProviderError, .unauthorized(Bilingual(ClaudeMapper.expiredTokenMessage))) }
        XCTAssertEqual(transport.tokens, [])
    }

    @MainActor
    func testOffByDefault() {
        XCTAssertFalse(SettingsStore(defaults: MemoryDefaults()).claudeDesktopLogin)
    }
}
