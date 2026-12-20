import XCTest
@testable import Codeg

final class ChatContextUsageTests: XCTestCase {
    private func usage(_ stats: String) throws -> ChatContextUsage {
        let json = """
        {"summary":{"id":7,"folder_id":2,"agent_type":"grok"},"turns":[],"session_stats":\(stats)}
        """
        let history = try CodegJSON.decode(ChatHistoryWithUsage.self, from: Data(json.utf8))
        XCTAssertEqual(history.detail.summary.id, 7)
        return ChatContextUsage(stats: history.stats)
    }

    func testLiveSnapshotThenReplayAndSyntheticZero() throws {
        var value = try usage("""
        {"context_window_used_tokens":15,"context_window_max_tokens":100,"context_window_usage_percent":14.5}
        """)
        value.live = ChatLiveUsage(["used": 0, "size": 200])
        XCTAssertEqual(value.used, 15)
        XCTAssertEqual(value.capacity, 200)
        XCTAssertEqual(value.percent, 14.5)
        value = value.updating(["type": "usage_update", "used": 60, "size": 80])
        XCTAssertEqual(value.percent, 75)
        XCTAssertEqual(value.updating(["type": "usage_update", "used": 0, "size": 100]), value)
        XCTAssertEqual(value.updating(["type": "usage_update", "used": 7]), value)
        XCTAssertEqual(value.updating(["type": "other", "used": 2, "size": 2]), value)
        XCTAssertEqual(value.updating(["type": "usage_update", "used": 81, "size": 80]).percent, 100)
    }

    func testCacheDenominatorExcludesOutputAndReportedTotalWins() throws {
        let value = try usage("""
        {"total_tokens":999,"total_usage":{"input_tokens":30,"output_tokens":90,
        "cache_creation_input_tokens":10,"cache_read_input_tokens":60}}
        """)
        XCTAssertEqual(value.cachePercent, 60)
        XCTAssertEqual(value.total, 999)
        XCTAssertNil(value.percent)
    }

    func testZeroReadsAreDifferentFromAbsentCacheActivity() throws {
        let writes = try usage(#"{"total_tokens":0,"total_usage":{"input_tokens":10,"cache_creation_input_tokens":12}}"#)
        XCTAssertEqual(writes.total, 22)
        XCTAssertEqual(writes.cachePercent, 0)
        let plain = try usage(#"{"total_usage":{"input_tokens":10,"output_tokens":5}}"#)
        XCTAssertNil(plain.cachePercent)
        XCTAssertEqual(plain.total, 15)
    }

    func testRedactedAndMissingStats() throws {
        let redacted = try usage(#"{"context_window_usage_percent":62.3,"total_tokens":0,"total_usage":{"input_tokens":0}}"#)
        XCTAssertEqual(redacted.percent, 62.3)
        XCTAssertNil(redacted.used)
        XCTAssertNil(redacted.total)
        XCTAssertNil(redacted.breakdown)
        XCTAssertEqual(try usage("null"), ChatContextUsage())
        XCTAssertEqual(try usage("false"), ChatContextUsage())
        let totalOnly = try usage(#"{"total_tokens":18,"total_usage":{}}"#)
        XCTAssertEqual(totalOnly.total, 18)
        XCTAssertNil(totalOnly.breakdown)
    }

    func testWindowRatioFallback() throws {
        let value = try usage(#"{"context_window_used_tokens":25,"context_window_max_tokens":200}"#)
        XCTAssertEqual(value.percent, 12.5)
        XCTAssertEqual(value.updating(["type": "usage_update", "used": 50, "size": 0]).percent, 25)
    }
}
