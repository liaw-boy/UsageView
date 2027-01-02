import CommonCrypto
import Foundation
import Security

/// Borrows the Claude desktop app's current access token while the command line login is expired or missing.
/// Opt-in and read-only: the refresh token is never looked at, because using it would sign the desktop app out.
public struct ClaudeDesktopLogin: Sendable {
    public static let settingKey = "claudeDesktopLogin"
    static let configPath = "~/Library/Application Support/Claude/config.json"
    private static let apiHost = "https://api.anthropic.com"
    /// Claude's own login; the cache can also hold narrower leftovers of older ones.
    private static let productionClient = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"

    let credentials: CredentialSource
    /// Gets whether macOS may ask the user for permission.
    let safeStorageKey: @Sendable (Bool) -> Data?

    init(credentials: CredentialSource, safeStorageKey: @escaping @Sendable (Bool) -> Data? = SafeStorageKey.read) {
        self.credentials = credentials
        self.safeStorageKey = safeStorageKey
    }

    /// Nil when the login can be used, else what to tell the user. Ask for keychain access only when they turn the setting on.
    public static func problem(mayAsk: Bool) -> Bilingual? {
        ClaudeDesktopLogin(credentials: SystemCredentialSource()).problem(mayAsk: mayAsk)
    }

    func problem(mayAsk: Bool) -> Bilingual? {
        guard let config = Parse.object(credentials.file(Self.configPath)),
              config["oauth:tokenCacheV2"] is String || config["oauth:tokenCache"] is String
        else { return Bilingual(L("找不到桌面版 Claude 的登入，請先在桌面版登入。", "No Claude desktop sign-in found. Sign in to the desktop app first.")) }
        guard let cli = commandLineAccount() else { return Bilingual(L("找不到終端機版 Claude 的帳號，請先執行一次 claude 登入。", "No Claude Code account found. Run claude once and sign in.")) }
        guard Self.uses(config, cli.user) else { return Bilingual(L("桌面版與終端機版 Claude 不是同一個帳號，無法使用。", "The desktop app and Claude Code use different accounts, so this can't be used.")) }
        guard let key = safeStorageKey(mayAsk) else {
            return mayAsk ? Bilingual(L("沒有取得鑰匙圈授權，未開啟。", "Keychain access was not granted, so this stays off.")) : Bilingual(L("鑰匙圈授權已失效，請關閉再開啟，並選「永遠允許」。", "Keychain access has expired. Turn this off and on again, then choose “Always Allow”."))
        }
        // An expired login is fine here: the desktop app renews it.
        return Self.select(entries(config, key: key), user: cli.user, organization: cli.organization, now: .distantPast) == nil
            ? Bilingual(L("桌面版 Claude 沒有可查詢額度的登入。", "The Claude desktop sign-in can't read your quota.")) : nil
    }

    /// Never asks the user for anything: without permission there is simply no login.
    func login(now: Date = Date()) -> ClaudeLogin? {
        guard let config = Parse.object(credentials.file(Self.configPath)), let account = commandLineAccount(),
              Self.uses(config, account.user), let key = safeStorageKey(false) else { return nil }
        return Self.select(entries(config, key: key), user: account.user, organization: account.organization, now: now)
    }

    private func commandLineAccount() -> (user: String, organization: String)? {
        let base = credentials.env("CLAUDE_CONFIG_DIR") ?? "~"
        guard let cli = Parse.object(credentials.file(base + "/.claude.json"))?["oauthAccount"] as? [String: Any],
              let user = (cli["accountUuid"] as? String)?.lowercased(), !user.isEmpty,
              let organization = (cli["organizationUuid"] as? String)?.lowercased(), !organization.isEmpty else { return nil }
        return (user, organization)
    }

    /// Never show someone else's quota.
    private static func uses(_ config: [String: Any], _ user: String) -> Bool {
        (config["lastKnownAccountUuid"] as? String)?.lowercased() == user
    }

    /// Later caches win, so the older format comes first.
    private func entries(_ config: [String: Any], key: Data) -> [[String: Any]] {
        ["oauth:tokenCache", "oauth:tokenCacheV2"].compactMap { name in
            (config[name] as? String).flatMap { Data(base64Encoded: $0) }
                .flatMap { Self.decrypt($0, key: key) }.flatMap { Parse.object($0) }
        }
    }

