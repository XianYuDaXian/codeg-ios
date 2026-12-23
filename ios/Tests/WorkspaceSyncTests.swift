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

    func testStatusUpdateBumpsUpdatedAtAndActivityMergesMonotonically() throws {
        let older: [String: Any] = [
            "id": 1, "agent_type": "grok", "folder_id": 1, "title": "旧会话",
            "status": "completed", "created_at": "2026-12-01T00:00:00Z", "updated_at": "2026-12-01T00:00:00Z",
        ]
        let newer: [String: Any] = [
            "id": 2, "agent_type": "codex", "folder_id": 1, "title": "新会话",
            "status": "completed", "created_at": "2026-12-20T00:00:00Z", "updated_at": "2026-12-20T00:00:00Z",
        ]
        var rows: [DbConversationSummary] = []
        XCTAssertTrue(try change(["kind": "upsert", "summary": older]).apply(to: &rows))
        XCTAssertTrue(try change(["kind": "upsert", "summary": newer]).apply(to: &rows))
        XCTAssertEqual(ConversationListing(rows).recent.map(\.id), [2, 1])

        let now = try XCTUnwrap(ChineseTime.parseDate("2026-12-23T12:00:00Z"))
        let started = try change(["kind": "status", "id": 1, "status": "in_progress"])
        XCTAssertTrue(started.apply(to: &rows, now: now))
        XCTAssertEqual(ConversationListing(rows).recent.map(\.id), [1, 2])
        XCTAssertEqual(rows.first(where: { $0.id == 1 })?.updatedAt, "2026-12-23T12:00:00Z")

        let staleActivity = try XCTUnwrap(ConversationChange(frame: [
            "channel": "conversation://activity",
            "payload": ["id": 1, "last_used_at": "2026-12-22T00:00:00Z"],
        ]))
        XCTAssertTrue(staleActivity.apply(to: &rows))
        XCTAssertEqual(rows.first(where: { $0.id == 1 })?.updatedAt, "2026-12-23T12:00:00Z")

        let freshActivity = try XCTUnwrap(ConversationChange(frame: [
            "channel": "conversation://activity",
            "payload": ["id": 1, "last_used_at": "2026-12-23T12:05:00Z"],
        ]))
        XCTAssertTrue(freshActivity.apply(to: &rows))
        XCTAssertEqual(rows.first(where: { $0.id == 1 })?.updatedAt, "2026-12-23T12:05:00Z")

        let unknownActivity = try XCTUnwrap(ConversationChange(frame: [
            "channel": "conversation://activity",
            "payload": ["id": 999, "last_used_at": "2026-12-23T12:06:00Z"],
        ]))
        XCTAssertTrue(unknownActivity.apply(to: &rows))
    }

    func testSidebarRecentLayoutExtractsOlderRunningAndSeparatesGroupIdentity() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = try XCTUnwrap(ChineseTime.parseDate("2026-12-23T15:00:00Z"))

        func makeSummary(id: Int, status: String, updatedAt: String) throws -> DbConversationSummary {
            let dict: [String: Any] = [
                "id": id, "folder_id": 1, "agent_type": "grok", "title": "会话 \(id)",
                "status": status, "created_at": updatedAt, "updated_at": updatedAt,
            ]
            return try CodegJSON.decode(DbConversationSummary.self, from: JSONSerialization.data(withJSONObject: dict))
        }

        // Conversation 99 is older than the top 2 recent rows, yet is `in_progress`.
        var rows = [
            try makeSummary(id: 1, status: "completed", updatedAt: "2026-12-23T14:00:00Z"),
            try makeSummary(id: 2, status: "completed", updatedAt: "2026-12-23T13:00:00Z"),
            try makeSummary(id: 3, status: "completed", updatedAt: "2026-12-22T12:00:00Z"),
            try makeSummary(id: 99, status: "in_progress", updatedAt: "2026-12-10T10:00:00Z"),
        ]
        let listingRunning = ConversationListing(rows)
        let layoutRunning = SidebarRecentLayout.build(
            pool: listingRunning.recent,
            listing: listingRunning,
            expanded: [],
            initialLimit: 2,
            showAll: false,
            isSearching: false,
            now: now,
            calendar: cal
        )
        XCTAssertEqual(layoutRunning.rows.map(\.id), [
            "hdr-running", "row-running-99",
            "hdr-today", "row-today-1", "row-today-2",
        ])
        XCTAssertEqual(layoutRunning.hiddenCount, 1)

        // Once 99 completes (and its updatedAt bumps to today), it leaves `running` with a new group-scoped id.
        let completed = try change(["kind": "status", "id": 99, "status": "pending_review"])
        XCTAssertTrue(completed.apply(to: &rows, now: now))
        let listingDone = ConversationListing(rows)
        let layoutDone = SidebarRecentLayout.build(
            pool: listingDone.recent,
            listing: listingDone,
            expanded: [],
            initialLimit: 2,
            showAll: false,
            isSearching: false,
            now: now,
            calendar: cal
        )
        XCTAssertEqual(layoutDone.rows.map(\.id), [
            "hdr-today", "row-today-99", "row-today-1",
        ])
        XCTAssertFalse(layoutDone.rows.contains { $0.id == "hdr-running" })
        XCTAssertEqual(layoutDone.hiddenCount, 2)
    }

    func testWorkspaceStatusGraceProtectsFreshTransitionsAgainstStaleSnapshots() throws {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        func row(_ id: Int, status: String) throws -> DbConversationSummary {
            let dict: [String: Any] = ["id": id, "folder_id": 1, "agent_type": "grok", "status": status]
            return try CodegJSON.decode(DbConversationSummary.self, from: JSONSerialization.data(withJSONObject: dict))
        }

        var grace = WorkspaceStatusGrace()
        grace.record(id: 10, status: "pending_review", now: t0)

        var staleSnapshot = [try row(10, status: "in_progress")]
        let needsFollowup = grace.reconcile(&staleSnapshot, now: t0.addingTimeInterval(0.5)) { _ in false }
        XCTAssertTrue(needsFollowup)
        XCTAssertEqual(staleSnapshot[0].status, "pending_review")

        var settledSnapshot = [try row(10, status: "pending_review")]
        let afterSettle = grace.reconcile(&settledSnapshot, now: t0.addingTimeInterval(1.0)) { _ in false }
        XCTAssertFalse(afterSettle)
        XCTAssertEqual(settledSnapshot[0].status, "pending_review")

        // After grace expires, server status wins unconditionally.
        grace.record(id: 11, status: "in_progress", now: t0)
        var afterExpiry = [try row(11, status: "completed")]
        XCTAssertFalse(grace.reconcile(&afterExpiry, now: t0.addingTimeInterval(3.0)) { _ in true })
        XCTAssertEqual(afterExpiry[0].status, "completed")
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
