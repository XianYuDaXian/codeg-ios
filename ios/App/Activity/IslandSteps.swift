import Foundation

extension ActivityPreview {
    /// Project the current turn before ActivityKit coalesces updates, so a burst still includes intermediate tools.
    static func steps(in blocks: [LiveBlock]) -> [IslandStep] {
        var rows: [IslandStep] = []
        for index in blocks.indices.reversed() {
            let block = blocks[index]
            let label: String
            let text: String
            switch block.kind {
            case .thinking(let value):
                label = "思考"
                text = latestLine(value, limit: 96)
            case .text(let value):
                label = "回复"
                text = latestLine(value, limit: 96)
            case .toolCall(let tool):
                if let detail = detail(for: [block]), let name = detail.tool {
                    label = detail.phase ?? "工具"
                    if let plus = detail.additions, let minus = detail.deletions, plus + minus > 0 {
                        text = "+\(plus) −\(minus)  \(name)"
                    } else { text = name }
                } else {
                    // Keep raw shell commands, arguments and command output off the Lock Screen.
                    label = tool.childSessionId == nil ? "命令" : "助手"
                    text = tool.rawInput.flatMap { description(in: $0) } ?? (tool.isError ? "执行失败" : "执行任务")
                }
            case .plan(let entries):
                guard let item = entries.first(where: { $0.status == "in_progress" }) ?? entries.first else { continue }
                label = "计划"
                text = CodegPlainText.cleanSummary(item.content, maxChars: 96)
            case .steering: continue
            }
            if !text.isEmpty { rows.append(IslandStep(id: index, label: label, text: text)) }
            if rows.count == IslandStep.limit { break }
        }
        return rows.reversed()
    }
}
