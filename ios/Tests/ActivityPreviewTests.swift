import XCTest
import UIKit
@testable import Codeg

final class ActivityPreviewTests: XCTestCase {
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

    func testLongThoughtAdvancesAndAlertsAreSpaced() {
        XCTAssertEqual(ActivityPreview.latestLine(String(repeating: "旧", count: 800) + "最新", limit: 2), "最新")
        XCTAssertFalse(ActivityPreview.shouldExpand(state: "running", newTurn: false, newCommand: true, elapsed: 4))
        XCTAssertTrue(ActivityPreview.shouldExpand(state: "running", newTurn: false, newCommand: true, elapsed: 12))
        XCTAssertTrue(ActivityPreview.shouldExpand(state: "running", newTurn: false, newCommand: false, elapsed: 30))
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
