import Foundation
import XCTest
@testable import QuotaBarCore

private final class StatusTransport: HTTPTransport, @unchecked Sendable {
    let status: Int
    let body: String
    private(set) var requests: [URLRequest] = []
    init(status: Int = 200, body: String) { self.status = status; self.body = body }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

private actor FakePages {
    var answer: ServiceIncident?
    private(set) var asked: [ProviderID] = []
    init(_ answer: ServiceIncident?) { self.answer = answer }
    func set(_ a: ServiceIncident?) { answer = a }
    func ask(_ id: ProviderID) -> ServiceIncident? { asked.append(id); return answer }
}

private struct IdleRuntime: ProviderRuntime {
    let id: ProviderID
    func fetch() async throws -> [MetricLine] { throw ProviderError.parse }
}

final class ServiceStatusTests: XCTestCase {
    private func codex(_ components: String, status: Int = 200) async -> (ServiceIncident?, StatusTransport) {
        let t = StatusTransport(status: status, body: #"{"components":[\#(components)]}"#)
        return (await ServiceStatus.fetch(.codex, http: HTTPClient(transport: t)), t)
    }

    func testOnlyRelevantComponentsCountAndTheWorstWins() async {
        let (unrelated, transport) = await codex(#"{"name":"Images","status":"major_outage"},{"name":"CLI","status":"operational"}"#)
        XCTAssertNil(unrelated)
        XCTAssertEqual(transport.requests.first?.url?.absoluteString, "https://status.openai.com/api/v2/components.json")
        XCTAssertNil(transport.requests.first?.value(forHTTPHeaderField: "Authorization"))

        // The real page lists some names twice.
        let (worst, _) = await codex(#"{"name":"CLI","status":"degraded_performance"},{"name":"CLI","status":"operational"},{"name":"Codex API","status":"partial_outage"}"#)
        XCTAssertEqual(worst, ServiceIncident(service: "Codex API", level: .partialOutage))
    }

    func testUnusableAnswersAreNotIncidents() async {
        for body in [#"{"name":"CLI","status":"on_fire"}"#, #"{"name":"CLI"}"#, #"{"name":"CLI","status":3}"#, "garbage", ""] {
            let (incident, _) = await codex(body)
            XCTAssertNil(incident, body)
        }
        let (failed, _) = await codex(#"{"name":"CLI","status":"major_outage"}"#, status: 503)
        XCTAssertNil(failed)
    }

    func testProvidersWithoutAPageSendNothing() async {
        let t = StatusTransport(body: "{}")
        for id in [ProviderID.antigravity, .opencode] {
            let incident = await ServiceStatus.fetch(id, http: HTTPClient(transport: t))
            XCTAssertNil(incident)
        }
        XCTAssertTrue(t.requests.isEmpty)
    }

    @MainActor
    func testStoreChecksOnItsOwnIntervalAndDropsWhatItCannotConfirm() async {
        let suite = "service-status-\(UUID().uuidString)"
        let settings = SettingsStore(defaults: UserDefaults(suiteName: suite)!)
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        settings.trackedProviders = [.claude]
        let incident = ServiceIncident(service: "Claude Code", level: .degraded)
        let pages = FakePages(incident)
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).json")
        let store = SnapshotStore(runtimes: [IdleRuntime(id: .claude), IdleRuntime(id: .codex)], settings: settings, cacheURL: cache,
                                  fetchIncident: { await pages.ask($0) })
        let start = Date()

        await store.refreshServiceStatus(now: start)
        XCTAssertEqual(store.serviceIncidents, [.claude: incident])
        await store.refreshServiceStatus(now: start.addingTimeInterval(60))
        var asked = await pages.asked
        XCTAssertEqual(asked, [.claude], "tracked providers only, once per interval")

        await pages.set(nil)
        await store.refreshServiceStatus(now: start.addingTimeInterval(301))
        XCTAssertEqual(store.serviceIncidents, [:], "resolved")

        await pages.set(incident)
        await store.refreshServiceStatus(now: start.addingTimeInterval(700))
        store.networkChanged(online: false)
        XCTAssertEqual(store.serviceIncidents, [:], "offline")
        await store.refreshServiceStatus(now: start.addingTimeInterval(1400))
        asked = await pages.asked
        XCTAssertEqual(asked.count, 3, "no request while offline")
    }

    @MainActor
    func testSwitchingOffClearsIncidentsAndStopsRequests() async {
        let suite = "service-status-\(UUID().uuidString)"
        let settings = SettingsStore(defaults: UserDefaults(suiteName: suite)!)
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        settings.trackedProviders = [.claude]
        let pages = FakePages(ServiceIncident(service: "Claude Code", level: .majorOutage))
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).json")
        let store = SnapshotStore(runtimes: [IdleRuntime(id: .claude)], settings: settings, cacheURL: cache,
                                  fetchIncident: { await pages.ask($0) })
        await store.refreshServiceStatus()
        XCTAssertEqual(store.serviceIncidents.count, 1)
        settings.serviceStatusEnabled = false
        await store.refreshServiceStatus(now: Date().addingTimeInterval(3600))
        XCTAssertEqual(store.serviceIncidents, [:])
        let asked = await pages.asked
        XCTAssertEqual(asked.count, 1)
    }

    @MainActor
    func testAnswerArrivingAfterGoingOfflineIsDropped() async {
        let suite = "service-status-\(UUID().uuidString)"
        let settings = SettingsStore(defaults: UserDefaults(suiteName: suite)!)
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        settings.trackedProviders = [.claude]
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).json")
        final class Box: @unchecked Sendable { weak var store: SnapshotStore? }
        let box = Box()
        let store = SnapshotStore(runtimes: [IdleRuntime(id: .claude)], settings: settings, cacheURL: cache, fetchIncident: { _ in
            await box.store?.networkChanged(online: false)
            return ServiceIncident(service: "Claude Code", level: .degraded)
        })
        box.store = store
        await store.refreshServiceStatus()
        XCTAssertEqual(store.serviceIncidents, [:])
    }
}
