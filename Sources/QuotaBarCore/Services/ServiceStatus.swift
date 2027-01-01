import Foundation

/// Trouble the vendor itself reports for a service the user's tool depends on.
public struct ServiceIncident: Equatable, Sendable {
    /// Ordered by severity.
    public enum Level: Int, Sendable {
        case maintenance, degraded, partialOutage, majorOutage

        init?(status: String) {
            switch status {
            case "under_maintenance": self = .maintenance
            case "degraded_performance": self = .degraded
            case "partial_outage": self = .partialOutage
            case "major_outage": self = .majorOutage
            default: return nil // operational, or a status we don't know
            }
        }

        public var title: String {
            switch self {
            case .maintenance: L("維護中", "Maintenance")
            case .degraded: L("效能下降", "Degraded")
            case .partialOutage: L("部分中斷", "Partial outage")
            case .majorOutage: L("服務中斷", "Major outage")
            }
        }
    }

    public let service: String
    public let level: Level
}

/// Reads the vendors' public status pages. No credentials are sent and only our own wording is shown.
public enum ServiceStatus {
    struct Page {
        let host: String
        /// Component name on the page → label shown to the user. Other components (images, ads…) are ignored.
        let components: [String: String]
    }

    static func page(for id: ProviderID) -> Page? {
        switch id {
        case .claude: Page(host: "status.claude.com",
                           components: ["Claude Code": "Claude Code", "Claude API (api.anthropic.com)": "Claude API"])
        case .codex: Page(host: "status.openai.com", components: ["CLI": "Codex CLI", "Codex API": "Codex API"])
        case .antigravity, .opencode: nil
        }
    }

    public static func pageURL(for id: ProviderID) -> URL? {
        page(for: id).flatMap { URL(string: "https://\($0.host)") }
    }

    /// The worst incident among the relevant components; nil when all is well or the answer is unusable.
    static func incident(in json: [String: Any], page: Page) -> ServiceIncident? {
        (json["components"] as? [[String: Any]] ?? []).compactMap { c -> ServiceIncident? in
            guard let name = c["name"] as? String, let label = page.components[name],
                  let level = (c["status"] as? String).flatMap(ServiceIncident.Level.init(status:)) else { return nil }
            return ServiceIncident(service: label, level: level)
        }.max { $0.level.rawValue < $1.level.rawValue }
    }

    /// Shared: a URLSession with a delegate is never freed, so one per check would leak.
    private static let http = HTTPClient()

    /// nil also when the page can't be read: an unknown state is never shown as trouble.
    @Sendable public static func fetch(_ id: ProviderID) async -> ServiceIncident? {
        await fetch(id, http: http)
    }

    static func fetch(_ id: ProviderID, http: HTTPClient) async -> ServiceIncident? {
        guard let page = page(for: id), let url = URL(string: "https://\(page.host)/api/v2/components.json") else { return nil }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        guard let result = try? await http.send(request), result.status == 200 else { return nil }
        return incident(in: result.json, page: page)
    }
}
