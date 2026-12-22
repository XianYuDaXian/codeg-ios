import XCTest
@testable import Codeg

final class IslandInteractionTests: XCTestCase {
    func testCompletedAnswerNeverFallsBackToReasoning() {
        let thought = LiveBlock(id: "t", kind: .thinking("private"))
        let answer = LiveBlock(id: "a", kind: .text("这是最终回复。\n第二行"))
        XCTAssertEqual(ActivityPreview.finalReply([thought, answer, thought]), "这是最终回复。 第二行")
        XCTAssertTrue(ActivityPreview.finalReply([thought]).isEmpty)
        XCTAssertTrue(ActivityPreview.finalReply([]).isEmpty)
    }

    func testHistoryOnlyUsesAnswerAfterLastTool() {
        let work: [ContentBlock] = [.text("稍等，我先读取文件"), .toolResult(id: "t", outputPreview: "输出", isError: false)]
        XCTAssertEqual(ActivityPreview.persistedReply(work + [.thinking("思考")]), "")
        XCTAssertEqual(ActivityPreview.persistedReply(work + [.text("结果"), .thinking("思考")]), "结果")
        let tool = LiveBlock(id: "tool", kind: .toolCall(ToolCallInfo(id: "1", title: "Read", rawInput: #"{"file_path":"App.swift"}"#)))
        XCTAssertEqual(ActivityPreview.detail(for: [tool])?.phase, "读取")
        XCTAssertTrue(ActivityPreview.finalReply([.init(id: "a", kind: .text("处理中")), tool]).isEmpty)
    }

    func testProgressKeepsRecentLinesWithinBudget() {
        XCTAssertEqual(ActivityPreview.latestLine("旧内容\n读取配置\n\n正在核对", limit: 40), "旧内容 读取配置 正在核对")
        XCTAssertEqual(ActivityPreview.latestLine("旧内容\n正在核对", limit: 2), "核对")
    }

    func testActivitySwitchOwnsBackgroundDeliveryEvenWhenLocked() {
        for state in ["waiting", "completed", "failed", "cancelled"] {
            for locked in [false, true] {
                for delivered in [false, true] {
                    XCTAssertEqual(ActivityNotificationRouter.route(state: state, isAppForeground: false,
                        isDeviceLocked: locked, liveActivityEnabled: true, deliveredViaLiveActivity: delivered), .none)
                }
            }
        }
    }

    func testDraftAndRecordingDoNotOverwriteReply() {
        var state = CodegActivityAttributes.ContentState(turnId: "1", activityState: "completed", updatedAt: 1,
                                                         summaryText: "最终回答", commandDescription: "旧工具")
        XCTAssertEqual(state.displayText, "最终回答")
        state.voice = IslandVoice(stage: .recording, text: "实时识别")
        XCTAssertEqual(state.displayText, "实时识别")
        XCTAssertEqual(state.compactPhase, "已完成")
        state.voice = IslandVoice(stage: .draft, text: "待确认")
        XCTAssertEqual(state.displayText, "待确认")
        state.voice = nil
        XCTAssertEqual(state.displayText, "最终回答")
    }

    func testWaveSamplesReflectActualPCM() {
        XCTAssertEqual(IslandMeter.level(Data(repeating: 0, count: 256)), 0)
        XCTAssertGreaterThan(IslandMeter.level(Data(repeating: 64, count: 256)), 0)
    }
}
