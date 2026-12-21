import XCTest
@testable import Codeg

final class InterjectionTests: XCTestCase {
    func testUserMessageEchoDoesNotReplaceTheOriginalPrompt() {
        let event = AcpEvent.parse(["type": "user_message", "message_id": "new", "blocks": [["type": "text", "text": "change"]]])
        guard case .userMessage(let message) = event else { return XCTFail("Missing prompt") }
        XCTAssertFalse(message.isInterjection(promptId: nil, hasLiveOutput: false, isPrompting: true))
        XCTAssertFalse(message.isInterjection(promptId: "new", hasLiveOutput: true, isPrompting: true))
        XCTAssertTrue(message.isInterjection(promptId: "original", hasLiveOutput: true, isPrompting: true))
        XCTAssertTrue(message.isInterjection(promptId: nil, hasLiveOutput: true, isPrompting: true))
    }

    func testSnapshotPreservesPromptAndSteeringPosition() {
        let note: [String: Any] = ["id": "f", "text": "change", "status": "queued"]
        let content: [[String: Any]] = [
            ["kind": "text", "text": "before"],
            ["kind": "steering", "id": "f", "text": "change", "interjection": true],
            ["kind": "text", "text": "after"],
        ]
        let snapshot = CodegSnapshotParser.parse([
            "pending_user_message": ["message_id": "p", "blocks": [["type": "text", "text": "original"]]],
            "live_message": ["content": content],
            "feedback": [note],
        ], eventSeq: 8, agentType: "grok")
        XCTAssertEqual(snapshot.pendingUserMessage?.blocks, [.text("original")])
        XCTAssertEqual(snapshot.liveBlocks.map(\.id), ["text-0", "steering-f", "text-2"])
        let segments = LiveTurnSegment.split(snapshot.liveBlocks)
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments.first?.blocks.first?.kind, .text("before"))
        XCTAssertEqual(segments.first?.feedback?.text, "change")
        XCTAssertEqual(segments.last?.blocks.first?.kind, .text("after"))
    }

    func testLegacyFeedbackOnlyAppliesToActiveTurn() {
        let notes = [
            ["id": "1", "status": "pending", "text": "waiting"],
            ["id": "2", "status": "queued", "text": "queued"],
            ["id": "3", "status": "delivered", "text": "accepted"],
            ["id": "4", "status": "failed", "text": "failed"],
        ]
        let active: [String: Any] = ["status": "prompting", "feedback": notes]
        XCTAssertEqual(CodegSnapshotParser.parse(active, eventSeq: 1, agentType: "grok").liveBlocks.map(\.id),
                       ["steering-1", "steering-2", "steering-3"])
        XCTAssertEqual(CodegSnapshotParser.parse(active, eventSeq: 1, agentType: "codex").liveBlocks.map(\.id),
                       ["steering-1", "steering-2", "steering-3"])
        XCTAssertTrue(CodegSnapshotParser.parse(["feedback": notes], eventSeq: 2).liveBlocks.isEmpty)
    }

    func testAcknowledgementAndHydratedBroadcastShareOneAnchor() throws {
        let ack = AcpEvent.parse(["type": "grok_interaction", "result": [
            "kind": "interject", "id": "f", "status": "queued", "text": "change",
        ]])
        guard case .interactionResult(let result) = ack else { return XCTFail("Missing acknowledgement") }
        XCTAssertTrue(result.isAcceptedInterjection)
        var blocks: [LiveBlock] = []
        blocks.adoptFeedback(LiveFeedbackBubble(id: result.id, text: "change", status: result.status))
        blocks.append(LiveBlock(id: "later", kind: .text("after")))
        let event = AcpEvent.parse(["type": "feedback_submitted", "item": [
            "id": "f", "status": "queued", "text": "change",
            "blocks": [["type": "image", "data": "AQI=", "mime_type": "image/png"]],
        ]])
        guard case .feedbackSubmitted(let note) = event else { return XCTFail("Missing note") }
        blocks.adoptFeedback(note)
        blocks.adoptFeedback(note)
        XCTAssertEqual(blocks.map(\.id), ["steering-f", "later"])
        let bubble = try XCTUnwrap(LiveTurnSegment.split(blocks).first?.feedback)
        XCTAssertEqual(bubble.images.first?.data, Data([1, 2]))
    }

    func testAntigravityAndCodexNativeFeedback() {
        for agent in ["antigravity", "codex"] {
            let snapshot = CodegSnapshotParser.parse(["status": "prompting", "feedback": [
                ["id": "n", "text": "新增要求", "status": "sent"]
            ]], eventSeq: 2, agentType: agent)
            XCTAssertEqual(snapshot.liveBlocks.map(\.id), ["steering-n"])
        }
        XCTAssertEqual(AcpEvent.parse(["type": "feedback_consumed", "ids": ["n"]]), .feedbackConsumed(["n"]))
    }

    func testNativeCommandAndRefusal() {
        let command = GrokInteractionResult.interjectCommand(text: "test", blocks: [["type": "text", "text": "test"]])
        XCTAssertEqual(command["kind"] as? String, "interject")
        XCTAssertEqual(command["text"] as? String, "test")
        XCTAssertEqual((command["blocks"] as? [[String: String]])?.first?["text"], "test")
        XCTAssertFalse(GrokInteractionResult(id: "f", kind: "interject", status: "unsupported").isAcceptedInterjection)
        XCTAssertFalse(GrokInteractionResult(id: "f", kind: "btw", status: "completed").isAcceptedInterjection)
    }

    func testBtwInteractionEventsAndSnapshotRoundTrip() {
        let completed = AcpEvent.parse(["type": "grok_interaction", "result": [
            "id": "b1", "kind": "btw", "status": "completed", "text": "answer",
        ]])
        guard case .interactionResult(let result) = completed else { return XCTFail("Missing btw result") }
        XCTAssertEqual(result.kind, "btw")
        XCTAssertEqual(result.status, "completed")
        XCTAssertEqual(result.text, "answer")

        XCTAssertEqual(AcpEvent.parse(["type": "native_side_capability", "available": true]),
                       .nativeSideCapability(available: true))

        let snapshot = CodegSnapshotParser.parse([
            "native_side_available": true,
            "grok_interactions": [
                ["id": "b2", "kind": "btw", "status": "pending", "text": "旁问：q"],
                ["id": "i1", "kind": "interject", "status": "submitted", "text": "插话"],
            ],
            "grok_unavailable_interactions": ["goal"],
        ], eventSeq: 3, agentType: "codex")
        XCTAssertTrue(snapshot.nativeSideAvailable)
        XCTAssertEqual(snapshot.grokInteractions.map(\.id), ["b2"])
        XCTAssertEqual(snapshot.grokUnavailableInteractions, ["goal"])
    }
}
