import XCTest
@testable import Codeg

final class TurnExperienceTests: XCTestCase {
    func testRestoringRunningSessionBeforeFirstDelta() {
        let pending: [String: Any] = ["message_id": "p", "blocks": [["type": "text", "text": "go"]]]
        for agent in ["grok", "codex", "antigravity"] {
            func active(_ data: [String: Any]) -> Bool {
                CodegSnapshotParser.parse(data, eventSeq: 17, agentType: agent).hasActiveTurn
            }
            XCTAssertTrue(active(["status": "prompting"]))
            XCTAssertTrue(active(["status": "connected", "pending_user_message": pending]))
            XCTAssertTrue(active(["status": "connected", "live_message": ["started_at": 1_800_000_000]]))
            XCTAssertFalse(active(["status": "connected", "started_at": 1_800_000_000]))
            XCTAssertFalse(active(["status": "disconnected", "pending_user_message": pending]))
        }
    }

    func testActivityBadge() {
        for name in ["Google AntiGravity", "Google Anti Gravity", "anti-gravity", "AGY"] {
            XCTAssertEqual(CodegActivityAttributes.badgeName(name), "AGY")
        }
        XCTAssertEqual(CodegActivityAttributes.badgeName("Codex"), "Codex")
    }

    func testClockDoesNotRestartOnResumeButAllowsNewPrompt() {
        let initial: Int64 = 1_800_000_000_000
        let later = initial + 90_000
        XCTAssertEqual(TurnClock.resolve(previous: initial, incoming: later, now: later), initial)
        XCTAssertEqual(TurnClock.resolve(previous: initial, incoming: nil, now: later), initial)
        XCTAssertEqual(TurnClock.resolve(previous: later, incoming: initial, now: later), initial)
        XCTAssertEqual(TurnClock.resolve(previous: initial, incoming: later, now: later, newTurn: true), later)
    }

    func testSpeechTogglePreservesEarlierDraftAndRespectsEdits() {
        func swap(_ text: String) -> String? {
            SpeechSwap(text: text, prefix: "前缀 ", original: "语音", polished: "语音。")?.replacement
        }
        XCTAssertEqual(swap("前缀 语音"), "前缀 语音。")
        XCTAssertEqual(swap("前缀 语音。"), "前缀 语音")
        XCTAssertNil(swap(""))
        XCTAssertNil(swap("手动编辑"))
    }

    func testSpeechRetryKeepsOrderAndIsBounded() {
        var replay = SpeechReplay()
        replay.append(Data([1]))
        XCTAssertTrue(replay.beginRetry())
        replay.append(Data([2]))
        XCTAssertEqual(replay.chunks, [Data([1]), Data([2])])
        XCTAssertTrue(replay.beginRetry())
        XCTAssertFalse(replay.beginRetry())
        var long = SpeechReplay()
        let chunk = Data(count: AudioProtocol.chunkBytes)
        for _ in 0...3000 { long.append(chunk) }
        XCTAssertFalse(long.canRetry)
        XCTAssertTrue(long.chunks.isEmpty)
        XCTAssertTrue(long.hasAudio)
    }

    func testAgentSuggestionAndWithdrawal() {
        XCTAssertEqual(AcpEvent.parse(["type": "prompt_suggestion", "text": " 运行测试 "]), .promptSuggestion("运行测试"))
        XCTAssertEqual(AcpEvent.parse(["type": "prompt_suggestion", "text": NSNull()]), .promptSuggestion(nil))
        XCTAssertEqual(AcpEvent.parse(["type": "prompt_suggestion", "text": " "]), .promptSuggestion(nil))
    }

    func testCompactionSplitsLiveAndHistory() {
        let event = AcpEvent.parse(["type": "tool_call", "tool_call_id": "c", "title": "Compact",
                                    "meta": ["contextCompaction": ["version": 1]], "status": "in_progress"])
        guard case .toolCall(let call) = event else { return XCTFail("Missing compaction") }
        let segments = LiveTurnSegment.split([LiveBlock(id: "c", kind: .toolCall(call))])
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments.first?.compactionStatus, "in_progress")
        XCTAssertTrue(segments.first?.blocks.isEmpty == true)
        let history = CompactionSection.split([
            .text("before"), .toolUse(id: "c", name: "context_compaction", inputPreview: nil, status: nil),
            .toolResult(id: "c", outputPreview: "summary", isError: false), .text("after")
        ])
        XCTAssertEqual(history.first?.status, "completed")
        XCTAssertEqual(history.map { $0.blocks.count }, [1, 1])
    }
}
