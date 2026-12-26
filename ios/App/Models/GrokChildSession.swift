import Foundation

struct GrokChildMeta: Decodable {
    let grokSubagentSession: GrokChildReference
}

struct GrokChildReference: Decodable {
    let childSessionId: String
    var id: String? { Self.clean(childSessionId) }

    static func clean(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let id = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
    }

    static func isLaunch(_ input: [String: Any]?) -> Bool {
        guard let input, input["variant"] as? String == "Task",
              input["prompt"] is String, input["description"] is String,
              input["run_in_background"] is Bool else { return false }
        let id = input["task_id"]
        return id == nil || id is NSNull || (id as? String) == ""
    }

    static func live(_ raw: [String: Any]) -> String? {
        let meta = CodegJSONRead.object(raw["meta"])
        return task(CodegJSONRead.object(meta["grokSubagentSession"]))
    }

    static func task(_ raw: [String: Any]) -> String? {
        clean(raw["childSessionId"]) ?? clean(raw["child_session_id"])
    }
}

struct GrokChildTranscript: Decodable {
    let turns: [MessageTurn]
}

extension CodegClient {
    func nativeChildTranscript(agentType: String, sessionId: String) async throws -> GrokChildTranscript {
        guard ["codex", "grok"].contains(agentType) else { throw URLError(.unsupportedURL) }
        return try await call("get_conversation", args: ["agentType": agentType, "conversationId": sessionId])
    }
}

// Native session ids, database row ids and stoppable task ids are separate namespaces.
struct GrokChildIndex {
    private(set) var items: [SubagentItem] = []
    private(set) var background: [AsyncTaskRecord] = []
    private(set) var byTool: [String: String] = [:]

    init(agents: [SubagentItem], tasks: [AsyncTaskRecord], grok: Bool = true) {
        for task in tasks {
            if let call = task.toolCallId, !call.isEmpty, let id = task.childSessionId {
                byTool[call] = id
            }
        }
        let agents = agents.map { original -> SubagentItem in
            var item = original
            guard grok, case .inlineTool = item.source, item.childConversationId == nil else { return item }
            if let marker = NativeChildEvent.background(item.outputText) {
                item.childSessionId = item.childSessionId ?? marker.id
                item.status = marker.status
                item.outputText = marker.result
            } else if let id = NativeChildEvent.launchID(item.outputText) {
                item.childSessionId = item.childSessionId ?? id
                item.outputText = ""
                item.status = "launched"
            }
            return item
        }
        for agent in agents {
            if case .inlineTool(let call) = agent.source, let id = agent.childSessionId {
                byTool[call] = id
            }
        }
        var positions: [String: Int] = [:]
        for var agent in agents {
            if case .inlineTool(let call) = agent.source { agent.childSessionId = byTool[call] }
            if let id = agent.childSessionId {
                if let index = positions[id] {
                    if case .inlineTool = agent.source {
                        agent.childConversationId = items[index].childConversationId
                        items[index] = agent
                    } else if let row = agent.childConversationId {
                        items[index].childConversationId = row
                    }
                    continue
                }
                positions[id] = items.count
            }
            items.append(agent)
        }
        for task in tasks {
            guard let id = task.childSessionId ?? task.toolCallId.flatMap({ byTool[$0] }) else {
                background.append(task)
                continue
            }
            let index = positions[id] ?? items.count
            if index == items.count {
                positions[id] = index
                items.append(SubagentItem(
                    id: "native-\(id)", source: .nativeSession(id),
                    title: task.description.isEmpty ? task.name : task.description,
                    agentName: task.currentAgent ?? "Grok", prompt: nil, status: task.state,
                    thinkingText: "", outputText: "", toolCalls: [], childConversationId: nil,
                    childSessionId: id
                ))
            }
            // The launch tool can finish while its background child is still working.
            items[index].status = task.state
            items[index].stopTaskId = task.canStop && items[index].isRunning ? task.taskId : nil
            if let output = task.summary ?? task.outputTail, !output.isEmpty, NativeChildEvent.launchID(output) == nil {
                items[index].outputText = output
            }
        }
    }
}

extension ChatSession {
    var childIndex: GrokChildIndex { GrokChildIndex(agents: subagents, tasks: agentType == "grok" ? asyncTasks : [], grok: agentType == "grok") }
    var supportsNativeChildren: Bool { agentType == "grok" || agentType == "codex" }
    func projectedChildren(_ agents: [SubagentItem], tasks: [AsyncTaskRecord]) -> [SubagentItem] {
        let rows = SubagentItem.resolved(agents)
        guard supportsNativeChildren else { return rows }
        return GrokChildIndex(agents: rows, tasks: agentType == "grok" ? tasks : [], grok: agentType == "grok").items
    }
    var visibleSubagents: [SubagentItem] { projectedChildren(subagents, tasks: asyncTasks) }
    var backgroundTasks: [AsyncTaskRecord] { agentType == "grok" ? childIndex.background : asyncTasks }
}
