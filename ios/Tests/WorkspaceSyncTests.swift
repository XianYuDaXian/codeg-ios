import XCTest
@testable import Codeg

final class WorkspaceSyncTests: XCTestCase {
    private func change(_ payload: [String: Any]) throws -> ConversationChange {
        try XCTUnwrap(ConversationChange(frame: ["channel": "conversation://changed", "payload": payload]))
    }

    func testRemoteCreationStartCancelRestartAndCompletion() throws {
        var rows: [DbConversationSummary] = []
        let summary: [String: Any] = ["id": 23, "agent_type": "grok", "folder_id": 3, "title": "远程会话"]
        let created = try change(["kind": "upsert", "summary": summary])
        XCTAssertTrue(created.apply(to: &rows))
        XCTAssertTrue(created.apply(to: &rows))
        XCTAssertEqual(rows.count, 1)
        for status in ["in_progress", "cancelled", "in_progress", "pending_review", "completed"] {
            let update = try change(["kind": "status", "id": 23, "status": status])
            XCTAssertTrue(update.apply(to: &rows))
            let recent = ConversationListing(rows).recent
            XCTAssertEqual(recent.first?.status, status)
            XCTAssertEqual(recent.first?.title, "远程会话")
        }
        let deleted = try change(["kind": "deleted", "id": 23])
        XCTAssertTrue(deleted.apply(to: &rows))
        XCTAssertTrue(rows.isEmpty)
    }

    func testMissingRowAndBulkImportRequireReconciliation() throws {
        var rows: [DbConversationSummary] = []
        let unknown = try change(["kind": "status", "id": 7, "status": "completed"])
        XCTAssertFalse(unknown.apply(to: &rows))
        XCTAssertEqual(ConversationChange(frame: ["channel": "conversations://bulk-changed"]), .reload)
        XCTAssertNil(ConversationChange(frame: ["type": "snapshot"]))
    }

    @MainActor
    func testNewChatKeysmithOptionsAreIndependent() async {
        for agent in ["codex", "grok"] {
            let chat = ChatSession(client: CodegClient(baseURL: "https://example.invalid", token: ""),
                                   serverId: UUID(), agentType: agent, agentDisplayName: agent,
                                   conversation: nil, folder: nil,
                                   initialKeysmithInject: true, initialKeysmithRewrite: false)
            XCTAssertEqual(chat.keysmithStatus, KeysmithSessionStatus(inject: true, rewrite: false))
            await chat.toggleKeysmithRewrite(true)
            XCTAssertEqual(chat.keysmithStatus, KeysmithSessionStatus(inject: true, rewrite: true))
            await chat.toggleKeysmithInject(false)
            XCTAssertEqual(chat.keysmithStatus, KeysmithSessionStatus(inject: false, rewrite: true))
        }
    }
}
