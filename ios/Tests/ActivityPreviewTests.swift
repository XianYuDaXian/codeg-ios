import XCTest
import UIKit
@testable import Codeg

final class ActivityPreviewTests: XCTestCase {
    func testRefreshDelayOnlyCoalescesSamePhase() {
        let thinking = ActivityRefreshPhase(state: "running", label: "正在思考", command: nil)
        let tool = ActivityRefreshPhase(state: "running", label: "正在思考", command: "读取文件")
        let reply = ActivityRefreshPhase(state: "running", label: "正在回复", command: nil)
        let done = ActivityRefreshPhase(state: "completed", label: "回复已完成", command: nil)
        XCTAssertEqual(thinking.delay(after: nil, elapsed: 0, newTurn: false), 0)
        XCTAssertEqual(thinking.delay(after: thinking, elapsed: 0.25, newTurn: false), 0.75)
        XCTAssertEqual(thinking.delay(after: thinking, elapsed: 5, newTurn: false), 0)
        XCTAssertEqual(tool.delay(after: thinking, elapsed: 0, newTurn: false), 0)
        XCTAssertEqual(reply.delay(after: tool, elapsed: 0, newTurn: false), 0)
        XCTAssertEqual(done.delay(after: reply, elapsed: 0, newTurn: false), 0)
        XCTAssertEqual(done.delay(after: done, elapsed: 0, newTurn: false), 0)
        XCTAssertEqual(reply.delay(after: reply, elapsed: 0, newTurn: true), 0)
    }

    func testChangingFocusRejectsLateUpdatesFromOldChat() {
        var focus = ActivityFocus()
        XCTAssertTrue(focus.select("server|1"))
        XCTAssertTrue(focus.accepts("server|1"))
        XCTAssertTrue(focus.select(nil))
        XCTAssertFalse(focus.accepts("server|1"))
        XCTAssertTrue(focus.select("server|2"))
        XCTAssertFalse(focus.accepts("server|1"))
        XCTAssertFalse(focus.accepts("other|2"))
        XCTAssertTrue(focus.accepts("server|2"))
    }

    func testTaskLogIncludesLinesBeyondPreview() {
        XCTAssertEqual(TaskLogSnapshot("success\r\n").lineCount, 1)
        XCTAssertEqual(TaskLogSnapshot("").lineCount, 0)
        let text = String(repeating: "监控输出\n", count: 50_000) + "最后一行"
        let log = TaskLogSnapshot(text)
        XCTAssertGreaterThan(log.byteCount, 512_000)
        XCTAssertEqual(log.lineCount, 50_001)
        XCTAssertTrue(log.text.hasSuffix("最后一行"))
    }

    @MainActor
    func testDesktopIconsAreBundled() async {
        XCTAssertEqual(DesktopAgentIcon.types.count, 20)
        for type in DesktopAgentIcon.types {
            XCTAssertEqual(DesktopAgentIcon.type(for: type), type)
            XCTAssertNotNil(UIImage(named: "agent-" + type), type)
        }
        XCTAssertEqual(DesktopAgentIcon.type(for: "Grok Build"), "grok")
        XCTAssertEqual(DesktopAgentIcon.type(for: "Codex CLI"), "codex")
        XCTAssertEqual(DesktopAgentIcon.type(for: "AGY"), "antigravity")
    }

    func testOnlyShowActiveDescription() {
        var tool = ToolCallInfo(id: "x", status: "in_progress", rawInput: #"{"command":"private","description":"核对渲染结果"}"#)
        XCTAssertEqual(ActivityPreview.command(in: [.init(id: "x", kind: .toolCall(tool))]), "核对渲染结果")
        tool.status = "completed"
        XCTAssertNil(ActivityPreview.command(in: [.init(id: "x", kind: .toolCall(tool))]))
        tool.status = "running"
        tool.rawInput = #"{"command":"private"}"#
        XCTAssertNil(ActivityPreview.command(in: [.init(id: "x", kind: .toolCall(tool))]))
    }

    func testOnlyFinalAnswerExpandsAfterSilentProgress() {
        XCTAssertEqual(ActivityPreview.latestLine(String(repeating: "旧", count: 800) + "最新", limit: 2), "最新")
        var frame = CodegActivityAttributes.ContentState(turnId: "t", activityState: "running", updatedAt: 1,
                                                        phaseLabel: "正在思考", summaryText: "正文")
        for label in ["开始", "命令", "读取", "搜索", "删除", "编辑", "正在思考", "正在回复"] {
            frame.phaseLabel = label
            XCTAssertFalse(ActivityPreview.shouldAlertFinal(frame, current: nil))
        }
        for state in ["failed", "cancelled"] {
            frame.activityState = state
            XCTAssertFalse(ActivityPreview.shouldAlertFinal(frame, current: nil))
        }
        frame.activityState = "completed"
        frame.summaryText = "  "
        XCTAssertFalse(ActivityPreview.shouldAlertFinal(frame, current: nil))
        let waitingForAnswer = frame
        frame.summaryText = "最终回答"
        XCTAssertTrue(ActivityPreview.shouldAlertFinal(frame, current: waitingForAnswer))
        XCTAssertFalse(ActivityPreview.shouldAlertFinal(frame, current: frame))
    }

    func testSuggestionOnlyUsableAfterCompletion() {
        var state = CodegActivityAttributes.ContentState(turnId: "t", activityState: "running", updatedAt: 1,
            phaseLabel: "正在思考", promptSuggestion: "执行测试", connectionId: "c")
        XCTAssertEqual(state.compactPhase, "思考")
        state.commandDescription = "核对配置"
        XCTAssertEqual(state.compactPhase, "命令")
        XCTAssertNil(state.usableSuggestion)
        state.activityState = "completed"
        XCTAssertEqual(state.usableSuggestion, "执行测试")
        state.promptSuggestion = nil
        XCTAssertNil(state.usableSuggestion)
    }
}
