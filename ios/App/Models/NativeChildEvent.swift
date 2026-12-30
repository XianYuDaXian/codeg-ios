import Foundation

// A spawn result identifies the child. Only a child event or task can confirm its completion.
enum NativeChildEvent {
    static func object(_ raw: String?) -> [String: Any] {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), raw.first == "{", let value = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) else { return [:] }
        return value as? [String: Any] ?? [:]
    }

    static func background(_ output: String) -> (id: String, status: String, result: String)? {
        let prefix = "[[codeg-background-task]]"
        guard output.contains(prefix) else { return nil }
        let text = object(output)["content"] as? String ?? output
        guard text.hasPrefix(prefix) else { return nil }
        let payload = object(String(text.dropFirst(prefix.count)))
        guard let id = GrokChildReference.clean(payload["task_id"]) else { return nil }
        return (id, payload["status"] as? String ?? "launched", payload["result"] as? String ?? "")
    }

    static func launchID(_ output: String) -> String? {
        guard output.contains("subagent_id:") else { return nil }
        let envelope = object(output)
        let text = (envelope["content"] as? String) ?? (envelope["text"] as? String) ?? output
        guard let match = text.trimmingCharacters(in: .whitespacesAndNewlines).firstMatch(
            of: #/^Subagent started in background\.\s*subagent_id:\s*([A-Za-z0-9_-]+)/#
        ) else { return nil }
        return String(match.1)
    }

    static func mergeCodex(call: String, name: String, input: String?, output: String?, date: Date?,
                           into rows: inout [SubagentItem], historical: Bool = false) -> Bool {
        let op = name.lowercased().replacingOccurrences(of: "_", with: "")
        let spawn = op == "spawnagent" || op == "agent" || op == "spawnsubagent"
        guard spawn || input?.contains("agentsStates") == true || input?.contains("__codegCodexSubagent") == true
                || ["wait", "waitagent", "closeagent"].contains(op) else { return false }
        let raw = object(input)
        let envelope = object(output)
        let result = object(envelope["content"] as? String)
        let payload = result.isEmpty ? envelope : result
        let launch = spawn || raw["__codegCodexSubagentLaunch"] as? Bool == true
        let collab = raw["senderThreadId"] != nil && raw["receiverThreadIds"] != nil
        let states = collab ? (raw["agentsStates"] as? [String: Any] ?? [:]) : (payload["status"] as? [String: Any] ?? [:])
        var ids = Set(states.keys)
        if collab, let receivers = raw["receiverThreadIds"] as? [String] {
            ids.formUnion(receivers)
        }
        if launch, let id = GrokChildReference.clean(raw["agent_id"] ?? payload["agent_id"]) { ids.insert(id) }
        if ids.isEmpty, raw["__codegCodexSubagentState"] != nil,
           let id = rows.first(where: { $0.id == "tool-\(call)" })?.childSessionId { ids.insert(id) }
        ids.remove("")
        if let sender = raw["senderThreadId"] as? String { ids.remove(sender) }
        guard !ids.isEmpty else { return false }
        let prompt = GrokChildReference.clean(raw["prompt"] ?? raw["message"])
        let title = GrokChildReference.clean(raw["description"]) ?? prompt.map { String($0.prefix(60)) }
        for id in ids.sorted() {
            let state = states[id] as? [String: Any] ?? [:]
            let terminal = raw["__codegCodexSubagentState"] as? String
            let status = terminal ?? state["status"] as? String ?? (state["completed"] != nil ? "completed" : states[id] as? String)
            let message = GrokChildReference.clean(state["message"] ?? state["completed"])
            let index = rows.firstIndex { $0.childSessionId == id && $0.childConversationId == nil }
                ?? rows.firstIndex { $0.id == "tool-\(call)" && $0.childSessionId == nil }
            let key = ids.count == 1 && launch ? "tool-\(call)" : "native-\(id)"
            var row = index.map { rows[$0] } ?? SubagentItem(
                id: key, source: launch && ids.count == 1 ? .inlineTool(toolCallId: call) : .nativeSession(id),
                title: title ?? "Codex · \(id.prefix(8))", agentName: "Codex", prompt: prompt,
                status: "launched", thinkingText: "", outputText: "", toolCalls: [], childConversationId: nil,
                childSessionId: id, activityDate: date)
            if row.childSessionId == nil {
                row.childSessionId = id
                row.status = "launched"
                row.outputText = ""
            }
            if launch {
                row.prompt = prompt ?? row.prompt
                row.title = title ?? row.title
                row.agentName = GrokChildReference.clean(raw["agent_type"]) ?? "Codex"
            }
            if let status, SubagentItem.normalizedStatus(status) != "unknown" {
                let settled = ["completed", "failed", "cancelled"].contains(SubagentItem.normalizedStatus(row.status))
                if !settled || (!historical && ["completed", "failed"].contains(SubagentItem.normalizedStatus(status))) {
                    row.status = SubagentItem.normalizedStatus(status)
                }
            }
            if let message, !historical || row.outputText.isEmpty { row.outputText = message }
            if let index { rows[index] = row } else { rows.append(row) }
        }
        return true
    }
}

final class NativeChildSnapshot {
    let items: [SubagentItem]
    init(_ children: [SubagentItem]) {
        items = children.suffix(32).map { child in
            var summary = child
            summary.stopTaskId = nil
            summary.thinkingText = ""
            summary.outputText = String(child.outputText.prefix(512))
            summary.prompt = nil
            summary.toolCalls = []
            return summary
        }
    }
}
