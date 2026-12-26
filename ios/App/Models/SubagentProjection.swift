import Foundation

extension SubagentItem {
    static func normalizedStatus(_ raw: String?) -> String {
        switch raw?.lowercased() {
        case "running", "inprogress", "in_progress", "prompting": return "running"
        case "pending", "pendinginit", "queued": return "queued"
        case "waiting", "waiting_for_input", "waiting_for_permission": return "waiting"
        case "pending_review": return "pending_review"
        case "failed", "error", "errored", "notfound": return "failed"
        case "cancelled", "canceled", "stopped", "interrupted", "shutdown": return "cancelled"
        case "completed", "done", "success", "finished": return "completed"
        default: return "unknown"
        }
    }

    var statusLabel: String {
        if status == "launched" { return "已启动" }
        switch Self.normalizedStatus(status) {
        case "running": return "正在进行"
        case "queued": return "排队中"
        case "waiting": return "等待输入"
        case "pending_review": return "待确认"
        case "completed": return "已完成"
        case "failed": return "失败"
        case "cancelled": return "已停止"
        default: return "未知状态"
        }
    }

    // A successful delegation is a launch acknowledgement. Its nested child can still be running.
    static func receipt(_ output: String) -> (id: Int, status: String?)? {
        guard output.contains("child_conversation_id") else { return nil }
        func read(_ raw: String, depth: Int) -> (Int, String?)? {
            guard depth < 3 else { return nil }
            let lines = raw.split(whereSeparator: \.isNewline)
            for candidate in [raw] + (lines.count > 1 ? lines.suffix(3).map(String.init) : []) {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(candidate.utf8)) as? [String: Any] else { continue }
                if let id = (obj["child_conversation_id"] as? Int) ?? (obj["child_conversation_id"] as? String).flatMap(Int.init), id > 0 {
                    return (id, obj["status"] as? String)
                }
                if let content = obj["content"] as? String, let row = read(content, depth: depth + 1) { return row }
            }
            return nil
        }
        return read(output, depth: 0)
    }

    static func resolved(_ raw: [Self]) -> [Self] {
        var rows: [Int: Self] = [:]
        var calls: [String: Int] = [:]
        for item in raw {
            guard case .childConversation(let id) = item.source else { continue }
            rows[id] = item
            if let call = item.parentToolUseId, !call.isEmpty { calls[call] = id }
        }
        var result: [Self] = []
        var seen = Set<Int>()
        for var item in raw {
            if case .inlineTool(let call) = item.source {
                let launch = receipt(item.outputText)
                item.childConversationId = calls[call] ?? item.childConversationId ?? launch?.id
                if let launch {
                    item.outputText = ""
                    if let state = launch.status { item.status = normalizedStatus(state) }
                }
                if let id = item.childConversationId, var child = rows[id] {
                    child.prompt = item.prompt ?? child.prompt
                    if !item.outputText.isEmpty { child.outputText = item.outputText }
                    rows[id] = child
                    continue
                }
            }
            if case .childConversation = item.source { continue }
            if let id = item.childConversationId, !seen.insert(id).inserted { continue }
            result.append(item)
        }
        for item in raw {
            if case .childConversation(let id) = item.source, seen.insert(id).inserted, let child = rows[id] {
                result.append(child)
            }
        }
        return result
    }

    static func newestFirst(_ items: [Self]) -> [Self] {
        items.enumerated().sorted { a, b in
            let lhs = a.element.activityDate ?? (a.element.isRunning ? .distantFuture : .distantPast)
            let rhs = b.element.activityDate ?? (b.element.isRunning ? .distantFuture : .distantPast)
            if lhs != rhs { return lhs > rhs }
            let x = a.element.childConversationId ?? 0, y = b.element.childConversationId ?? 0
            if x != y { return x > y }
            return a.offset > b.offset
        }.map(\.element)
    }
}
