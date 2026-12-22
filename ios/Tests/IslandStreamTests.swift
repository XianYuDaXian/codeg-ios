import XCTest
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
}