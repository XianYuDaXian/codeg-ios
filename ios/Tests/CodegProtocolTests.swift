import XCTest
@testable import Codeg

final class CodegProtocolTests: XCTestCase {
    func testConversationSummaryDecodesSnakeCase() throws {
        let json = """
        {
          "id": 12,
          "folder_id": 3,
          "title": "Fix login",
          "agent_type": "grok",
          "status": "in_progress",
          "kind": "chat",
          "model": null,
          "git_branch": null,
          "external_id": "sess-1",
          "message_count": 4,
          "created_at": "2026-04-01T00:00:00Z",
          "updated_at": "2026-04-02T00:00:00Z",
          "pinned_at": null,
          "parent_id": null
        }
        """.data(using: .utf8)!
        let summary = try CodegJSON.decode(DbConversationSummary.self, from: json)
        XCTAssertEqual(summary.id, 12)
        XCTAssertEqual(summary.folderId, 3)
        XCTAssertEqual(summary.title, "Fix login")
        XCTAssertEqual(summary.agentType, "grok")
        XCTAssertEqual(summary.status, "in_progress")
        XCTAssertEqual(summary.kind, "chat")
        XCTAssertNil(summary.model)
        XCTAssertNil(summary.gitBranch)
        XCTAssertEqual(summary.externalId, "sess-1")
        XCTAssertEqual(summary.messageCount, 4)
        XCTAssertEqual(summary.createdAt, "2026-04-01T00:00:00Z")
        XCTAssertEqual(summary.updatedAt, "2026-04-02T00:00:00Z")
        XCTAssertNil(summary.pinnedAt)
        XCTAssertNil(summary.parentId)
    }

    func testConversationDetailDecodesContentBlocks() throws {
        let json = """
        {
          "summary": {
            "id": 12, "folder_id": 3, "title": null, "agent_type": "grok",
            "message_count": 1
          },
          "turns": [{
            "id": "turn-0",
            "role": "assistant",
            "blocks": [
              {"type": "text", "text": "hello"},
              {"type": "thinking", "text": "hmm"},
              {"type": "tool_use", "tool_use_id": "call_1", "tool_name": "Bash", "input_preview": "ls", "status": "in_progress"},
              {"type": "tool_result", "tool_use_id": "call_1", "output_preview": "ok", "is_error": false},
              {"type": "turn_error", "message": "boom"},
              {"type": "plan", "entries": [{"content": "step", "priority": "high", "status": "pending"}]},
              {"type": "mystery"}
            ],
            "timestamp": "2026-04-01T00:00:00Z"
          }]
        }
        """.data(using: .utf8)!
        let detail = try CodegJSON.decode(DbConversationDetail.self, from: json)
        XCTAssertEqual(detail.summary.id, 12)
        XCTAssertEqual(detail.turns.count, 1)
        XCTAssertEqual(detail.turns[0].blocks, [
            .text("hello"),
            .thinking("hmm"),
            .toolUse(id: "call_1", name: "Bash", inputPreview: "ls", status: "in_progress"),
            .toolResult(id: "call_1", outputPreview: "ok", isError: false),
            .turnError("boom"),
            .plan([PlanEntry(content: "step", priority: "high", status: "pending")]),
            .other("mystery"),
        ])
    }

