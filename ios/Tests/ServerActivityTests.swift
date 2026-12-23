import ActivityKit
import XCTest
@testable import Codeg

private final class ActivityIndexStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let host = url.host!
        if host == "offline.invalid" {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let ok = request.value(forHTTPHeaderField: "Authorization") == "Bearer test-\(host)"
        let data = try! JSONSerialization.data(withJSONObject: [["sessionId": "270", "turnId": "turn-1",
            "state": "running", "updatedAt": Int64(Date().timeIntervalSince1970 * 1000), "sessionTitle": host]])
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: ok ? 200 : 401,
            httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class ServerActivityTests: XCTestCase {
    @MainActor
    func testRemoteInventoryAndForegroundBannerUseCompositeIdentity() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ActivityIndexStub.self]
        let first = UUID(), second = UUID(), offline = UUID()
        let suite = first.uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let coordinator = ActivityCoordinator(emit: { _, _, _ in }, session: URLSession(configuration: config), defaults: defaults,
            presentation: { (active: true, unlocked: true) })
        coordinator.isLiveActivityEnabled = true
        defer { coordinator.reset(); defaults.removePersistentDomain(forName: suite) }
        coordinator.selectActivity(serverId: first, sessionId: "270")
        coordinator.setVisibleSessionId("270", serverId: first)
        var banners: [String] = []
        coordinator.onForegroundBanner = { server, _, _, _, _, _ in banners.append(server) }
        let configs: [[String: Any]] = [(first,"one.invalid"), (second,"two.invalid"), (offline,"offline.invalid")].map { id, host in
            ["serverId": id.uuidString, "baseURL": "https://\(host)", "token": "test-\(host)", "name": host]
        }
        coordinator.configureServers(configs)
        let ids = Set([first.uuidString, second.uuidString])
        func cards() -> [Activity<CodegActivityAttributes>] {
            Activity<CodegActivityAttributes>.activities.filter { ids.contains($0.attributes.serverId) }
        }
        for _ in 0..<50 {
            if cards().count == 2 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(Set(cards().map { $0.attributes.serverId }), ids)
        for id in [first, second] {
            coordinator.handle("activity.update", id: "event", payload: ["sessionId": "270", "serverId": id.uuidString,
                "turnId": "turn-1", "state": "waiting", "pendingRequestId": "q1", "phaseLabel": "智能体询问",
                "updatedAt": NSNumber(value: Int64(Date().timeIntervalSince1970 * 1000) + 100)])
        }
        await coordinator.flushPendingUpdates()
        XCTAssertEqual(banners, [second.uuidString])
        coordinator.configureServers([configs[0]])
        for _ in 0..<30 {
            if cards().count == 1 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(cards().map { $0.attributes.serverId }, [first.uuidString])
    }
}
