import XCTest
import UIKit
import SwiftUI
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
    func testFullWidthAnswerFadesOnlyOnOverflow() {
        for width in [CGFloat(266), 304, 350, 390] {
            let lines = IslandTextFlow.lines(String(repeating: "连", count: 240), width: width, fontSize: 13, fullRows: 6)
            XCTAssertEqual(lines.count, 6)
            for (i, line) in lines.enumerated() {
                XCTAssertEqual(line.fade, i == 5)
                XCTAssertEqual(line.width, width)
                let actual = (line.text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 13)]).width
                XCTAssertLessThanOrEqual(actual, width)
            }
            let exact = lines.map(\.text).joined()
            let fitting = IslandTextFlow.lines(exact, width: width, fontSize: 13, fullRows: 6)
            XCTAssertEqual(fitting.map(\.text).joined(), exact)
            XCTAssertFalse(fitting.contains(where: \.fade))
        }
    }

    @MainActor
    func testShortReplyKeepsCombinedEmoji() {
        let lines = IslandTextFlow.lines("工作中👨‍👩‍👧‍👦", width: 290, fontSize: 13, fullRows: 6)
        XCTAssertEqual(lines.first?.text, "工作中👨‍👩‍👧‍👦")
        XCTAssertEqual(lines.first?.fade, false)
    }

    func testActivityPayloadWorksAcrossWidgetUpgrades() throws {
        struct LegacyState: Decodable { let isRecordingVoice: Bool }
        let script = IslandScript.demo
        for index in script.steps.indices {
            let frame = script.frame(index, start: Date(), revision: 1)
            let data = try JSONEncoder().encode(frame)
            XCTAssertFalse(try JSONDecoder().decode(LegacyState.self, from: data).isRecordingVoice)
            var previous = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            previous.removeValue(forKey: "isRecordingVoice")
            let restored = try JSONDecoder().decode(CodegActivityAttributes.ContentState.self,
                                                   from: JSONSerialization.data(withJSONObject: previous))
            XCTAssertEqual(restored.displayText, frame.displayText)
            XCTAssertEqual(restored.detail?.steps, frame.detail?.steps)
            XCTAssertTrue(restored.actions.isEmpty)
        }
    }

    func testWidgetMeasurementProposalsStayBounded() {
        for height: CGFloat in [.infinity, -.infinity, .nan, .greatestFiniteMagnitude, 0, -10] {
            XCTAssertTrue((1...IslandStep.limit).contains(IslandStep.capacity(height: height, fontSize: 13)))
        }
        XCTAssertEqual(IslandStep.capacity(height: 100, fontSize: 13), 5)
        XCTAssertEqual(IslandStep.capacity(height: 114, fontSize: 13), 6)
    }

    @MainActor
    func testContinuousProgressAlwaysShowsLatestWords() {
        for count in [1, 2] {
            for n in 1...8 {
                let latest = "进度" + String(n)
                let text = String(repeating: "连续更新的内容", count: 16) + latest
                let lines = IslandTextFlow.lines(text, width: 266, fontSize: 13, fullRows: count,
                                                 followTail: true)
                XCTAssertTrue(lines.map(\.text).joined().hasSuffix(latest))
                XCTAssertEqual(lines.first?.fade, true)
                XCTAssertFalse(lines.dropFirst().contains(where: \.fade))
            }
        }
        let short = IslandTextFlow.lines("短句", width: 266, fontSize: 13, fullRows: 1, followTail: true)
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

    @MainActor
    func testBurstPreservesIntermediateCommandsWithRepeatedDescriptions() throws {
        let chat = ChatSession(client: CodegClient(baseURL: "https://example.invalid", token: ""),
                               serverId: UUID(), agentType: "codex", agentDisplayName: "Codex",
                               conversation: nil, folder: nil)
        var frames: [ActivitySignal] = []
        chat.onActivity = { frames.append($0) }
        chat.apply(["type": "thinking", "text": "准备"])
        for i in 1...8 {
            chat.apply(["type": "tool_call", "tool_call_id": "tool-\(i)", "title": "Bash",
                        "raw_input": ["description": "核对版本", "command": "private"]])
        }
        let rows = try XCTUnwrap(frames.last?.detail?.steps)
        XCTAssertEqual(rows.map(\.id), [3, 4, 5, 6, 7, 8])
        XCTAssertEqual(rows.map(\.text), Array(repeating: "核对版本", count: 6))
        chat.stop()
    }

    @MainActor
    func testRenderTimelineAtExpandedAndReducedSizes() throws {
        let script = IslandScript.demo
        for width: CGFloat in [270, 326, 360, 376] {
            for height: CGFloat in [76, 95, 114] {
                for index in [0, script.steps.count - 2, script.steps.count - 1] {
                    let frame = script.frame(index, start: Date(), revision: 1)
                    let content = IslandProgressLayout(state: frame, reduceMotion: height == 76)
                        .frame(width: width, height: height)
                    let image = try XCTUnwrap(ImageRenderer(content: content).uiImage)
                    XCTAssertEqual(image.size, CGSize(width: width, height: height))
                    let pixels = try XCTUnwrap(image.cgImage?.dataProvider?.data)
                    let bytes = try XCTUnwrap(CFDataGetBytePtr(pixels))
                    let visible = UnsafeBufferPointer(start: bytes, count: CFDataGetLength(pixels)).filter { $0 > 0 }
                    XCTAssertGreaterThan(visible.count, 100, "Empty timeline at frame \(index)")
                }
            }
        }
    }

    @MainActor
    func testExpandedIslandShowsCommandWithTrailingFadeAndProtectsLockScreen() throws {
        let tool = ToolCallInfo(id: "shell", title: "Bash", rawInput: #"{"arguments":{"command":"git diff --stat -- ios/App/Views/ChatView.swift","description":"检查变更"}}"#)
        let step = try XCTUnwrap(ActivityPreview.steps(in: [.init(id: "shell", kind: .toolCall(tool))]).last)
        XCTAssertEqual(step.text, "检查变更")
        XCTAssertEqual(step.display(expanded: false), "检查变更")
        XCTAssertEqual(step.display(expanded: true), "git diff --stat -- ios/App/Views/ChatView.swift")
        let lines = IslandTextFlow.lines(step.display(expanded: true), width: 138, fontSize: 13, fullRows: 1)
        XCTAssertTrue(lines.first?.text.hasPrefix("git diff") == true)
        XCTAssertEqual(lines.last?.fade, true)
        XCTAssertEqual(ActivityPreview.shellPreview(#"{"cmd":["/bin/bash","-lc","swift test"]}"#), "swift test")
        XCTAssertEqual(ActivityPreview.shellPreview(#"{"input":{"CommandLine":"npm run build"}}"#), "npm run build")
        for value in ["curl -H 'Authorization: Bearer sensitive'", "export API_KEY=sensitive", "git clone https://user:sensitive@example.com", "tool --password sensitive"] {
            let raw = String(decoding: try JSONEncoder().encode(["command": value]), as: UTF8.self)
            XCTAssertFalse(ActivityPreview.shellPreview(raw)?.contains("sensitive") == true)
        }
    }

    @MainActor
    func testFileDiffStaysSingleLineWithFadeAndColorsOnIslandAndLockScreen() throws {
        let rawInput = #"{"file_path":"/Users/xianyu/Temp/ego-benbu/make_shaokeban_guide.py","old_string":"old1\nold2","new_string":"new1\nnew2\nnew3\nnew4"}"#
        let tool = ToolCallInfo(id: "edit-1", title: "Edit", rawInput: rawInput)
        let step = try XCTUnwrap(ActivityPreview.steps(in: [.init(id: "edit-1", kind: .toolCall(tool))]).last)
        XCTAssertEqual(step.label, "编辑")
        XCTAssertEqual(step.additions, 4)
        XCTAssertEqual(step.deletions, 2)
        XCTAssertTrue(step.hasDiff)
        XCTAssertFalse(step.text.contains("+4"))
        XCTAssertTrue(step.text.hasSuffix("make_shaokeban_guide.py"))
        XCTAssertTrue(step.prefersSingleLine(expanded: true))
        XCTAssertTrue(step.prefersSingleLine(expanded: false))

        // Legacy encoded step without additions/deletions still decodes cleanly.
        let legacy = try JSONDecoder().decode(
            IslandStep.self,
            from: Data(#"{"id":1,"label":"编辑","text":"App.swift"}"#.utf8)
        )
        XCTAssertNil(legacy.additions)
        XCTAssertNil(legacy.deletions)
        XCTAssertFalse(legacy.hasDiff)
        XCTAssertTrue(legacy.prefersSingleLine(expanded: true))
        XCTAssertTrue(legacy.prefersSingleLine(expanded: false))

        // Single-line path flow fills past `/` separators instead of breaking early and fades only on overflow.
        let longPath = "…/Temp/ego-benbu/make_shaokeban_guide.py"
        let clipped = IslandTextFlow.lines(longPath, width: 170, fontSize: 13, fullRows: 1)
        XCTAssertEqual(clipped.count, 1)
        XCTAssertEqual(clipped.first?.fade, true)
        XCTAssertTrue(clipped.first?.text.contains("make_") == true)
        let fitting = IslandTextFlow.lines("App.swift", width: 170, fontSize: 13, fullRows: 1)
        XCTAssertEqual(fitting.count, 1)
        XCTAssertEqual(fitting.first?.fade, false)

        func inspectBitmap(step: IslandStep, width: CGFloat, height: CGFloat, expanded: Bool) throws
            -> (topPixels: Int, bottomPixels: Int, greenPixels: Int, redPixels: Int) {
            var state = CodegActivityAttributes.ContentState(
                turnId: "diff",
                activityState: CodegActivityState.running,
                updatedAt: 1,
                phaseLabel: "编辑"
            )
            state.detail = IslandDetail(phase: "编辑", tool: step.text,
                                        additions: step.additions, deletions: step.deletions, steps: [step])
            let renderer = ImageRenderer(
                content: IslandProgressLayout(state: state, expanded: expanded, reduceMotion: true)
                    .frame(width: width, height: height)
            )
            renderer.scale = 1
            let cg = try XCTUnwrap(renderer.cgImage)
            let w = cg.width
            let h = cg.height
            var rgba = [UInt8](repeating: 0, count: w * h * 4)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            let ctx = try XCTUnwrap(CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8,
                                              bytesPerRow: w * 4, space: colorSpace, bitmapInfo: bitmapInfo))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            let capacity = IslandStep.capacity(height: height, fontSize: 13)
            let rowHeight = Int(ceil(height / CGFloat(capacity)))
            let cutoffY = max(0, h - rowHeight - 2)
            var topPixels = 0
            var bottomPixels = 0
            var greenPixels = 0
            var redPixels = 0
            for y in 0..<h {
                for x in 0..<w {
                    let i = (y * w + x) * 4
                    let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2]), a = Int(rgba[i + 3])
                    guard a > 20 else { continue }
                    if y < cutoffY { topPixels += 1 } else { bottomPixels += 1 }
                    if x >= 50 {
                        if g > r * 2 && g * 2 > b * 3 { greenPixels += 1 }
                        if r > g * 2 && r > b * 2 { redPixels += 1 }
                    }
                }
            }
            return (topPixels, bottomPixels, greenPixels, redPixels)
        }

        // Both Dynamic Island (expanded, height 100) and Lock Screen Live Activity (height 114):
        // strictly 1 row (no pixels above the bottom row), with both green (+243) and red (−12) pixels.
        let bothDiff = IslandStep(id: 0, label: "编辑", text: longPath, additions: 243, deletions: 12)
        for (expanded, width, height) in [(true, CGFloat(300), CGFloat(100)), (false, CGFloat(320), CGFloat(114))] {
            let stats = try inspectBitmap(step: bothDiff, width: width, height: height, expanded: expanded)
            XCTAssertEqual(stats.topPixels, 0, "File diff wrapped beyond 1 row (expanded=\(expanded))")
            XCTAssertGreaterThan(stats.bottomPixels, 50, "Missing rendered diff row (expanded=\(expanded))")
            XCTAssertGreaterThan(stats.greenPixels, 10, "Missing green additions color (expanded=\(expanded))")
            XCTAssertGreaterThan(stats.redPixels, 10, "Missing red deletions color (expanded=\(expanded))")
        }

        // Add-only diff (+243, −0) renders green without red; delete-only renders red without green.
        let addOnly = IslandStep(id: 1, label: "编辑", text: longPath, additions: 243, deletions: 0)
        let addStats = try inspectBitmap(step: addOnly, width: 300, height: 100, expanded: true)
        XCTAssertEqual(addStats.topPixels, 0)
        XCTAssertGreaterThan(addStats.bottomPixels, 50)
        XCTAssertGreaterThan(addStats.greenPixels, 10)
        XCTAssertEqual(addStats.redPixels, 0)

        let delOnly = IslandStep(id: 2, label: "编辑", text: longPath, additions: 0, deletions: 18)
        let delStats = try inspectBitmap(step: delOnly, width: 320, height: 114, expanded: false)
        XCTAssertEqual(delStats.topPixels, 0)
        XCTAssertGreaterThan(delStats.bottomPixels, 50)
        XCTAssertEqual(delStats.greenPixels, 0)
        XCTAssertGreaterThan(delStats.redPixels, 10)
    }

    @MainActor
    func testUpdateOnlyCompactionKeepsItsPositionAndSettles() {
        for agent in ["codex", "antigravity"] {
            let chat = ChatSession(client: CodegClient(baseURL: "https://example.invalid", token: ""),
                                   serverId: UUID(), agentType: agent, agentDisplayName: agent, conversation: nil, folder: nil)
            chat.apply(["type": "thinking", "text": "before"])
            chat.apply(["type": "tool_call_update", "tool_call_id": "one", "status": "in_progress",
                        "meta": ["contextCompaction": ["version": 1]]])
            XCTAssertTrue(chat.isCompacting)
            chat.apply(["type": "tool_call_update", "tool_call_id": "one", "status": "completed"])
            XCTAssertFalse(chat.isCompacting)
            chat.apply(["type": "thinking", "text": "after"])
            for _ in 0..<2 {
                chat.apply(["type": "tool_call_update", "tool_call_id": "two", "status": "completed",
                            "title": "Context compaction"])
            }
            let segments = LiveTurnSegment.split(chat.liveBlocks)
            XCTAssertEqual(segments.map(\.id), ["start", "compact-one"])
            XCTAssertEqual(segments.map { $0.blocks.count }, [1, 1])
            XCTAssertEqual(segments.compactMap(\.compactionStatus), ["completed", "completed"])
            chat.stop()
        }
    }

    @MainActor
    func testCompactionLifecycleEmitsLiveAndCompletedActivitySignals() throws {
        let chat = ChatSession(
            client: CodegClient(baseURL: "https://example.invalid", token: ""),
            serverId: UUID(),
            agentType: "grok",
            agentDisplayName: "Grok",
            conversation: nil,
            folder: nil
        )
        var frames: [ActivitySignal] = []
        chat.onActivity = { frames.append($0) }

        chat.apply([
            "type": "tool_call",
            "tool_call_id": "cmp-1",
            "title": "Compacting",
            "status": "in_progress",
            "meta": ["contextCompaction": true]
        ])
        XCTAssertEqual(frames.last?.state, CodegActivityState.running)
        XCTAssertEqual(frames.last?.phaseLabel, "正在压缩上下文")
        XCTAssertEqual(frames.last?.detail?.phase, "压缩")
        XCTAssertEqual(frames.last?.detail?.steps?.last?.label, "压缩")
        XCTAssertEqual(frames.last?.detail?.steps?.last?.text, "正在压缩上下文…")

        chat.apply([
            "type": "tool_call_update",
            "tool_call_id": "cmp-1",
            "status": "completed"
        ])
        XCTAssertEqual(frames.last?.phaseLabel, "上下文已压缩")
        XCTAssertEqual(frames.last?.detail?.steps?.last?.text, "上下文已压缩")

        chat.apply([
            "type": "turn_complete",
            "stop_reason": "end_turn"
        ])
        XCTAssertEqual(frames.last?.state, CodegActivityState.completed)
        XCTAssertEqual(frames.last?.phaseLabel, "上下文已压缩")
        XCTAssertEqual(frames.last?.summaryText, "上下文已压缩")
        chat.stop()
    }

}
