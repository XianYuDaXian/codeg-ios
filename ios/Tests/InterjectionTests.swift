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

    @MainActor
    private func makeSession(agentType: String = "grok", serverId: UUID = UUID()) -> ChatSession {
        ChatSession(
            client: CodegClient(baseURL: "http://127.0.0.1:1", token: "test"),
            serverId: serverId,
            agentType: agentType,
            agentDisplayName: agentType.capitalized,
            conversation: nil,
            folder: nil
        )
    }

    @MainActor
    func testClosedSideQuestionStaysClosedAcrossReplayAndReopen() {
        let server = UUID()
        defer { UserDefaults.standard.removeObject(forKey: "codeg.ios.closedBtw.\(server.uuidString).42") }
        let old = ["id": "b1", "kind": "btw", "status": "completed", "text": "同样的回答"]
        let fresh = ["id": "b2", "kind": "btw", "status": "completed", "text": "同样的回答"]
        let goal = ["id": "g1", "kind": "goal", "status": "completed"]
        func snapshot(_ id: Int) -> [String: Any] {
            ["type": "snapshot", "event_seq": 10, "snapshot": [
                "conversation_id": id, "status": "idle", "grok_interactions": [old, fresh, goal]
            ]]
        }
        let first = makeSession(serverId: server)
        first.handleFrame(snapshot(42))
        XCTAssertEqual(first.grokInteractions.map(\.id), ["b1", "b2", "g1"])
        first.dismissInteraction("b1")
        first.apply(["seq": 11, "type": "grok_interaction", "result": old])
        XCTAssertEqual(first.grokInteractions.map(\.id), ["b2", "g1"])
        let reopened = makeSession(serverId: server)
        reopened.handleFrame(snapshot(42))
        XCTAssertEqual(reopened.grokInteractions.map(\.id), ["b2", "g1"])
        let other = makeSession(serverId: server)
        other.handleFrame(snapshot(43))
        XCTAssertEqual(other.grokInteractions.map(\.id), ["b1", "b2", "g1"])
        let remote = makeSession()
        remote.handleFrame(snapshot(42))
        XCTAssertEqual(remote.grokInteractions.map(\.id), ["b1", "b2", "g1"])
    }

    @MainActor
    func testClosedPendingSideQuestionSurvivesConversationLink() {
        let server = UUID()
        defer { UserDefaults.standard.removeObject(forKey: "codeg.ios.closedBtw.\(server.uuidString).42") }
        let draft = makeSession(serverId: server)
        draft.apply(["seq": 1, "type": "grok_interaction", "result": ["id": "b1", "kind": "btw", "status": "pending"]])
        draft.dismissInteraction("b1")
        draft.apply(["seq": 2, "type": "conversation_linked", "conversation_id": 42])
        let next = makeSession(serverId: server)
        next.apply(["seq": 1, "type": "conversation_linked", "conversation_id": 42])
        next.apply(["seq": 2, "type": "grok_interaction", "result": ["id": "b1", "kind": "btw", "status": "completed"]])
        XCTAssertTrue(next.grokInteractions.isEmpty)
    }

    @MainActor
    func testOnlineDesktopInterjectionMergesByServerIdAndPreservesIdenticalTexts() throws {
        let session = makeSession(agentType: "grok")

        // PC/Desktop starts a turn and sends an interjection while iOS is online.
        session.apply([
            "seq": 1,
            "type": "user_message",
            "message_id": "prompt-1",
            "blocks": [["type": "text", "text": "主任务"]],
        ])
        session.apply([
            "seq": 2,
            "type": "grok_interaction",
            "result": ["id": "op-1", "kind": "interject", "status": "pending", "text": "继续"],
        ])
        XCTAssertTrue(session.grokInteractions.isEmpty)
        XCTAssertTrue(session.liveBlocks.isEmpty)

        session.apply([
            "seq": 3,
            "type": "grok_interaction",
            "result": ["id": "op-1", "kind": "interject", "status": "queued", "text": "继续"],
        ])
        session.apply([
            "seq": 4,
            "type": "feedback_submitted",
            "item": [
                "id": "op-1",
                "text": "继续",
                "status": "queued",
                "blocks": [["type": "image", "data": "AQI=", "mime_type": "image/png"]],
            ],
        ])
        session.apply([
            "seq": 5,
            "type": "feedback_consumed",
            "ids": ["op-1"],
        ])

        XCTAssertTrue(session.grokInteractions.isEmpty)
        XCTAssertEqual(session.liveBlocks.map(\.id), ["steering-op-1"])
        if case .steering(let first) = try XCTUnwrap(session.liveBlocks.first).kind {
            XCTAssertEqual(first.text, "继续")
            XCTAssertEqual(first.status, "delivered")
            XCTAssertEqual(first.images.first?.data, Data([1, 2]))
        } else {
            return XCTFail("Expected steering block for op-1")
        }

        // A second interjection with IDENTICAL text but a DIFFERENT server operation ID must NOT be deduped by text.
        session.apply([
            "seq": 6,
            "type": "grok_interaction",
            "result": ["id": "op-2", "kind": "interject", "status": "queued", "text": "继续"],
        ])
        session.apply([
            "seq": 7,
            "type": "feedback_submitted",
            "item": ["id": "op-2", "text": "继续", "status": "queued"],
        ])

        XCTAssertTrue(session.grokInteractions.isEmpty)
        XCTAssertEqual(session.liveBlocks.map(\.id), ["steering-op-1", "steering-op-2"])
    }

    @MainActor
    func testReconnectSnapshotMergesFeedbackAndInterjectByIdWhilePreservingBtwAndGoal() throws {
        let session = makeSession(agentType: "grok")

        // Seed a local pending btw with question text before reconnect.
        session.apply([
            "seq": 1,
            "type": "grok_interaction",
            "result": ["id": "btw-1", "kind": "btw", "status": "pending", "text": "旁问：为什么？"],
        ])

        // Reconnect snapshot contains both feedback and grok_interactions (overlapping op-1, distinct op-2 with same text, plus btw & goal).
        session.handleFrame([
            "type": "snapshot",
            "event_seq": 12,
            "snapshot": [
                "status": "prompting",
                "live_message": [
                    "content": [
                        ["kind": "text", "text": "processing"],
                    ]
                ],
                "feedback": [
                    [
                        "id": "op-1",
                        "text": "改方案",
                        "status": "queued",
                        "blocks": [["type": "image", "data": "AwQ=", "mime_type": "image/png"]],
                    ],
                    ["id": "op-2", "status": "queued", "text": "改方案"],
                ],
                "grok_interactions": [
                    ["id": "previous-turn", "kind": "interject", "status": "delivered", "text": "过去的插话"],
                    ["id": "op-1", "kind": "interject", "status": "queued", "text": "改方案"],
                    ["id": "op-2", "kind": "interject", "status": "queued", "text": "改方案"],
                    ["id": "btw-1", "kind": "btw", "status": "pending"],
                    ["id": "goal-1", "kind": "goal", "status": "completed", "text": "目标已设置"],
                ],
            ],
        ])

        XCTAssertEqual(session.liveBlocks.map(\.id), ["text-0", "steering-op-1", "steering-op-2"])
        if case .steering(let op1) = session.liveBlocks[1].kind {
            XCTAssertEqual(op1.text, "改方案")
            XCTAssertEqual(op1.images.first?.data, Data([3, 4]))
        } else {
            return XCTFail("Expected merged steering block for op-1")
        }
        if case .steering(let op2) = session.liveBlocks[2].kind {
            XCTAssertEqual(op2.text, "改方案")
            XCTAssertTrue(op2.images.isEmpty)
        } else {
            return XCTFail("Expected separate steering block for op-2")
        }

        // Interject never enters grokInteractions, while btw and goal are preserved (including btw local prompt text).
        XCTAssertEqual(session.grokInteractions.map(\.id), ["btw-1", "goal-1"])
        XCTAssertEqual(session.grokInteractions.first(where: { $0.id == "btw-1" })?.text, "旁问：为什么？")
        XCTAssertEqual(session.grokInteractions.first(where: { $0.id == "goal-1" })?.text, "目标已设置")
    }

    @MainActor
    func testReplayMergesOutOfOrderConsumedAndPreservesStatusMonotonicity() throws {
        let session = makeSession(agentType: "grok")
        session.handleFrame([
            "type": "replay",
            "high_water_seq": 25,
            "events": [
                ["seq": 20, "type": "status_changed", "status": "prompting"],
                ["seq": 21, "type": "feedback_consumed", "ids": ["op-9"]],
                ["seq": 22, "type": "feedback_submitted", "item": ["id": "op-9", "text": "优先修滚动", "status": "queued"]],
                ["seq": 23, "type": "grok_interaction", "result": ["id": "op-9", "kind": "interject", "status": "queued", "text": ""]],
                ["seq": 24, "type": "grok_interaction", "result": ["id": "goal-9", "kind": "goal", "status": "completed", "text": "目标继续"]],
            ],
        ])

        XCTAssertEqual(session.liveBlocks.map(\.id), ["steering-op-9"])
        if case .steering(let note) = try XCTUnwrap(session.liveBlocks.first).kind {
            XCTAssertEqual(note.status, "delivered")
            XCTAssertEqual(note.text, "优先修滚动")
        } else {
            return XCTFail("Expected steering block for op-9")
        }
        XCTAssertEqual(session.grokInteractions.map(\.id), ["goal-9"])
    }

    func testIdleOrDisconnectedSnapshotDoesNotLeakStaleInterjections() {
        let disconnected = CodegSnapshotParser.parse([
            "status": "disconnected",
            "grok_interactions": [
                ["id": "old-i", "kind": "interject", "status": "queued", "text": "stale"],
                ["id": "g1", "kind": "goal", "status": "completed", "text": "keep goal"],
            ],
        ], eventSeq: 4, agentType: "grok")
        XCTAssertTrue(disconnected.liveBlocks.isEmpty)
        XCTAssertEqual(disconnected.grokInteractions.map(\.id), ["g1"])

        let idle = CodegSnapshotParser.parse([
            "status": "idle",
            "grok_interactions": [
                ["id": "old-i2", "kind": "interject", "status": "delivered", "text": "stale"],
            ],
        ], eventSeq: 5, agentType: "grok")
        XCTAssertTrue(idle.liveBlocks.isEmpty)
        XCTAssertTrue(idle.grokInteractions.isEmpty)
    }
}
