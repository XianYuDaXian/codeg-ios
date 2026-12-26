import XCTest
@testable import Codeg

final class OverviewBoardTests: XCTestCase {
    private func sample(_ server: UUID, _ id: Int) -> LiveActivitySnapshot {
        LiveActivitySnapshot(key: "\(server.uuidString.lowercased())|\(id)", serverId: server,
            serverName: "Test", sessionId: String(id), conversationId: id, sessionTitle: "test",
            state: .init(turnId: "turn", activityState: CodegActivityState.running, updatedAt: 1000, sessionTitle: "test"),
            relevanceScore: 10)
    }

    @MainActor
    func testNativeChildrenUseTheirOwnSessionAndIgnoreLaunchCompletion() async throws {
        let server = UUID(), board = OverviewBoard()
        let parent = sample(server, 193)
        let chat = ChatSession(client: CodegClient(baseURL: "https://example.invalid", token: ""),
                               serverId: server, agentType: "grok", agentDisplayName: "Grok",
                               conversation: nil, folder: nil)
        board.visible = true
        board.sync([parent], parentID: { _ in nil }, session: { _ in chat })
        chat.apply(["type": "tool_call", "tool_call_id": "launch", "title": "Task",
                    "raw_input": ["prompt": "Review", "description": "Review"]])
        chat.apply(["type": "tool_call_update", "tool_call_id": "launch", "status": "completed",
                    "raw_output": ["content": "Subagent started in background. subagent_id: child-42 description: Review"]])
        try await Task.sleep(for: .milliseconds(450))
        let child = try XCTUnwrap(board.nodes.first(where: { $0.parent == parent.key }))
        XCTAssertEqual(child.agent?.childSessionId, "child-42")
        XCTAssertEqual(child.agent?.outputText, "")
        XCTAssertNotEqual(child.agent?.status, "completed")
        XCTAssertNil(child.item.conversationId)
        chat.stop()
    }

    @MainActor
    func testCodexThreadStateAndWaitAreMerged() throws {
        let chat = ChatSession(client: CodegClient(baseURL: "https://example.invalid", token: ""),
                               serverId: UUID(), agentType: "codex", agentDisplayName: "Codex",
                               conversation: nil, folder: nil)
        chat.apply(["type": "tool_call", "tool_call_id": "launch", "title": "spawn_agent", "status": "completed",
                    "raw_input": ["message": "Review", "agent_id": "child-a", "__codegCodexSubagentLaunch": true]])
        XCTAssertEqual(chat.childIndex.byTool["launch"], "child-a")
        XCTAssertNotEqual(chat.visibleSubagents.first?.status, "completed")
        chat.apply(["type": "tool_call", "tool_call_id": "wait", "title": "wait",
                    "raw_input": ["senderThreadId": "parent", "receiverThreadIds": ["child-a", "child-b"],
                                  "agentsStates": ["child-a": ["status": "completed", "message": "OK"],
                                                   "child-b": ["status": "running"]]]])
        XCTAssertEqual(chat.visibleSubagents.count, 2)
        let child = try XCTUnwrap(chat.visibleSubagents.first { $0.childSessionId == "child-a" })
        XCTAssertEqual(child.outputText, "OK")
        XCTAssertEqual(child.status, "completed")
        XCTAssertEqual(child.prompt, "Review")
        chat.stop()
    }

    @MainActor
    func testDelegationReceiptDoesNotAddAThirdCard() async throws {
        let server = UUID()
        let parent = sample(server, 193), child = sample(server, 333)
        let chat = ChatSession(client: CodegClient(baseURL: "https://example.invalid", token: ""),
                               serverId: server, agentType: "grok", agentDisplayName: "Grok",
                               conversation: nil, folder: nil)
        let board = OverviewBoard()
        board.visible = true
        board.sync([parent, child], parentID: { $0.key == child.key ? 193 : nil },
                   session: { $0.key == parent.key ? chat : nil })
        chat.apply(["type": "tool_call", "tool_call_id": "delegate", "title": "delegate_to_agent",
                    "status": "running", "raw_input": ["prompt": "ETA"]])
        chat.apply(["type": "tool_call_update", "tool_call_id": "delegate", "status": "completed",
                    "raw_output": ["kind": "text", "content": "Delegation successful.\n" + #"{"child_conversation_id":333,"status":"running"}"#]])
        XCTAssertEqual(chat.visibleSubagents.first?.childConversationId, 333)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(board.nodes.map(\.id), [parent.key, child.key])
        XCTAssertEqual(board.nodes.last?.parent, parent.key)
        chat.stop()
    }

    @MainActor
    func testChildBeforeParentAndTerminalRetention() throws {
        let board = OverviewBoard()
        let server = UUID(), other = UUID()
        let child = sample(server, 2), parent = sample(server, 1), unrelated = sample(other, 1)
        board.visible = true
        board.sync([child, unrelated, parent], parentID: { $0.key == child.key ? 1 : nil }, session: { _ in nil })
        let first = try XCTUnwrap(board.nodes.first)
        XCTAssertEqual(first.parent, parent.key)
        var final = child.state
        final.activityState = CodegActivityState.completed
        final.summaryText = "done"
        board.finish(child.replacing(state: final))
        board.visible = false
        board.sync([], parentID: { _ in nil }, session: { _ in nil })
        XCTAssertEqual(board.nodes.count, 3)
        XCTAssertEqual(first.item.state.summaryText, "done")
        board.close(first)
        XCTAssertEqual(board.nodes.map(\.id), [unrelated.key, parent.key])
        board.forget(server: server)
        XCTAssertEqual(board.nodes.map(\.id), [unrelated.key])
    }

    @MainActor
    func testNextPromptAppearsBeforeFirstStepAndDoesNotCrossServers() throws {
        let board = OverviewBoard()
        board.visible = true
        let first = sample(UUID(), 1), other = sample(UUID(), 1)
        board.sync([first, other], parentID: { _ in nil }, session: { _ in nil })
        board.sync([], parentID: { _ in nil }, session: { _ in nil })
        let node = try XCTUnwrap(board.nodes.first)
        node.prompt = "old"
        board.receivePrompt(server: first.serverId, id: 1, text: "next")
        XCTAssertEqual(node.outgoing, "next")
        XCTAssertNil(board.nodes.last?.outgoing)
        board.sync([first], parentID: { _ in nil }, session: { _ in nil })
        XCTAssertTrue(node === board.nodes.first)
        XCTAssertNil(node.prompt)
        XCTAssertEqual(node.outgoing, "next")
        board.receivePrompt(server: first.serverId, id: 1, text: nil)
        XCTAssertNil(node.outgoing)
    }

    @MainActor
    func testCloseOnlySuppressesCurrentActivity() throws {
        let board = OverviewBoard()
        board.visible = true
        let item = sample(UUID(), 1)
        func sync(_ items: [LiveActivitySnapshot]) {
            board.sync(items, parentID: { _ in nil }, session: { _ in nil })
        }
        sync([item])
        board.close(try XCTUnwrap(board.nodes.first))
        sync([item])
        XCTAssertTrue(board.nodes.isEmpty)
        sync([])
        sync([item])
        XCTAssertEqual(board.nodes.count, 1)
    }
}
