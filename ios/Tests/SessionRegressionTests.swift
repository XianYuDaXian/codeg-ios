import XCTest
@testable import Codeg

final class SessionRegressionTests: XCTestCase {
    private func users(_ range: Range<Int>) throws -> [MessageTurn] {
        let rows = range.map { ["id": "user-\($0)", "role": "user"] }
        return try CodegJSON.decoder.decode([MessageTurn].self, from: JSONSerialization.data(withJSONObject: rows))
    }

    func testNavMergesOutlineAndTailWithContinuousNumbers() throws {
        let rows = NavTurnItem.build(earlier: try users(0..<7), loaded: try users(6..<36), live: [], inFlight: nil)
        XCTAssertEqual(rows.map(\.index), Array(1...36))
        XCTAssertEqual(rows.map(\.id), (0..<36).map { "user-\($0)" })
    }

    func testLiveNavigationCountsInterjectionsAndSkipsPersistedCopies() throws {
        let pending = LiveNavMessage(id: NavTurnItem.pendingID, messageId: nil, text: "问题", hasImage: false)
        let notes = (0..<6).map { LiveNavMessage(id: "steering-\($0)", messageId: "note-\($0)", text: "补充", hasImage: false) }
        let rows = NavTurnItem.build(earlier: [], loaded: try users(0..<30), live: [pending] + notes + notes, inFlight: "user-29")
        XCTAssertEqual(rows.count, 36)
        XCTAssertEqual(rows.last?.id, "steering-5")
    }

    func testCodexStartupReportDoesNotStartTurn() {
        let id = "mcp_startup.node_repl.1"
        let raw: [String: Any] = [
            "status": "idle", "active_tool_calls": [["id": id, "label": "mcp__node_repl__startup", "status": "failed"]],
            "live_message": ["started_at": 1800000000000, "content": [["kind": "tool_call_ref", "tool_call_id": id]]]
        ]
        let snapshot = CodegSnapshotParser.parse(raw, eventSeq: 1, agentType: "codex")
        XCTAssertFalse(snapshot.hasActiveTurn)
        XCTAssertTrue(snapshot.liveBlocks.isEmpty)
        XCTAssertFalse(ToolCallInfo(id: "normal", title: "startup").isStartupReport)
        XCTAssertTrue(ToolCallInfo(id: id, title: "startup").isStartupReport)
    }

    func testClearedTaskSurvivesReopenAndAllowsNewRun() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = UUID()
        var first = ClearedTaskHistory(server: server, scope: "42", defaults: defaults)
        first.clear("a", revision: 4, connection: "c", seq: 10)
        var reopened = ClearedTaskHistory(server: server, scope: "42", defaults: defaults)
        XCTAssertFalse(reopened.allows("a", running: false, revision: nil, connection: "d", seq: 11))
        XCTAssertFalse(reopened.allows("a", running: true, revision: 3, connection: "c", seq: 9))
        var other = ClearedTaskHistory(server: server, scope: "43", defaults: defaults)
        XCTAssertTrue(other.allows("a", running: false, revision: 4, connection: "d", seq: 1))
        XCTAssertTrue(reopened.allows("a", running: true, revision: 5, connection: "d", seq: 2))
    }
}
