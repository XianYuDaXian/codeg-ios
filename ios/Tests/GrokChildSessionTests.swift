import XCTest
@testable import Codeg

final class GrokChildSessionTests: XCTestCase {
    func testGrokAcknowledgementAndHistoryMarker() throws {
        let launch = "Subagent started in background.\nsubagent_id: 01a2-7890 description: task"
        XCTAssertEqual(NativeChildEvent.launchID(launch), "01a2-7890")
        XCTAssertNil(NativeChildEvent.launchID("text containing subagent_id: child"))
        let marker = #"[[codeg-background-task]]{"task_id":"native","status":"completed","result":"done"}"#
        let child = SubagentItem(id: "tool-a", source: .inlineTool(toolCallId: "a"), title: "Translate",
                                  agentName: "Grok", status: "completed", thinkingText: "", outputText: marker,
                                  toolCalls: [], childConversationId: nil)
        let index = GrokChildIndex(agents: [child], tasks: [])
        XCTAssertEqual(index.byTool["a"], "native")
        XCTAssertEqual(index.items.first?.outputText, "done")
        XCTAssertEqual(index.items.first?.status, "completed")
    }

    func testCodexLaunchAndHistory() throws {
        var rows: [SubagentItem] = []
        let launch = #"{"message":"Translate","agent_id":"thread-1","__codegCodexSubagentLaunch":true}"#
        XCTAssertTrue(NativeChildEvent.mergeCodex(call: "a", name: "spawn_agent", input: launch, output: nil, date: nil, into: &rows))
        XCTAssertEqual(rows.first?.status, "launched")
        let wait = #"{"senderThreadId":"p","receiverThreadIds":["thread-1","t2"],"agentsStates":{"thread-1":{"status":"completed","message":"Done"},"t2":{"status":"pendingInit"}}}"#
        XCTAssertTrue(NativeChildEvent.mergeCodex(call: "b", name: "wait", input: wait, output: nil, date: nil, into: &rows))
        XCTAssertTrue(NativeChildEvent.mergeCodex(call: "a", name: "spawn_agent", input: launch, output: nil, date: nil, into: &rows, historical: true))
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.first?.status, "completed")
        XCTAssertEqual(rows.first?.outputText, "Done")
        XCTAssertEqual(rows.last?.status, "queued")
        XCTAssertEqual(GrokChildIndex(agents: rows, tasks: [], grok: false).byTool["a"], "thread-1")
        XCTAssertTrue(NativeChildEvent.mergeCodex(call: "c", name: "spawn_agent", input: nil,
            output: #"{"agent_id":"third"}"#, date: nil, into: &rows, historical: true))
        XCTAssertEqual(rows.last?.childSessionId, "third")
        XCTAssertFalse(NativeChildEvent.mergeCodex(call: "d", name: "bash", input: launch.replacingOccurrences(of: "__codegCodexSubagentLaunch", with: "other"), output: nil, date: nil, into: &rows))
    }

    func testLiveLaunchProgressAndSnapshotShareMetadata() throws {
        let meta = ["grokSubagentSession": ["childSessionId": " child "]]
        var raw: [String: Any] = ["type": "tool_call", "tool_call_id": "call", "meta": meta]
        guard case .toolCall(let call) = AcpEvent.parse(raw) else { return XCTFail("Missing launch") }
        XCTAssertEqual(call.childSessionId, "child")
        raw["type"] = "tool_call_update"
        guard case .toolCallUpdate(_, _, _, _, _, _, _, let id) = AcpEvent.parse(raw) else {
            return XCTFail("Missing progress")
        }
        XCTAssertEqual(id, "child")
        XCTAssertEqual(CodegJSONRead.snapshotTool(["id": "call", "meta": meta] as [String: Any])?.childSessionId, "child")
        XCTAssertNil(GrokChildReference.live(["meta": ["grokSubagentSession": ["childSessionId": 1]]]))
        XCTAssertNil(GrokChildReference.task(["child_session_id": "   "]))
    }

    func testLaunchShapeAndAsyncDelta() throws {
        var input: [String: Any] = ["variant": "Task", "description": "job", "prompt": "work", "run_in_background": true]
        XCTAssertTrue(GrokChildReference.isLaunch(input))
        input["task_id"] = "poll-existing"
        XCTAssertFalse(GrokChildReference.isLaunch(input))
        let event = AcpEvent.parse(["type": "async_task", "delta": ["task_id": "t", "child_session_id": "native"]])
        guard case .asyncTask(let delta) = event else { return XCTFail("Missing delta") }
        XCTAssertEqual(delta.childSessionId, "native")
    }

    func testHistoryPairsStatsByCallAndPrefersMeta() throws {
        let json = """
        {"turns":[{"id":"turn","role":"assistant","blocks":[
            {"type":"tool_use","tool_use_id":"a","tool_name":"Task"},
            {"type":"tool_use","tool_use_id":"b","tool_name":"Task","meta":{"grokSubagentSession":{"childSessionId":"live"}}},
            {"type":"tool_result","tool_use_id":"b","agent_stats":{"child_session_id":"old"}},
            {"type":"tool_result","tool_use_id":"a","agent_stats":{"child_session_id":"historical"}}
        ]}]}
        """
        let detail = try CodegJSON.decode(GrokChildTranscript.self, from: Data(json.utf8))
        let blocks = try XCTUnwrap(detail.turns.first).blocks
        let piece = try XCTUnwrap(turnPieces(blocks).first)
        guard case .toolGroup(let tools) = piece.body else { return XCTFail("Missing tool rows") }
        XCTAssertEqual(tools.compactMap(\.toolCallId), ["a", "b"])
        XCTAssertEqual(tools.compactMap(\.childSessionId), ["historical", "live"])
        XCTAssertEqual(ToolStepClassifier.describe(tools[0]).kind, .agent)
    }

    func testTaskOnlyAndMergedChildKeepStopTargetSeparateFromNativeId() throws {
        let task = try XCTUnwrap(CodegJSONRead.asyncTaskRecord([
            "taskId": "stop-target", "childSessionId": "native", "toolCallId": "call", "canStop": true
        ] as [String: Any]))
        let shell = try XCTUnwrap(CodegJSONRead.asyncTaskRecord(["task_id": "shell", "task_type": "shell"]))
        let initial = GrokChildIndex(agents: [], tasks: [task, shell])
        XCTAssertEqual(initial.items.first?.childSessionId, "native")
        XCTAssertEqual(initial.byTool["call"], "native")
        XCTAssertEqual(initial.background, [shell])
        let launch = SubagentItem(
            id: "tool-call", source: .inlineTool(toolCallId: "call"), title: "Review", agentName: "Grok",
            prompt: nil, status: "completed", thinkingText: "", outputText: "", toolCalls: [], childConversationId: nil
        )
        let database = SubagentItem(
            id: "conv-1", source: .childConversation(conversationId: 1), title: "DB", agentName: "Grok",
            prompt: nil, status: "completed", thinkingText: "", outputText: "", toolCalls: [],
            childConversationId: 1, childSessionId: "native"
        )
        let merged = GrokChildIndex(agents: [launch, database], tasks: [task, shell])
        XCTAssertEqual(merged.items.count, 1)
        XCTAssertEqual(merged.items.first?.childConversationId, 1)
        XCTAssertEqual(merged.items.first?.stopTaskId, "stop-target")
        XCTAssertEqual(merged.items.first?.isRunning, true)
        var stopped = task
        stopped.state = "stopped"
        stopped.childSessionId = nil
        var linked = launch
        linked.childSessionId = "native"
        let settled = GrokChildIndex(agents: [linked], tasks: [stopped])
        XCTAssertNil(settled.items.first?.stopTaskId)
        XCTAssertTrue(settled.background.isEmpty)
        XCTAssertEqual(settled.items.first?.status, "stopped")
    }

    func testStepDescriptionKeepsScrollableTextSeparateFromCompactSummary() throws {
        let prefix = String(repeating: "检查命令输出和状态，", count: 12)
        for key in ["description", "toolSummary"] {
            let payload = ["arguments": ["command": "git status", key: prefix + "\n 查看最后一项"]]
            let input = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
            let tool = ToolPieceData(id: "long", name: "run_terminal_command", kind: "execute",
                                     status: "running", input: input, output: nil, isError: false)
            let step = ToolStepClassifier.describe(tool)
            XCTAssertEqual(step.fullDescription, prefix + " 查看最后一项")
            XCTAssertLessThanOrEqual(step.target.count, 68)
            XCTAssertFalse(step.compactSummary.contains("最后一项"))
        }
    }

    func testCommandStepPrefersDescriptionOverRawCommand() {
        let described = ToolPieceData(
            id: "cmd-1",
            name: "run_terminal_command",
            kind: "execute",
            status: "completed",
            input: #"{"command":"Get-Process codeg-server\nWrite-Host done","description":"升级本机前记录服务进程和语音接口状态。"}"#,
            output: nil,
            isError: false
        )
        let describedDesc = ToolStepClassifier.describe(described)
        XCTAssertEqual(describedDesc.kind, .command)
        XCTAssertEqual(describedDesc.target, "升级本机前记录服务进程和语音接口状态。")
        XCTAssertEqual(describedDesc.fullDescription, "升级本机前记录服务进程和语音接口状态。")
        XCTAssertFalse(describedDesc.isMonospaceTarget)
        XCTAssertNil(describedDesc.extraLinesBadge)

        let rawOnly = ToolPieceData(
            id: "cmd-2",
            name: "run_terminal_command",
            kind: "execute",
            status: "completed",
            input: #"{"command":"git status\ngit diff"}"#,
            output: nil,
            isError: false
        )
        let rawDesc = ToolStepClassifier.describe(rawOnly)
        XCTAssertEqual(rawDesc.kind, .command)
        XCTAssertEqual(rawDesc.target, "git status")
        XCTAssertNil(rawDesc.fullDescription)
        XCTAssertTrue(rawDesc.isMonospaceTarget)
        XCTAssertEqual(rawDesc.extraLinesBadge, "+1 行")
    }
}
