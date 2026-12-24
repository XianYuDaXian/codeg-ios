import XCTest
@testable import Codeg

final class ChatMessageReconciliationTests: XCTestCase {
    @MainActor
    private func makeSession() -> ChatSession {
        ChatSession(client: CodegClient(baseURL: "http://127.0.0.1:1", token: "test"),
                    serverId: UUID(), agentType: "grok", agentDisplayName: "Grok",
                    conversation: nil, folder: nil)
    }

    private func user(_ id: String, _ text: String) -> [String: Any] {
        ["type": "user_message", "message_id": id, "blocks": [["type": "text", "text": text]]]
    }

    @MainActor
    func testDelayedPromptAfterStreamDoesNotSplitSteps() {
        let session = makeSession()
        session.apply(["type": "content_delta", "text": "before"])
        session.apply(user("p", "task"))
        session.apply(["type": "content_delta", "text": "after"])
        session.apply(user("p-copy", "task"))
        XCTAssertEqual(session.pendingUserText, "task")
        XCTAssertEqual(session.promptMessageId, "p")
        XCTAssertEqual(session.liveBlocks.map(\.kind), [.text("beforeafter")])
        XCTAssertEqual(LiveTurnSegment.split(session.liveBlocks).count, 1)
    }

    @MainActor
    func testReplayEchoKeepsOriginalFeedbackPositionAndDistinctOperations() {
        let session = makeSession()
        let events: [[String: Any]] = [
            user("p", "task"),
            ["type": "content_delta", "text": "first"],
            ["type": "feedback_submitted", "item": ["id": "a", "text": "change", "status": "delivered"]],
            ["type": "content_delta", "text": "second"],
            user("echo", "change"),
            ["type": "content_delta", "text": "third"],
            ["type": "feedback_submitted", "item": ["id": "b", "text": "change", "status": "queued"]],
        ]
        session.handleFrame(["type": "replay", "events": events])
        let segments = LiveTurnSegment.split(session.liveBlocks)
        XCTAssertEqual(segments.compactMap { $0.feedback?.id }, ["a", "b"])
        XCTAssertEqual(segments.flatMap { $0.blocks.map(\.kind) }, [.text("first"), .text("secondthird")])
        XCTAssertEqual(session.pendingUserText, "task")
    }

    @MainActor
    func testLateSnapshotCannotRewindReplayCursor() {
        let session = makeSession()
        session.apply(user("p", "task"))
        let step: [String: Any] = ["seq": 9, "type": "content_delta", "text": "step"]
        session.handleFrame(["type": "replay", "events": [step]])
        session.handleFrame(["type": "snapshot", "event_seq": 8, "snapshot": ["status": "prompting"]])
        session.handleFrame(["type": "replay", "events": [step]])
        XCTAssertEqual(session.promptMessageId, "p")
        XCTAssertEqual(session.liveBlocks.map(\.kind), [.text("step")])
    }

    @MainActor
    func testHistoryOverlapRequiresMatchingServerStampAndLivePrompt() throws {
        let session = makeSession()
        let history = try JSONDecoder().decode([MessageTurn].self, from: Data("""
        [{"id":"old","role":"user"},{"id":"answer"},{"id":"p","role":"user"},
         {"id":"partial"},{"id":"note","role":"user"},{"id":"partial2"}]
        """.utf8))
        XCTAssertEqual(session.historyPrefixCount(history, inFlight: "p"), history.count)
        session.apply(user("p", "task"))
        session.apply(["type": "content_delta", "text": "steps"])
        session.apply(["type": "feedback_submitted", "item": ["id": "note", "text": "change"]])
        XCTAssertEqual(session.historyPrefixCount(history, inFlight: "p"), 2)
        XCTAssertEqual(session.historyPrefixCount(history, inFlight: "old"), history.count)
        XCTAssertEqual(session.historyPrefixCount(history, inFlight: nil), history.count)
        session.apply(["type": "turn_complete", "stop_reason": "end_turn"])
        XCTAssertEqual(session.historyPrefixCount(history, inFlight: "p"), history.count)
    }
}
