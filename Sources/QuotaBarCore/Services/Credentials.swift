import Foundation

/// Read-only access to credentials that official tools already stored. Never writes anything.
public protocol CredentialSource: Sendable {
    func keychain(service: String, account: String?) -> String?
    func file(_ path: String) -> Data?
    func env(_ key: String) -> String?
}

public struct SystemCredentialSource: CredentialSource {
    public init() {}

    /// Uses `/usr/bin/security` so an unsigned/ad-hoc app can read items after the user clicks "Always Allow".
    public func keychain(service: String, account: String?) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        var args = ["find-generic-password", "-s", service]
        if let account { args += ["-a", account] }
        p.arguments = args + ["-w"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        let s = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    public func file(_ path: String) -> Data? {
        try? Data(contentsOf: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
    }

    public func env(_ key: String) -> String? {
        ProcessInfo.processInfo.environment[key]
    }
}

// MARK: - Parsing helpers

enum Parse {
    static func object(_ data: Data?) -> [String: Any]? {
        data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    static func object(_ text: String?) -> [String: Any]? {
        object(text.map { Data($0.utf8) })
    }

    static func number(_ v: Any?) -> Double? {
        let n: Double? = switch v {
        case let n as NSNumber: n.doubleValue
        case let s as String: Double(s)
        default: nil
        }
        // NaN, infinity and absurd sizes would crash later conversions to Int.
        return n.flatMap { abs($0) < 1e15 ? $0 : nil }
    }

    static let maxTokens = 1 << 40

    /// A token count from a local log: `missing` when there is none, nil when no single reply can have used that many.
    /// Adding such numbers up would overflow and crash, so callers skip the whole entry.
    static func tokens(_ v: Any?, missing: Int = 0) -> Int? {
        guard let n = v as? NSNumber else { return missing }
        return n.doubleValue >= 0 && n.doubleValue < Double(maxTokens) ? n.intValue : nil
    }

    private static let isoFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let isoWhole = Date.ISO8601FormatStyle()

    static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        // Runs once per log line; creating an ISO8601DateFormatter here took most of the scan time.
        return (try? isoFractional.parse(s)) ?? (try? isoWhole.parse(s))
    }
}
