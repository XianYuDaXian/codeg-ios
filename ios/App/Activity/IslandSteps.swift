import Foundation

extension ActivityPreview {
    /// Project the current turn before ActivityKit coalesces updates, so a burst still includes intermediate tools.
    static func steps(in blocks: [LiveBlock]) -> [IslandStep] {
        let hasPlanTool = blocks.contains { block in
            if case .toolCall(let tool) = block.kind, !tool.isError {
                return ToolPlanParser.mayBePlanTool(toolName: tool.title, input: tool.rawInput)
            }
            return false
        }
        let blocks = hasPlanTool ? ToolPlanParser.projecting(blocks) : blocks
        var rows: [IslandStep] = []
        for index in blocks.indices.reversed() {
            let block = blocks[index]
            let label: String
            let text: String
            var command: String?
            var additions: Int?
            var deletions: Int?
            switch block.kind {
            case .thinking(let value):
                label = "思考"
                text = latestLine(value, limit: 96)
            case .text(let value):
                label = "回复"
                text = latestLine(value, limit: 96)
            case .toolCall(let tool):
                if ContextCompaction.matches(tool.title) {
                    label = "压缩"
                    text = ContextCompaction.statusText(status: tool.status, isError: tool.isError)
                } else if let detail = detail(for: [block]), let name = detail.tool {
                    label = detail.phase ?? "工具"
                    if let plus = detail.additions, let minus = detail.deletions, plus + minus > 0 {
                        additions = plus
                        deletions = minus
                    }
                    text = name
                } else {
                    if tool.childSessionId == nil {
                        command = tool.rawInput.flatMap { shellPreview($0) }
                    }
                    label = tool.childSessionId == nil ? "命令" : "助手"
                    text = tool.rawInput.flatMap { description(in: $0) } ?? (tool.isError ? "执行失败" : "执行任务")
                }
            case .plan(let entries):
                label = "计划"
                text = ToolPlanParser.summary(entries)
            case .steering: continue
            }
            if !text.isEmpty {
                rows.append(IslandStep(id: index, label: label, text: text, commandPreview: command,
                                       additions: additions, deletions: deletions))
            }
            if rows.count == IslandStep.limit { break }
        }
        return rows.reversed()
    }

    // Only an explicit command field may supply the expanded preview, never stdout.
    static func shellPreview(_ input: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any] else { return nil }
        for source in [object, object["arguments"] as? [String: Any], object["input"] as? [String: Any]] {
            guard let source else { continue }
            for key in ["command", "cmd", "CommandLine", "commandLine", "command_line", "script", "argv"] {
                let value = source[key]
                var raw = value as? String
                if let args = value as? [String] {
                    if args.count == 3, ["-lc", "-c", "-command"].contains(args[1].lowercased()) {
                        raw = args[2]
                    } else { raw = args.joined(separator: " ") }
                }
                guard let line = raw?.split(whereSeparator: \.isNewline).first else { continue }
                let command = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                guard !command.isEmpty else { continue }
                guard command.range(of: #"(?i)private|secret|password|passwd|token|credential|cookie|authorization|bearer|api[-_]?key|access[-_]?key|://[^/\s]*@|(?:^|\s)(?:-u|-p|-H|--header|--user|--data\S*|-d)\s|\b\w+=\S|[a-z0-9_+/=-]{32,}"#, options: .regularExpression) == nil else { return nil }
                // Leave room for all six step descriptions and the rest of ContentState.
                var preview = ""
                for character in command {
                    guard preview.utf8.count + character.utf8.count <= 120 else { break }
                    preview.append(character)
                }
                return preview.isEmpty ? nil : preview
            }
        }
        return nil
    }
}