    func testAcpEventParse() {
        XCTAssertEqual(
            AcpEvent.parse(object(#"{"type":"content_delta","text":"hi","parent_tool_use_id":null}"#)),
            .contentDelta(text: "hi", parentToolUseId: nil)
        )
        XCTAssertEqual(
            AcpEvent.parse(object(#"{"type":"tool_call","tool_call_id":"t1","title":"Bash","kind":"execute","status":"pending","content":"ls","raw_input":"ls","raw_output":null}"#)),
            .toolCall(ToolCallInfo(id: "t1", title: "Bash", kind: "execute", status: "pending", content: "ls", rawInput: "ls"))
        )
        XCTAssertEqual(
            AcpEvent.parse(object(#"{"type":"tool_call_update","tool_call_id":"t1","title":null,"status":"completed","content":null,"raw_input":null,"raw_output":"done","raw_output_append":true}"#)),
            .toolCallUpdate(toolCallId: "t1", title: nil, status: "completed", content: nil, rawInput: nil, rawOutput: "done", append: true)
        )
        if case .permissionRequest(let pending) = AcpEvent.parse(object(#"{"type":"permission_request","request_id":"r1","tool_call":{"title":"Bash"},"options":[{"option_id":"allow_once","name":"Allow once","kind":"allow_once"}],"queued":0}"#)) {
            XCTAssertEqual(pending.requestId, "r1")
            XCTAssertEqual(pending.toolCallTitle, "Bash")
            XCTAssertEqual(pending.options, [PromptPermissionOption(optionId: "allow_once", name: "Allow once", kind: "allow_once")])
            XCTAssertEqual(pending.queued, 0)
        } else {
            XCTFail("permission_request")
        }
        if case .questionRequest(let pending) = AcpEvent.parse(object(#"{"type":"question_request","question_id":"q1","questions":[{"id":"q1","question":"Which env?","header":"Environment","multi_select":false,"options":[{"label":"Staging","description":""}],"is_secret":false}]}"#)) {
            XCTAssertEqual(pending.questionId, "q1")
            XCTAssertEqual(pending.questions.count, 1)
            XCTAssertEqual(pending.questions[0].question, "Which env?")
            XCTAssertEqual(pending.questions[0].multiSelect, false)
            XCTAssertEqual(pending.questions[0].options.first?.label, "Staging")
            XCTAssertEqual(pending.questions[0].isSecret, false)
        } else {
            XCTFail("question_request")
        }
        XCTAssertEqual(
            AcpEvent.parse(object(#"{"type":"plan_approval_request","approval_id":"a1","tool_call_id":"t1","plan_markdown":"Plan body"}"#)),
            .planApprovalRequest(PendingPlanApproval(approvalId: "a1", toolCallId: "t1", planMarkdown: "Plan body"))
        )
        XCTAssertEqual(
            AcpEvent.parse(object(#"{"type":"turn_complete","session_id":"s1","stop_reason":"end_turn"}"#)),
            .turnComplete(sessionId: "s1", stopReason: "end_turn")
        )
        XCTAssertEqual(
            AcpEvent.parse(object(#"{"type":"conversation_status_changed","conversation_id":42,"status":"in_progress"}"#)),
            .conversationStatusChanged(conversationId: 42, status: "in_progress")
        )
        XCTAssertEqual(
            AcpEvent.parse(object(#"{"type":"error","message":"nope","agent_type":"grok","code":null}"#)),
            .error(message: "nope", code: nil)
        )
        XCTAssertEqual(AcpEvent.parse(object(#"{"type":"not_a_real_event"}"#)), .unknown("not_a_real_event"))
    }

    func testSnapshotParser() {
        let raw = object("""
        {
          "connection_id": "c1",
          "conversation_id": 12,
          "folder_id": 3,
          "status": "prompting",
          "live_message": {
            "id": "m1",
            "role": "assistant",
            "content": [
              {"kind": "text", "text": "hello"},
              {"kind": "thinking", "text": "hmm"},
              {"kind": "tool_call_ref", "tool_call_id": "t1"},
              {"kind": "plan", "entries": [{"content": "step", "priority": "high", "status": "pending"}]}
            ]
          },
          "active_tool_calls": [{
            "id": "t1", "kind": "execute", "label": "Bash", "status": "in_progress",
            "input": "ls", "output": {"kind": "text", "content": "ok"}, "content": "listing"
          }],
          "pending_permission": {
            "request_id": "r1", "tool_call": {"title": "Bash"},
            "options": [{"option_id": "allow_once", "name": "Allow once", "kind": "allow_once"}],
            "queued": 0
          },
          "pending_question": {
            "question_id": "q1",
            "questions": [{"id": "q1", "question": "Which env?", "header": "Environment", "multi_select": false, "options": [{"label": "Staging", "description": ""}], "is_secret": false}]
          }
        }
        """)
        let snapshot = CodegSnapshotParser.parse(raw, eventSeq: 42)
        XCTAssertEqual(snapshot.conversationId, 12)
        XCTAssertEqual(snapshot.folderId, 3)
        XCTAssertEqual(snapshot.status, "prompting")
        XCTAssertEqual(snapshot.eventSeq, 42)
        XCTAssertEqual(snapshot.liveBlocks.count, 4)
        XCTAssertEqual(snapshot.liveBlocks[0].id, "text-0")
        XCTAssertEqual(snapshot.liveBlocks[0].kind, .text("hello"))
        XCTAssertEqual(snapshot.liveBlocks[1].kind, .thinking("hmm"))
        if case .toolCall(let tool) = snapshot.liveBlocks[2].kind {
            XCTAssertEqual(tool.id, "t1")
            XCTAssertEqual(tool.title, "Bash")
            XCTAssertEqual(tool.kind, "execute")
            XCTAssertEqual(tool.status, "in_progress")
            XCTAssertEqual(tool.rawInput, "ls")
            XCTAssertEqual(tool.content, "listing")
            XCTAssertFalse(tool.isError)
            XCTAssertTrue(tool.rawOutput?.contains("ok") == true)
        } else {
            XCTFail("tool block")
        }
        XCTAssertEqual(snapshot.liveBlocks[3].id, "plan-3")
        XCTAssertEqual(snapshot.pendingPermission?.requestId, "r1")
        XCTAssertEqual(snapshot.pendingQuestion?.questionId, "q1")
    }

    func testPromptBlocksAndFileURI() {
        XCTAssertEqual(PromptBlocks.fileURI("/Users/me/a b.png"), "file:///Users/me/a%20b.png")
        XCTAssertEqual(PromptBlocks.fileURI("C:\\work\\a b.txt"), "file:///C%3A/work/a%20b.txt")
        let image = PromptAttachment(id: UUID(), name: "a b.png", mimeType: "image/png", path: "/Users/me/a b.png", isImage: true)
        let file = PromptAttachment(id: UUID(), name: "report.pdf", mimeType: "application/pdf", path: "/tmp/report.pdf", isImage: false)
        let blocks = PromptBlocks.blocks(text: "look", attachments: [image, file])
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks[0]["type"] as? String, "text")
        XCTAssertEqual(blocks[0]["text"] as? String, "[report.pdf](file:///tmp/report.pdf) look")
        XCTAssertEqual(blocks[1]["type"] as? String, "image")
        XCTAssertEqual(blocks[1]["data"] as? String, "")
        XCTAssertEqual(blocks[1]["mime_type"] as? String, "image/png")
        XCTAssertEqual(blocks[1]["uri"] as? String, "file:///Users/me/a%20b.png")
    }

    func testShareOnlyReachesItsSelectedServerAndComposer() {
        let server = UUID()
        let share = ComposerShare(server: server, session: "42", files: [], text: "hello")
        XCTAssertTrue(share.matches(server: server, session: "42"))
        XCTAssertFalse(share.matches(server: UUID(), session: "42"))
        XCTAssertFalse(share.matches(server: server, session: "43"))
        XCTAssertFalse(share.matches(server: server, session: "pa:42"))
        XCTAssertFalse(share.matches(server: server, session: nil))
    }

    func testFileOnlyPromptUsesUploadedPathAndEscapesLabel() {
        let file = PromptAttachment(name: "凭证 (1).pdf", mimeType: "application/pdf",
                                    path: #"\\?\C:\uploads\凭证 (1).pdf"#, isImage: false)
        let link = #"[凭证 \(1\).pdf](file:///C%3A/uploads/%E5%87%AD%E8%AF%81%20%281%29.pdf)"#
        let only = PromptBlocks.blocks(text: "", attachments: [file])
        XCTAssertEqual(only.count, 1)
        XCTAssertEqual(only.first?["type"] as? String, "text")
        XCTAssertEqual(only.first?["text"] as? String, link)
        XCTAssertEqual(PromptBlocks.blocks(text: "收到文件吗", attachments: [file]).first?["text"] as? String, link + " 收到文件吗")
        XCTAssertEqual(PromptBlocks.fileURI(#"\\?\UNC\srv\share\a #b.txt"#), "file://srv/share/a%20%23b.txt")
        XCTAssertTrue(PromptBlocks.blocks(text: "", attachments: []).isEmpty)
    }

    @MainActor
    func testLargeSnapshotLimitAppliesToInitialConnectionAndReconnect() throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let url = try XCTUnwrap(CodegEventSocket.eventsURL(baseURL: "https://example.invalid"))
        for _ in 0..<2 {
            let task = CodegEventSocket.eventTask(session: session, request: URLRequest(url: url))
            XCTAssertEqual(task.state, .suspended)
            XCTAssertGreaterThanOrEqual(task.maximumMessageSize, 8_836_283)
            XCTAssertEqual(task.maximumMessageSize, 64 * 1024 * 1024)
            task.cancel()
        }
    }

    func testEventSocketProtocols() {
        XCTAssertEqual(
            CodegEventSocket.protocols(token: "secret/token+value"),
            ["codeg-events", "codeg-token.c2VjcmV0L3Rva2VuK3ZhbHVl"]
        )
        XCTAssertEqual(CodegEventSocket.protocols(token: ""), ["codeg-events"])
        XCTAssertEqual(
            CodegEventSocket.eventsURL(baseURL: "http://192.168.1.37:3080/")?.absoluteString,
            "ws://192.168.1.37:3080/ws/events"
        )
        XCTAssertEqual(
            CodegEventSocket.eventsURL(baseURL: "https://host")?.absoluteString,
            "wss://host/ws/events"
        )
    }

    func testClientEndpoint() {
        XCTAssertEqual(
            CodegClient.endpoint(baseURL: "http://192.168.1.37:3080", command: "health")?.absoluteString,
            "http://192.168.1.37:3080/api/health"
        )
        XCTAssertEqual(
            CodegClient.endpoint(baseURL: "http://192.168.1.37:3080/", command: "health")?.absoluteString,
            "http://192.168.1.37:3080/api/health"
        )
    }

    func testAttachmentResultUsesPlainDecoder() throws {
        let json = #"{"path":"/tmp/a.png","name":"a.png","size":12,"mimeType":"image/png"}"#.data(using: .utf8)!
        let result = try CodegJSON.plainDecoder.decode(CodegAttachmentResult.self, from: json)
        XCTAssertEqual(result, CodegAttachmentResult(path: "/tmp/a.png", name: "a.png", size: 12, mimeType: "image/png"))
    }

    func testCreateChatConversationDecodesCamelEnvelope() throws {
        let json = """
        {"conversationId":9,"folderId":3,"folder":{"id":3,"name":"chat","path":"/tmp/chat","alias":null,"kind":"chat","default_agent_type":"grok","git_branch":null}}
        """.data(using: .utf8)!
        let result = try CodegJSON.decode(CreateChatConversationResult.self, from: json)
        XCTAssertEqual(result.conversationId, 9)
        XCTAssertEqual(result.folderId, 3)
        XCTAssertEqual(result.folder.defaultAgentType, "grok")
        XCTAssertEqual(result.folder.kind, "chat")
        XCTAssertNil(result.folder.gitBranch)
    }

    private func object(_ json: String) -> [String: Any] {
        let data = json.data(using: .utf8)!
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}
