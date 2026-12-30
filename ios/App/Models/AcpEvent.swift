import Foundation

enum AcpEvent: Equatable {
    case contentDelta(text: String, parentToolUseId: String?)
    case thinking(text: String, parentToolUseId: String?)
    case toolCall(ToolCallInfo)
    case toolCallUpdate(
        toolCallId: String,
        title: String?,
        status: String?,
        content: String?,
        rawInput: String?,
        rawOutput: String?,
        append: Bool,
        childSessionId: String? = nil
    )
    case asyncTask(AsyncTaskDeltaPayload)
    case permissionRequest(PendingPermission)
    case permissionResolved(requestId: String)
    case questionRequest(PendingQuestion)
    case questionResolved(questionId: String)
    case planApprovalRequest(PendingPlanApproval)
    case planApprovalResolved(approvalId: String)
    case turnComplete(sessionId: String?, stopReason: String?)
    case sessionStarted(sessionId: String)
    case conversationLinked(conversationId: Int, folderId: Int?)
    case conversationStatusChanged(conversationId: Int, status: String)
    case userMessage(PendingUserMessage)
    case feedbackSubmitted(LiveFeedbackBubble)
    case feedbackConsumed([String])
    case feedbackFailed(id: String, message: String)
    case error(message: String, code: String?)
    case statusChanged(status: String)
    case planUpdate([PlanEntry])
    case sessionConfigOptions([SessionConfigOptionInfo])
    case availableCommands([AvailableCommandInfo])
    case interactionResult(GrokInteractionResult)
    case nativeSideCapability(available: Bool)
    case modeChanged(modeId: String)
    case grokModeChanged(permissionMode: String, planMode: Bool)
    case configOptionRejected(optionName: String, requested: String, actual: String)
    case forkSupported(supported: Bool)
    case rewindSupported(supported: Bool)
    case promptSuggestion(String?)
    case unknown(String)

