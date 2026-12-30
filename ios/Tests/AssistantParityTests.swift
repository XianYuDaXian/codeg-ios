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
    func testOnlyAssistantSurvivesDispatchAndLateActivity() throws {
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
        XCTAssertEqual(board.nodes.count, 2)
        XCTAssertEqual(board.nodes.first?.item.serverId, other)
        let assistant = try XCTUnwrap(board.nodes.last?.assistant)
        XCTAssertEqual(assistant.overviewSession, "pa:0")
        XCTAssertNil(assistant.apiBotId)
        board.sync(items, parentID: { _ in nil }, session: { _ in nil })
        board.syncAssistants([], server: server, name: "A")
        board.finish(items[0])
        XCTAssertEqual(board.nodes.map(\.item.serverId), [other])
    }

    @MainActor
    func testAssistantSegmentAndDispatchAreNeverChatPreviews() throws {
        let server = UUID(), board = OverviewBoard()
        board.visible = true
        let bot = try JSONDecoder().decode(PersonalAgentRosterEntry.self, from: Data(#"{"id":8,"kind":"worker","name":"研究员","roster":{},"live":{"work":"busy"}}"#.utf8))
        func item(_ id: Int, _ title: String) -> LiveActivitySnapshot {
            LiveActivitySnapshot(key: "\(server)|\(id)", serverId: server, serverName: "168", sessionId: String(id), conversationId: id,
                sessionTitle: title, state: .init(turnId: "t", activityState: CodegActivityState.running, updatedAt: 1), relevanceScore: 0)
        }
        let brain = item(900, "Personal agent · 16"), job = item(901, "核对"), chat = item(902, "Personal agent · 16")
        let child = item(903, "子任务")
        let rows = try CodegJSON.decode([DbConversationSummary].self, from: Data(#"[{"id":900,"folder_id":1,"agent_type":"grok","kind":"personal"},{"id":901,"folder_id":1,"agent_type":"grok","source":"personal_agent"},{"id":902,"folder_id":1,"agent_type":"grok","kind":"regular"},{"id":903,"folder_id":1,"agent_type":"grok","parent_id":901}]"#.utf8))
        board.syncAssistants([bot], server: server, name: "168")
        let kept = board.chatItems([brain, job, chat, child]) { _, id in rows.first { $0.id == id } }
        XCTAssertEqual(kept.map(\.key), [chat.key])
        let node = try XCTUnwrap(board.nodes.first)
        XCTAssertEqual(node.item.sessionId, "pa:8")
        XCTAssertEqual(node.item.sessionTitle, "研究员")
        XCTAssertEqual(node.item.serverName, "168")
        XCTAssertNil(node.item.conversationId)
        board.close(node)
        board.syncAssistants([bot], server: server, name: "168")
        XCTAssertTrue(board.nodes.isEmpty)
        board.syncAssistants([], server: server, name: "168")
        board.syncAssistants([bot], server: server, name: "168")
        XCTAssertEqual(board.nodes.count, 1)
    }

    func testOverviewMarkdownRetainsTableAndHidesProtocol() {
        let md = "## 安装\n\n| 名称 | 状态 |\n| --- | --- |\n| **A** | `OK` |"
        XCTAssertEqual(OverviewMarkdownSource.preview(md, streaming: false), md)
        let raw = "[[quote:#74]]\n" + md + "\n```spec\n{\"op\":\"add\"}\n```"
        let preview = OverviewMarkdownSource.preview(raw, streaming: false)
        XCTAssertTrue(preview.contains(md))
        XCTAssertFalse(preview.contains("[[quote:"))
        XCTAssertFalse(preview.contains("\"op\""))
        XCTAssertEqual(OverviewMarkdownSource.preview("**进行中", streaming: true), "**进行中**")
    }

    @MainActor
    func testHoldCannotSendToAnotherAssistantOrWhileUploading() {
        let review = DictationReview(), voice = VoiceUIState()
        review.begin(voice.recordingID, destination: "pa:A:1")
        voice.speechTranscript = "发一条消息"
        review.canSend = true
        review.request(.send, voice: voice)
        XCTAssertNil(review.takeResult(voice, destination: "pa:B:1", canSend: true))
        review.begin(voice.recordingID, destination: "pa:A:1")
        review.request(.send, voice: voice)
        let result = review.takeResult(voice, destination: "pa:A:1", canSend: false)
        XCTAssertEqual(result?.action, .edit)
        XCTAssertEqual(result?.text, "发一条消息")
        XCTAssertNil(review.recording)
        XCTAssertNil(review.takeResult(voice, destination: "pa:A:1", canSend: true))
    }
}
