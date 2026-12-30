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

    @MainActor
    func testCrossServerClockSkewDoesNotDropLiveUpdatesAndEmitsSnapshots() async throws {
        let suite = "skew-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let coordinator = ActivityCoordinator(
            emit: { _, _, _ in },
            defaults: defaults,
            presentation: { (active: true, unlocked: true) }
        )
        defer { coordinator.reset(); defaults.removePersistentDomain(forName: suite) }

        let serverA = UUID()
        let serverB = UUID()
        coordinator.configureServers([
            ["serverId": serverA.uuidString, "baseURL": "https://a.invalid", "token": "tok-a", "name": "168"],
            ["serverId": serverB.uuidString, "baseURL": "https://b.invalid", "token": "tok-b", "name": "08"]
        ])

        var latestSnapshots: [LiveActivitySnapshot] = []
        coordinator.onSnapshotsChanged = { latestSnapshots = $0 }
        coordinator.retainChat(serverId: serverA, id: 10)
        coordinator.retainChat(serverId: serverB, id: 20)

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        // Server B emits a live update, then a later live update with slightly skewed wall clock;
        // coordinator's monotonic local revision must keep both sessions live and updating.
        coordinator.handle("activity.update", id: "a1", payload: [
            "serverId": serverA.uuidString,
            "sessionId": "10",
            "turnId": "turn-1",
            "state": CodegActivityState.running,
            "updatedAt": NSNumber(value: nowMs - 60_000),
            "sessionTitle": "主会话 A",
            "agentName": "Grok",
            "phaseLabel": "正在思考",
            "summaryText": "分析中"
        ])
        coordinator.handle("activity.update", id: "b1", payload: [
            "serverId": serverB.uuidString,
            "sessionId": "20",
            "turnId": "turn-1",
            "state": CodegActivityState.running,
            "updatedAt": NSNumber(value: nowMs + 60_000),
            "sessionTitle": "跨服会话 B",
            "agentName": "Codex",
            "phaseLabel": "正在执行工具",
            "summaryText": "读取配置"
        ])
        coordinator.handle("activity.update", id: "b2", payload: [
            "serverId": serverB.uuidString,
            "sessionId": "20",
            "turnId": "turn-1",
            "state": CodegActivityState.running,
            "updatedAt": NSNumber(value: nowMs),
            "sessionTitle": "跨服会话 B",
            "agentName": "Codex",
            "phaseLabel": "正在回复",
            "summaryText": "最新回复",
            "forceRefresh": true
        ])
        await coordinator.flushPendingUpdates()

        XCTAssertEqual(latestSnapshots.count, 2)
        let snapB = try XCTUnwrap(latestSnapshots.first { $0.serverId == serverB && $0.conversationId == 20 })
        XCTAssertEqual(snapB.sessionTitle, "跨服会话 B")
        XCTAssertEqual(snapB.serverName, "08")
        XCTAssertEqual(snapB.state.summaryText, "最新回复")
        XCTAssertEqual(snapB.state.phaseLabel, "正在回复")
    }

    func testLiveOverviewGroupingNestsChildSubagentsUnderParent() {
        let serverA = UUID()
        let serverB = UUID()
        func snap(server: UUID, id: Int, title: String) -> LiveActivitySnapshot {
            LiveActivitySnapshot(
                key: "\(server.uuidString.lowercased())|\(id)",
                serverId: server,
                serverName: server == serverA ? "168" : "08",
                sessionId: String(id),
                conversationId: id,
                sessionTitle: title,
                state: CodegActivityAttributes.ContentState(
                    turnId: "turn-1",
                    activityState: CodegActivityState.running,
                    updatedAt: 1000,
                    sessionTitle: title
                ),
                relevanceScore: 10
            )
        }

        let parentA = snap(server: serverA, id: 100, title: "主会话")
        let childA = snap(server: serverA, id: 101, title: "子代理任务")
        let otherServerSameId = snap(server: serverB, id: 101, title: "跨服同名子代理")
        let orphanChild = snap(server: serverB, id: 202, title: "独立运行子代理")

        let groups = LiveOverviewGrouping.build(items: [parentA, childA, otherServerSameId, orphanChild]) { item in
            if item.key == childA.key { return 100 }
            if item.key == otherServerSameId.key { return 100 } // parent 100 is on serverA, NOT serverB
            if item.key == orphanChild.key { return 999 }
            return nil
        }

        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(groups[0].primary.key, parentA.key)
        XCTAssertFalse(groups[0].isOrphanSubagent)
        XCTAssertEqual(groups[0].children.map(\.key), [childA.key])

        XCTAssertEqual(groups[1].primary.key, otherServerSameId.key)
        XCTAssertTrue(groups[1].isOrphanSubagent)
        XCTAssertEqual(groups[1].orphanParentId, 100)

        XCTAssertEqual(groups[2].primary.key, orphanChild.key)
        XCTAssertTrue(groups[2].isOrphanSubagent)
        XCTAssertEqual(groups[2].orphanParentId, 999)
    }
}