    static func parse(_ raw: [String: Any]) -> AcpEvent {
        let type = CodegJSONRead.string(raw["type"]) ?? ""
        switch type {
        case "item.append_text":
            return .contentDelta(
                text: CodegJSONRead.string(raw["text"]) ?? "",
                parentToolUseId: nil
            )
        case "item.append_output":
            return .toolCallUpdate(
                toolCallId: CodegJSONRead.string(raw["item_id"]) ?? "",
                title: nil,
                status: nil,
                content: CodegJSONRead.string(raw["text"]),
                rawInput: nil,
                rawOutput: CodegJSONRead.string(raw["text"]),
                append: !(CodegJSONRead.bool(raw["replace"]) ?? false)
            )
        case "turn.completed":
            return .turnComplete(
                sessionId: nil,
                stopReason: CodegJSONRead.string(raw["stop_reason"])
            )
        case "request.open", "request.resolved", "request.withdrawn",
             "item.upsert", "item.close", "item.rebind", "turn.started",
             "session.patch", "thread.reset", "thread.truncate":
            return .unknown(type)
        case "prompt_suggestion":
            let text = (raw["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .promptSuggestion(text?.isEmpty == false ? text : nil)
        case "content_delta":
            return .contentDelta(
                text: CodegJSONRead.string(raw["text"]) ?? "",
                parentToolUseId: CodegJSONRead.string(raw["parent_tool_use_id"])
            )
        case "thinking":
            return .thinking(
                text: CodegJSONRead.string(raw["text"]) ?? "",
                parentToolUseId: CodegJSONRead.string(raw["parent_tool_use_id"])
            )
        case "tool_call":
            return .toolCall(CodegJSONRead.toolCall(raw))
        case "tool_call_update":
            return .toolCallUpdate(
                toolCallId: CodegJSONRead.string(raw["tool_call_id"]) ?? "",
                title: ContextCompaction.marked(raw) ? "context_compaction" : CodegJSONRead.string(raw["title"]),
                status: CodegJSONRead.string(raw["status"]),
                content: CodegJSONRead.string(raw["content"]),
                rawInput: CodegJSONRead.stringify(raw["raw_input"]),
                rawOutput: CodegJSONRead.stringify(raw["raw_output"]),
                append: CodegJSONRead.bool(raw["raw_output_append"]) ?? false,
                childSessionId: GrokChildReference.live(raw)
            )
        case "permission_request":
            let tool = CodegJSONRead.object(raw["tool_call"])
            let options = CodegJSONRead.array(raw["options"]).compactMap(CodegJSONRead.permissionOption)
            return .permissionRequest(PendingPermission(
                requestId: CodegJSONRead.string(raw["request_id"]) ?? "",
                toolCallTitle: CodegJSONRead.string(tool["title"]),
                options: options,
                queued: CodegJSONRead.int(raw["queued"])
            ))
        case "permission_resolved":
            return .permissionResolved(requestId: CodegJSONRead.string(raw["request_id"]) ?? "")
        case "question_request":
            let questions = CodegJSONRead.array(raw["questions"]).compactMap(CodegJSONRead.question)
            return .questionRequest(PendingQuestion(
                questionId: CodegJSONRead.string(raw["question_id"]) ?? "",
                questions: questions
            ))
        case "question_resolved":
            return .questionResolved(questionId: CodegJSONRead.string(raw["question_id"]) ?? "")
        case "plan_approval_request":
            return .planApprovalRequest(PendingPlanApproval(
                approvalId: CodegJSONRead.string(raw["approval_id"]) ?? "",
                toolCallId: CodegJSONRead.string(raw["tool_call_id"]),
                planMarkdown: CodegJSONRead.string(raw["plan_markdown"]) ?? ""
            ))
        case "plan_approval_resolved":
            return .planApprovalResolved(approvalId: CodegJSONRead.string(raw["approval_id"]) ?? "")
        case "turn_complete":
            return .turnComplete(
                sessionId: CodegJSONRead.string(raw["session_id"]),
                stopReason: CodegJSONRead.string(raw["stop_reason"])
            )
        case "session_started":
            return .sessionStarted(sessionId: CodegJSONRead.string(raw["session_id"]) ?? "")
        case "conversation_linked":
            return .conversationLinked(
                conversationId: CodegJSONRead.int(raw["conversation_id"]) ?? 0,
                folderId: CodegJSONRead.int(raw["folder_id"])
            )
        case "conversation_status_changed":
            guard let cid = CodegJSONRead.int(raw["conversation_id"]),
                  let status = CodegJSONRead.string(raw["status"]), !status.isEmpty else {
                return .unknown(type)
            }
            return .conversationStatusChanged(conversationId: cid, status: status)
        case "feedback_submitted":
            guard let item = LiveFeedbackBubble(raw: CodegJSONRead.object(raw["item"])) else { return .unknown(type) }
            return .feedbackSubmitted(item)
        case "feedback_consumed":
            return .feedbackConsumed(raw["ids"] as? [String] ?? [])
        case "feedback_failed":
            return .feedbackFailed(id: CodegJSONRead.string(raw["id"]) ?? "", message: CodegJSONRead.string(raw["message"]) ?? "")
        case "user_message":
            let blocks = CodegJSONRead.array(raw["blocks"]).compactMap(CodegJSONRead.userBlock)
            return .userMessage(PendingUserMessage(
                messageId: CodegJSONRead.string(raw["message_id"]) ?? "",
                blocks: blocks
            ))
        case "error":
            return .error(
                message: CodegJSONRead.string(raw["message"]) ?? "",
                code: CodegJSONRead.string(raw["code"])
            )
        case "status_changed":
            return .statusChanged(status: CodegJSONRead.string(raw["status"]) ?? "")
        case "plan_update":
            return .planUpdate(CodegJSONRead.array(raw["entries"]).compactMap(CodegJSONRead.planEntry))
        case "async_task":
            if let delta = CodegJSONRead.asyncTaskDelta(raw["delta"]) {
                return .asyncTask(delta)
            }
            return .unknown(type)
        case "session_config_options":
            return .sessionConfigOptions(CodegJSONRead.decodeConfigOptions(raw["config_options"]))
        case "available_commands":
            return .availableCommands(CodegJSONRead.decodeAvailableCommands(raw["commands"]))
        case "grok_interaction", "grok_interaction_result", "interaction_result":
            let payload = CodegJSONRead.object(raw["result"]).isEmpty ? raw : CodegJSONRead.object(raw["result"])
            return .interactionResult(GrokInteractionResult(
                id: CodegJSONRead.string(payload["id"]) ?? UUID().uuidString,
                kind: CodegJSONRead.string(payload["kind"]) ?? "",
                status: CodegJSONRead.string(payload["status"]) ?? "completed",
                text: CodegJSONRead.string(payload["text"]),
                reason: CodegJSONRead.string(payload["reason"])
            ))
        case "native_side_capability":
            return .nativeSideCapability(available: CodegJSONRead.bool(raw["available"]) ?? false)
        case "mode_changed":
            return .modeChanged(modeId: CodegJSONRead.string(raw["mode_id"]) ?? "")
        case "grok_mode_changed":
            return .grokModeChanged(
                permissionMode: CodegJSONRead.string(raw["permission_mode"]) ?? "",
                planMode: CodegJSONRead.bool(raw["plan_mode"]) ?? false
            )
        case "config_option_rejected":
            return .configOptionRejected(
                optionName: CodegJSONRead.string(raw["option_name"]) ?? "选项",
                requested: CodegJSONRead.string(raw["requested"]) ?? "",
                actual: CodegJSONRead.string(raw["actual"]) ?? ""
            )
        case "fork_supported":
            return .forkSupported(supported: CodegJSONRead.bool(raw["supported"]) ?? false)
        case "rewind_supported":
            return .rewindSupported(supported: CodegJSONRead.bool(raw["supported"]) ?? false)
        default:
            return .unknown(type)
        }
    }
}

extension LiveSnapshotState {
    var hasActiveTurn: Bool {
        guard status != "error", status != "disconnected" else { return false }
        return status == "prompting" || liveStartedAtMs != nil || pendingUserMessage != nil || pendingPermission != nil
            || pendingQuestion != nil || pendingPlanApproval != nil || !liveBlocks.isEmpty
    }
}

extension ToolCallInfo {
    // Codex reports failed MCP initialization outside the prompt lifecycle.
    var isStartupReport: Bool {
        id.hasPrefix("mcp_startup.") || (title.hasPrefix("mcp__") && title.hasSuffix("__startup"))
    }
}

enum CodegSnapshotParser {
    static func parse(_ raw: [String: Any], eventSeq: Int, agentType: String? = nil) -> LiveSnapshotState {
        let tools = CodegJSONRead.array(raw["active_tool_calls"]).compactMap(CodegJSONRead.snapshotTool)
        var toolsById: [String: ToolCallInfo] = [:]
        for tool in tools {
            toolsById[tool.id] = tool
        }
        let live = CodegJSONRead.object(raw["live_message"])
        var blocks = CodegJSONRead.liveBlocks(CodegJSONRead.array(live["content"]), toolsById: toolsById)
        if blocks.isEmpty {
            blocks = tools.map { LiveBlock(id: $0.id, kind: .toolCall($0)) }
        }
        let originalCount = blocks.count
        if agentType == "codex" {
            blocks.removeAll { block in
                if case .toolCall(let tool) = block.kind { return tool.isStartupReport }
                return false
            }
        }
        let status = CodegJSONRead.string(raw["status"])
        let pendingPermission = CodegJSONRead.pendingPermission(raw["pending_permission"])
        let pendingQuestion = CodegJSONRead.pendingQuestion(raw["pending_question"])
        let pendingPlanApproval = CodegJSONRead.pendingPlan(raw["pending_plan_approval"])
        let pendingUserMessage = CodegJSONRead.pendingUser(raw["pending_user_message"])
        let startedMs: Int64? = {
            for candidate in [live["started_at"], live["startedAt"], raw["turn_started_at"], raw["turn_started_at_ms"]] {
                if let n = candidate as? NSNumber {
                    let v = n.int64Value
                    if v > 1_000_000_000_000 { return v }
                    if v > 1_000_000_000 { return v * 1000 }
                } else if let s = candidate as? String, let d = ChineseTime.parseDate(s) {
                    return Int64(d.timeIntervalSince1970 * 1000)
                }
            }
            return nil
        }()
        let resolvedStartedMs = originalCount > 0 && blocks.isEmpty ? nil : startedMs
        let allInteractions = CodegJSONRead.array(raw["grok_interactions"]).compactMap(CodegJSONRead.grokInteraction)
        let hasActiveTurn = status != "error" && status != "disconnected" && (
            status == "prompting"
            || resolvedStartedMs != nil
            || pendingUserMessage != nil
            || pendingPermission != nil
            || pendingQuestion != nil
            || pendingPlanApproval != nil
            || !blocks.isEmpty
        )
        // Older snapshots and cross-client reconnects carry feedback / interjections separately from live_message.
        // grok_interactions spans turns. Only current steering and feedback belong in this turn.
        if hasActiveTurn {
            for value in CodegJSONRead.array(raw["feedback"]) {
                if let item = LiveFeedbackBubble(raw: CodegJSONRead.object(value)), item.isVisible {
                    blocks.adoptFeedback(item)
                }
            }
        }
        return LiveSnapshotState(
            conversationId: CodegJSONRead.int(raw["conversation_id"]),
            folderId: CodegJSONRead.int(raw["folder_id"]),
            status: status,
            liveBlocks: blocks,
            liveStartedAtMs: resolvedStartedMs,
            pendingPermission: pendingPermission,
            pendingQuestion: pendingQuestion,
            pendingPlanApproval: pendingPlanApproval,
            pendingUserMessage: pendingUserMessage,
            eventSeq: eventSeq,
            modes: CodegJSONRead.decodeModes(raw["modes"]),
            configOptions: CodegJSONRead.decodeConfigOptions(raw["config_options"]),
            asyncTasks: CodegJSONRead.array(raw["async_tasks"]).compactMap(CodegJSONRead.asyncTaskRecord),
            availableCommands: CodegJSONRead.decodeAvailableCommands(raw["available_commands"]),
            supportsFork: CodegJSONRead.bool(raw["fork_supported"]) ?? CodegJSONRead.bool(raw["supports_fork"]) ?? false,
            supportsRewind: CodegJSONRead.bool(raw["supports_rewind"]) ?? false,
            nativeSideAvailable: CodegJSONRead.bool(raw["native_side_available"]) ?? false,
            grokInteractions: allInteractions.filter { !$0.isInterjection },
            grokUnavailableInteractions: CodegJSONRead.array(raw["grok_unavailable_interactions"]).compactMap { CodegJSONRead.string($0) }
        )
    }
}

enum CodegJSONRead {
    static func string(_ value: Any?) -> String? {
        if value is NSNull { return nil }
        if let text = value as? String { return text }
        if let number = value as? NSNumber, !isBool(number) { return number.stringValue }
        return nil
    }

    static func int(_ value: Any?) -> Int? {
        if value is NSNull { return nil }
        if let number = value as? NSNumber, !isBool(number) { return number.intValue }
        if let text = value as? String { return Int(text) }
        return nil
    }

    static func bool(_ value: Any?) -> Bool? {
        if value == nil || value is NSNull { return nil }
        if let number = value as? NSNumber {
            return isBool(number) ? number.boolValue : nil
        }
        if let flag = value as? Bool { return flag }
        return nil
    }

    static func object(_ value: Any?) -> [String: Any] {
        if value is NSNull { return [:] }
        if let dict = value as? [String: Any] { return dict }
        guard let dict = value as? NSDictionary else { return [:] }
        var out: [String: Any] = [:]
        for (key, item) in dict {
            if let key = key as? String { out[key] = item }
        }
        return out
    }

    static func array(_ value: Any?) -> [Any] {
        if value is NSNull { return [] }
        if let list = value as? [Any] { return list }
        if let list = value as? NSArray { return list.map { $0 } }
        return []
    }

    static func toolCall(_ raw: [String: Any]) -> ToolCallInfo {
        ToolCallInfo(
            id: string(raw["tool_call_id"]) ?? "",
            title: ContextCompaction.marked(raw) ? "context_compaction" : (string(raw["title"]) ?? ""),
            kind: string(raw["kind"]) ?? "",
            status: string(raw["status"]) ?? "",
            content: string(raw["content"]),
            rawInput: stringify(raw["raw_input"]),
            rawOutput: stringify(raw["raw_output"]),
            isError: string(raw["status"]) == "failed",
            childSessionId: GrokChildReference.live(raw)
        )
    }

    static func permissionOption(_ value: Any) -> PromptPermissionOption? {
        let raw = object(value)
        guard !raw.isEmpty else { return nil }
        return PromptPermissionOption(
            optionId: string(raw["option_id"]) ?? "",
            name: string(raw["name"]) ?? "",
            kind: string(raw["kind"]) ?? ""
        )
    }

    static func question(_ value: Any) -> QuestionSpec? {
        let raw = object(value)
        guard !raw.isEmpty else { return nil }
        let options = array(raw["options"]).compactMap { item -> QuestionOption? in
            if let label = item as? String, !label.isEmpty { return QuestionOption(label: label) }
            let option = object(item)
            guard let label = string(option["label"]), !label.isEmpty else { return nil }
            return QuestionOption(label: label, description: string(option["description"]))
        }
        return QuestionSpec(
            id: string(raw["id"]) ?? "",
            question: string(raw["question"]) ?? "",
            header: string(raw["header"]),
            multiSelect: ["multi_select", "multiSelect", "is_multi_select", "isMultiSelect"].contains { bool(raw[$0]) == true },
            options: options,
            isSecret: bool(raw["is_secret"]) == true || bool(raw["isSecret"]) == true
        )
    }

    static func planEntry(_ value: Any) -> PlanEntry? {
        let raw = object(value)
        guard !raw.isEmpty else { return nil }
        return PlanEntry(
            content: string(raw["content"]) ?? "",
            priority: string(raw["priority"]),
            status: string(raw["status"])
        )
    }

    static func userBlock(_ value: Any) -> PendingUserBlock? {
        let raw = object(value)
        switch string(raw["type"]) {
        case "text":
            return .text(string(raw["text"]) ?? "")
        case "image":
            return .image(data: string(raw["data"]) ?? "", mimeType: string(raw["mime_type"]) ?? "")
        default:
            return nil
        }
    }

    static func grokInteraction(_ value: Any?) -> GrokInteractionResult? {
        let raw = object(value)
        guard !raw.isEmpty else { return nil }
        return GrokInteractionResult(
            id: string(raw["id"]) ?? UUID().uuidString,
            kind: string(raw["kind"]) ?? "",
            status: string(raw["status"]) ?? "pending",
            text: string(raw["text"]),
            reason: string(raw["reason"])
        )
    }

    static func snapshotTool(_ value: Any) -> ToolCallInfo? {
        let raw = object(value)
        guard let id = string(raw["id"]), !id.isEmpty else { return nil }
        let output = object(raw["output"])
        let kind = string(output["kind"])
        return ToolCallInfo(
            id: id,
            title: ContextCompaction.marked(raw) ? "context_compaction" : (string(raw["label"]) ?? ""),
            kind: string(raw["kind"]) ?? "",
            status: string(raw["status"]) ?? "",
            content: string(raw["content"]),
            rawInput: stringify(raw["input"]),
            rawOutput: stringify(raw["output"]),
            isError: kind == "error",
            childSessionId: GrokChildReference.live(raw)
        )
    }

    static func liveBlocks(_ content: [Any], toolsById: [String: ToolCallInfo]) -> [LiveBlock] {
        var blocks: [LiveBlock] = []
        for (index, item) in content.enumerated() {
            let raw = object(item)
            switch string(raw["kind"]) {
            case "text":
                blocks.append(LiveBlock(id: "text-\(index)", kind: .text(string(raw["text"]) ?? "")))
            case "thinking":
                blocks.append(LiveBlock(id: "thinking-\(index)", kind: .thinking(string(raw["text"]) ?? "")))
            case "steering":
                if let item = LiveFeedbackBubble(raw: raw) { blocks.adoptFeedback(item) }
            case "tool_call_ref":
                let id = string(raw["tool_call_id"]) ?? ""
                let tool = toolsById[id] ?? ToolCallInfo(id: id)
                blocks.append(LiveBlock(id: id.isEmpty ? "tool-\(index)" : id, kind: .toolCall(tool)))
            case "plan":
                let entries = array(raw["entries"]).compactMap(planEntry)
                blocks.append(LiveBlock(id: "plan-\(index)", kind: .plan(entries)))
            default:
                break
            }
        }
        return blocks
    }

    static func pendingPermission(_ value: Any?) -> PendingPermission? {
        let raw = object(value)
        guard !raw.isEmpty else { return nil }
        let tool = object(raw["tool_call"])
        return PendingPermission(
            requestId: string(raw["request_id"]) ?? "",
            toolCallTitle: string(tool["title"]),
            options: array(raw["options"]).compactMap(permissionOption),
            queued: int(raw["queued"])
        )
    }

    static func pendingQuestion(_ value: Any?) -> PendingQuestion? {
        let raw = object(value)
        guard !raw.isEmpty else { return nil }
        return PendingQuestion(
            questionId: string(raw["question_id"]) ?? "",
            questions: array(raw["questions"]).compactMap(question)
        )
    }

    static func pendingPlan(_ value: Any?) -> PendingPlanApproval? {
        let raw = object(value)
        guard !raw.isEmpty else { return nil }
        return PendingPlanApproval(
            approvalId: string(raw["approval_id"]) ?? "",
            toolCallId: string(raw["tool_call_id"]),
            planMarkdown: string(raw["plan_markdown"]) ?? ""
        )
    }

    static func pendingUser(_ value: Any?) -> PendingUserMessage? {
        let raw = object(value)
        guard !raw.isEmpty else { return nil }
        return PendingUserMessage(
            messageId: string(raw["message_id"]) ?? "",
            blocks: array(raw["blocks"]).compactMap(userBlock)
        )
    }

    static func stringify(_ value: Any?) -> String? {
        if value == nil || value is NSNull { return nil }
        if let text = value as? String { return text }
        if let number = value as? NSNumber, isBool(number) { return number.boolValue ? "true" : "false" }
        if let number = value as? NSNumber { return number.stringValue }
        let object: Any
        if let dict = value as? [String: Any] {
            object = dict
        } else if let list = value as? [Any] {
            object = list
        } else if let dict = value as? NSDictionary {
            object = dict
        } else if let list = value as? NSArray {
            object = list
        } else {
            return String(describing: value)
        }
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return String(describing: value)
        }
        return text
    }

    static func decodeConfigOptions(_ value: Any?) -> [SessionConfigOptionInfo] {
        let items = array(value)
        guard !items.isEmpty, JSONSerialization.isValidJSONObject(items),
              let data = try? JSONSerialization.data(withJSONObject: items, options: []),
              let decoded = try? CodegJSON.decoder.decode([SessionConfigOptionInfo].self, from: data) else {
            return []
        }
        return decoded
    }

    static func decodeModes(_ value: Any?) -> SessionModeStateInfo? {
        let dict = object(value)
        guard !dict.isEmpty, JSONSerialization.isValidJSONObject(dict),
              let data = try? JSONSerialization.data(withJSONObject: dict, options: []),
              let decoded = try? CodegJSON.decoder.decode(SessionModeStateInfo.self, from: data) else {
            return nil
        }
        return decoded
    }

    static func decodeAvailableCommands(_ value: Any?) -> [AvailableCommandInfo] {
        let items = array(value)
        guard !items.isEmpty, JSONSerialization.isValidJSONObject(items),
              let data = try? JSONSerialization.data(withJSONObject: items, options: []),
              let decoded = try? CodegJSON.decoder.decode([AvailableCommandInfo].self, from: data) else {
            return []
        }
        return decoded.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    static func asyncTaskRecord(_ value: Any) -> AsyncTaskRecord? {
        let raw = object(value)
        guard let taskId = string(raw["task_id"]) ?? string(raw["taskId"]), !taskId.isEmpty else { return nil }
        return AsyncTaskRecord(
            revision: int(raw["revision"]),
            taskId: taskId,
            name: string(raw["name"]) ?? taskId,
            taskType: string(raw["task_type"]) ?? "task",
            description: string(raw["description"]) ?? "",
            state: string(raw["state"]) ?? "running",
            summary: string(raw["summary"]),
            lastToolName: string(raw["last_tool_name"]),
            outputFilePath: string(raw["output_file_path"]),
            toolCallId: string(raw["tool_call_id"]) ?? string(raw["toolCallId"]),
            phase: string(raw["phase"]),
            currentAgent: string(raw["current_agent"]),
            exitCode: int(raw["exit_code"]),
            outputTail: string(raw["output_tail"]),
            canStop: bool(raw["can_stop"]) ?? bool(raw["canStop"]) ?? false,
            childSessionId: GrokChildReference.task(raw)
        )
    }

    static func asyncTaskDelta(_ value: Any?) -> AsyncTaskDeltaPayload? {
        let raw = object(value)
        guard let taskId = string(raw["task_id"]) ?? string(raw["taskId"]), !taskId.isEmpty else { return nil }
        return AsyncTaskDeltaPayload(
            revision: int(raw["revision"]),
            taskId: taskId,
            spawned: bool(raw["spawned"]) ?? false,
            name: string(raw["name"]),
            taskType: string(raw["task_type"]),
            description: string(raw["description"]),
            canStop: bool(raw["can_stop"]) ?? bool(raw["canStop"]),
            state: string(raw["state"]),
            summary: string(raw["summary"]),
            lastToolName: string(raw["last_tool_name"]),
            outputFilePath: string(raw["output_file_path"]),
            toolCallId: string(raw["tool_call_id"]) ?? string(raw["toolCallId"]),
            phase: string(raw["phase"]),
            currentAgent: string(raw["current_agent"]),
            exitCode: int(raw["exit_code"]),
            outputTail: string(raw["output_tail"]),
            childSessionId: GrokChildReference.task(raw)
        )
    }

    private static func isBool(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}
