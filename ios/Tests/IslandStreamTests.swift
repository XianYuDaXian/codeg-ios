import XCTest
import UIKit
import CoreMedia
@testable import Codeg

final class IslandStreamTests: XCTestCase {
    @MainActor
    func testQuietBurstDeliversLastFragmentAndStopCancelsPendingText() async throws {
        let chat = ChatSession(client: CodegClient(baseURL: "https://example.invalid", token: ""),
                               serverId: UUID(), agentType: "codex", agentDisplayName: "Codex",
                               conversation: nil, folder: nil)
        var frames: [ActivitySignal] = []
        chat.onActivity = { frames.append($0) }
        for part in ["用户", "需要", "查看今天的新闻", "，正在核实来源"] {
            chat.apply(["type": "thinking", "text": part])
        }
        try await Task.sleep(for: .milliseconds(1350))
        XCTAssertEqual(frames.last?.summaryText, "用户需要查看今天的新闻，正在核实来源")
        XCTAssertLessThan(frames.count, 4)
        chat.apply(["type": "content_delta", "text": "正在回答"])
        chat.apply(["type": "content_delta", "text": "已关闭会话"])
        chat.stop()
        let count = frames.count
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(frames.count, count)
    }

    func testStreamKeepsFourShortLinesAndRespectsTailLimit() {
        let raw = "之前的输出\n读取配置\n核对版本\n执行测试\n验证结果"
        XCTAssertEqual(ActivityPreview.latestLine(raw, limit: 100), "读取配置 核对版本 执行测试 验证结果")
        XCTAssertEqual(ActivityPreview.latestLine(raw, limit: 4), "验证结果")
    }
    @MainActor
    func testIslandWrapsBelowFullWidthWithoutCoveringButtons() throws {
        for width in [CGFloat(266), 304, 350, 390] {
            for buttons in [CGFloat(148), 176, 186] {
                let lines = IslandTextFlow.lines(String(repeating: "连", count: 140),
                    width: width, fontSize: 13, fullRows: 2, buttons: buttons)
                XCTAssertEqual(lines.count, 4)
                for (i, line) in lines.enumerated() {
                    XCTAssertEqual(line.fade, i == 3)
                    let actual = (line.text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 13)]).width
                    XCTAssertLessThanOrEqual(actual, i < 2 ? width : width - buttons - 8)
                }
                let exact = lines.map(\.text).joined()
                let fitting = IslandTextFlow.lines(exact, width: width, fontSize: 13, fullRows: 2, buttons: buttons)
                XCTAssertEqual(fitting.map(\.text).joined(), exact)
                XCTAssertFalse(fitting.contains(where: \.fade))
            }
        }
    }

    @MainActor
    func testIslandFullButtonRowAndEmoji() {
        let lines = IslandTextFlow.lines("工作中👨‍👩‍👧‍👦", width: 290, fontSize: 13, fullRows: 2, buttons: nil)
        XCTAssertEqual(lines.first?.text, "工作中👨‍👩‍👧‍👦")
        XCTAssertEqual(lines.first?.fade, false)
        let long = IslandTextFlow.lines(String(repeating: "权限确认", count: 40), width: 290, fontSize: 13, fullRows: 2, buttons: nil)
        XCTAssertEqual(long.count, 2)
        XCTAssertEqual(long.last?.fade, true)
    }

    @MainActor
    func testPictureRendersProgressAndHidesApprovalText() throws {
        var signal = ActivitySignal(sessionId: "21", turnId: "4", state: CodegActivityState.running,
                                    sessionTitle: "测试", agentName: "Codex", phaseLabel: "正在思考",
                                    summaryText: "核对输出")
        let frame = SessionPictureFrame(signal)
        XCTAssertEqual(frame.body, signal.summaryText)
        let sample = try XCTUnwrap(frame.sample())
        XCTAssertTrue(CMSampleBufferIsValid(sample))
        let format = try XCTUnwrap(CMSampleBufferGetFormatDescription(sample))
        let size = CMVideoFormatDescriptionGetDimensions(format)
        XCTAssertEqual(size.width, 640)
        XCTAssertEqual(size.height, 320)
        signal.state = CodegActivityState.waiting
        signal.summaryText = "不要展示审批内容"
        XCTAssertFalse(SessionPictureFrame(signal).body.contains(signal.summaryText))
    }

    @MainActor
    func testContinuousProgressAndRecordingAlwaysShowLatestWords() {
        for (count, controls) in [(1, nil as CGFloat?), (2, CGFloat(154))] {
            for n in 1...8 {
                let latest = "进度" + String(n)
                let text = String(repeating: "连续更新的内容", count: 16) + latest
                let lines = IslandTextFlow.lines(text, width: 266, fontSize: 13, fullRows: count,
                                                 buttons: controls, followTail: true)
                XCTAssertTrue(lines.map(\.text).joined().hasSuffix(latest))
                XCTAssertEqual(lines.first?.fade, true)
                XCTAssertFalse(lines.dropFirst().contains(where: \.fade))
            }
        }
        let short = IslandTextFlow.lines("短句", width: 266, fontSize: 13, fullRows: 1, buttons: nil, followTail: true)
        XCTAssertEqual(short.first?.fade, false)
    }

    @MainActor
    func testTrailingThoughtCannotReplacePermissionRequest() async throws {
        let chat = ChatSession(client: CodegClient(baseURL: "https://example.invalid", token: ""),
                               serverId: UUID(), agentType: "codex", agentDisplayName: "Codex",
                               conversation: nil, folder: nil)
        var frames: [ActivitySignal] = []
        chat.onActivity = { frames.append($0) }
        chat.apply(["type": "thinking", "text": "准备"])
        chat.apply(["type": "thinking", "text": "检查"])
        chat.apply(["type": "permission_request", "request_id": "ask1"])
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(frames.last?.pendingRequestId, "ask1")
        XCTAssertEqual(frames.last?.state, CodegActivityState.waiting)
        chat.stop()
    }
}