    /// Cache keys look like `[acct:<user>|]<client>:<organization>:https://api.anthropic.com:<scopes>`.
    /// Without `acct:` nothing says whose entry it is, so those count only while the desktop app names no owners at all:
    /// a colleague's login can share the organization. A null entry marks a deleted login.
    static func select(_ caches: [[String: Any]], user: String, organization: String, now: Date) -> ClaudeLogin? {
        let merged = caches.reduce(into: [String: Any]()) { all, cache in
            for (key, entry) in cache { all[key.lowercased()] = entry }
        }
        let prefix = merged.keys.contains { $0.hasPrefix("acct:") } ? "acct:\(user)|" : ""
        let logins = merged.compactMap { rawKey, entry -> (login: ClaudeLogin, rank: (Int, Int, Date))? in
            guard rawKey.hasPrefix(prefix) else { return nil }
            let key = rawKey.dropFirst(prefix.count)
            guard let marker = key.range(of: ":\(organization):\(apiHost):"), let entry = entry as? [String: Any],
                  let token = entry["token"] as? String, !token.isEmpty,
                  let expiry = Parse.number(entry["expiresAt"]) else { return nil }
            let scopes = key[marker.upperBound...].split(separator: " ").map(String.init)
            let expiresAt = Date(timeIntervalSince1970: expiry / 1000)
            guard scopes.contains(ClaudeMapper.usageScope), expiresAt > now.addingTimeInterval(120) else { return nil }
            let plan = ClaudeMapper.formatPlan(subscriptionType: entry["subscriptionType"] as? String,
                                               rateLimitTier: entry["rateLimitTier"] as? String)
            return ((token, plan, scopes, expiresAt),
                    (scopes.contains("user:inference") ? 1 : 0, key[..<marker.lowerBound] == productionClient ? 1 : 0, expiresAt))
        }
        return logins.max { $0.rank < $1.rank }?.login
    }

    /// Chromium's macOS format: "v10", then AES-128-CBC with an IV of 16 spaces.
    static func decrypt(_ stored: Data, key: Data) -> Data? {
        guard stored.starts(with: Data("v10".utf8)), key.count == kCCKeySizeAES128 else { return nil }
        let input = [UInt8](stored.dropFirst(3)), iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        var output = [UInt8](repeating: 0, count: input.count + kCCBlockSizeAES128)
        var length = 0
        let status = CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                             [UInt8](key), key.count, iv, input, input.count, &output, output.count, &length)
        return status == kCCSuccess ? Data(output.prefix(length)) : nil
    }

    static func deriveKey(password: Data) -> Data? {
        let salt = Array("saltysalt".utf8)
        var key = [UInt8](repeating: 0, count: kCCKeySizeAES128)
        let status = password.withUnsafeBytes {
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), $0.bindMemory(to: Int8.self).baseAddress, password.count,
                                 salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003, &key, key.count)
        }
        return status == kCCSuccess ? Data(key) : nil
    }
}

/// Reads the desktop app's key inside this app, not through `/usr/bin/security`: allowing that tool would let every program read it.
enum SafeStorageKey {
    /// Held while macOS may be asking the user, so the main thread must never wait for it.
    private static let keychainLock = NSLock()
    /// Guards the two values below, only for a moment.
    private static let cacheLock = NSLock()
    private static var cached: Data?
    private static var forgotten = 0

    @Sendable static func read(mayAsk: Bool) -> Data? {
        // Never wait behind a permission dialog the user hasn't answered yet, and never queue a second one.
        // Two silent reads may meet, so give the other one a moment.
        guard keychainLock.lock(before: Date(timeIntervalSinceNow: mayAsk ? 0 : 1)) else { return nil }
        defer { keychainLock.unlock() }
        let (known, generation) = cacheLock.withLock { (cached, forgotten) }
        if !mayAsk, let known { return known }
        // `LAContext.interactionNotAllowed` doesn't stop this prompt; only this process-wide switch does.
        SecKeychainSetUserInteractionAllowed(mayAsk)
        defer { SecKeychainSetUserInteractionAllowed(true) }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "Claude Safe Storage",
                                    kSecAttrAccount as String: "Claude Key",
                                    kSecReturnData as String: true]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let password = result as? Data
        else { return nil }
        let key = ClaudeDesktopLogin.deriveKey(password: password)
        // Turned off while reading: don't bring the key back.
        cacheLock.withLock {
            if forgotten == generation, mayAsk || UserDefaults.standard.bool(forKey: ClaudeDesktopLogin.settingKey) { cached = key }
        }
        return key
    }

    static func forget() {
        cacheLock.withLock {
            cached = nil
            forgotten += 1
        }
    }
}
