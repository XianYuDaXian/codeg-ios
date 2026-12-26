import XCTest
@testable import Codeg

final class AssistantParityTests: XCTestCase {
    func testAssistantRoutesKeepWorkerAndBasePath() throws {
        for page in AssistantPage.allCases {
            let url = try XCTUnwrap(page.url(base: "https://example.invalid/codeg/", bot: 17))
            XCTAssertEqual(url.path, "/codeg/mobile")
            let params = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(params.first { $0.name == "id" }?.value, page == .roster ? nil : "17")
            XCTAssertEqual(params.first { $0.name == "pa" }?.value, [.chat, .roster].contains(page) ? nil : page.rawValue)
        }
        XCTAssertNil(AssistantPage.identity.url(base: "file:///tmp/", bot: nil))
        XCTAssertNotNil(Bundle.main.url(forResource: "AssistantRenderer", withExtension: "html"))
    }

    func testAssistantLooksAndDispatchedWork() throws {
        let live = try JSONDecoder().decode(PABotLive.self, from: Data(#"{"work":"idle","face":"waiting","needs":{"since":"2024-01-01T00:00:00Z"},"flash":{"face":"done","until":"2024-01-01T00:00:10Z"},"work_on_hand":[{"dispatch_id":4,"title":"Check","state":"running","conversation_id":42},{"dispatch_id":5,"state":"completed"}]}"#.utf8))
        let start = try XCTUnwrap(ChineseTime.parseDate("2024-01-01T00:00:00Z"))
        XCTAssertEqual(live.look(at: start), "done")
        XCTAssertEqual(live.look(at: start.addingTimeInterval(11)), "waiting")
        XCTAssertEqual(live.look(at: start.addingTimeInterval(121)), "stuck")
        XCTAssertEqual(live.workOnHand.filter(\.activeWork).compactMap(\.conversationId), [42])
    }

    @MainActor
    func testAssistantKeepsParentWhileDispatchRunsAndUnlinksOnCompletion() throws {
        let server = UUID(), other = UUID(), board = OverviewBoard()
        board.visible = true
        let items = [server, other].map { id in
            LiveActivitySnapshot(key: "\(id)|42", serverId: id, serverName: "A", sessionId: "42", conversationId: 42,
                sessionTitle: "Execution", state: .init(turnId: "t", activityState: CodegActivityState.running, updatedAt: 1), relevanceScore: 0)
        }
        board.sync(items, parentID: { _ in nil }, session: { _ in nil })
        let bot = try JSONDecoder().decode(PersonalAgentRosterEntry.self, from: Data(#"{"id":7,"kind":"primary","roster":{},"live":{"work":"idle","work_on_hand":[{"dispatch_id":4,"state":"running","conversation_id":42}]}}"#.utf8))
        board.syncAssistants([bot], server: server, name: "A")
        board.syncAssistants([bot], server: server, name: "A")
        XCTAssertEqual(board.nodes.count, 3)
        XCTAssertEqual(board.nodes.first?.parent, board.nodes.last?.id)
        XCTAssertNil(board.nodes[1].parent)
        board.syncAssistants([], server: server, name: "A")
        XCTAssertEqual(board.nodes.count, 2)
        XCTAssertNil(board.nodes.first?.parent)
    }
}
