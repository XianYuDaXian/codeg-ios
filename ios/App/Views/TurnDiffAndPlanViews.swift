import SwiftUI
import UIKit

// MARK: - Unified File Diff Model & Parser (Matches Web `ReplyArtifacts` & Tool Diff Rows)

struct DiffLineItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case context
        case addition
        case deletion
        case header
    }
    let id: Int
    let kind: Kind
    let text: String
}

struct ToolFileDiff: Identifiable, Equatable {
    let id: String
    let path: String
    let additions: Int
    let deletions: Int
    let isNewFile: Bool
    let lines: [DiffLineItem]

    var fileName: String {
        let norm = path.replacingOccurrences(of: "\\", with: "/")
        return (norm as NSString).lastPathComponent
    }

    var shortPath: String {
        let norm = path.replacingOccurrences(of: "\\", with: "/")
        let comps = norm.split(separator: "/").map(String.init)
        if comps.count <= 3 { return norm }
        return "…/" + comps.suffix(3).joined(separator: "/")
    }

    var directoryPath: String {
        let norm = path.replacingOccurrences(of: "\\", with: "/")
        let dir = (norm as NSString).deletingLastPathComponent
        return dir == "." ? "" : dir
    }
}

enum ToolDiffParser {
    private static let editToolKeywords = [
        "edit_file", "write_file", "replace_file_content", "multi_replace_file_content",
        "write_to_file", "apply_patch", "str_replace", "multiedit", "edit", "write",
    ]

    static func isFileEditTool(name: String) -> Bool {
        let lower = name.lowercased()
        if lower == "edit" || lower == "write" || lower == "multiedit" { return true }
        return editToolKeywords.contains { lower.contains($0) }
    }

    static func parse(toolName: String, kind: String? = nil, input: String?, output: String?) -> ToolFileDiff? {
        let lowerKind = (kind ?? "").lowercased()
        let isEditByNameOrKind = isFileEditTool(name: toolName)
            || lowerKind == "edit" || lowerKind == "write" || lowerKind == "delete" || lowerKind == "move"
        let rawInput = input?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let dict: [String: Any]? = {
            guard !rawInput.isEmpty, let data = rawInput.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }()

        // Also detect edits by JSON input shape (Antigravity live stream uses `title = "File /..."`)
        let hasEditPayloadKeys: Bool = {
            guard let dict else { return rawInput.contains("*** Begin Patch") }
            if dict["Edits"] != nil || dict["edits"] != nil || dict["ReplacementChunks"] != nil { return true }
            if dict["Target"] != nil || dict["Replacement"] != nil || dict["old_string"] != nil || dict["new_string"] != nil || dict["oldString"] != nil || dict["newString"] != nil || dict["TargetContent"] != nil { return true }
            if (dict["Content"] != nil || dict["CodeContent"] != nil || dict["content"] != nil)
                && (dict["Path"] != nil || dict["path"] != nil || dict["file_path"] != nil || dict["filePath"] != nil || dict["TargetFile"] != nil) {
                return true
            }
            return false
        }()

        guard isEditByNameOrKind || hasEditPayloadKeys else { return nil }
        guard !rawInput.isEmpty else {
            return parseUnifiedDiffFallback(path: nil, text: output)
        }
        guard let dict else {
            return parseUnifiedDiffFallback(path: nil, text: rawInput) ?? parseUnifiedDiffFallback(path: nil, text: output)
        }

        let path = firstString(dict, keys: ["Path", "path", "file_path", "filePath", "TargetFile", "target_file", "file", "filepath"]) ?? "文件"

        // 1. Multi-edit arrays: `Edits` (`Target`/`Replacement`), `edits`, `ReplacementChunks` (`TargetContent`/`ReplacementContent`)
        if let edits = (dict["Edits"] as? [[String: Any]]) ?? (dict["edits"] as? [[String: Any]]) ?? (dict["ReplacementChunks"] as? [[String: Any]]), !edits.isEmpty {
            var allLines: [DiffLineItem] = []
            var adds = 0
            var dels = 0
            var seq = 0
            for (idx, item) in edits.enumerated() {
                let target = firstString(item, keys: ["Target", "TargetContent", "old_string", "oldString", "oldText", "old_str"]) ?? ""
                let replacement = firstString(item, keys: ["Replacement", "ReplacementContent", "new_string", "newString", "newText", "new_str"]) ?? ""
                if edits.count > 1 {
                    allLines.append(DiffLineItem(id: seq, kind: .header, text: "@@ 变更块 #\(idx + 1) @@"))
                    seq += 1
                }
                let hunk = buildLineDiff(old: target, new: replacement, startId: &seq)
                allLines.append(contentsOf: hunk.lines)
                adds += hunk.additions
                dels += hunk.deletions
            }
            if adds > 0 || dels > 0 || !allLines.isEmpty {
                return ToolFileDiff(id: "\(path)-\(adds)-\(dels)", path: path, additions: adds, deletions: dels, isNewFile: false, lines: allLines)
            }
        }

        // 2. Single Target/Replacement pair
        let oldStr = firstString(dict, keys: ["Target", "TargetContent", "old_string", "oldString", "oldText", "old_str"])
        let newStr = firstString(dict, keys: ["Replacement", "ReplacementContent", "new_string", "newString", "newText", "new_str"])
        if oldStr != nil || newStr != nil {
            var seq = 0
            let hunk = buildLineDiff(old: oldStr ?? "", new: newStr ?? "", startId: &seq)
            return ToolFileDiff(id: "\(path)-\(hunk.additions)-\(hunk.deletions)", path: path, additions: hunk.additions, deletions: hunk.deletions, isNewFile: false, lines: hunk.lines)
        }

        // 3. Patch / diff string
        if let patch = firstString(dict, keys: ["patch", "diff", "Patch"]) {
            if let parsed = parseUnifiedDiffFallback(path: path, text: patch) {
                return parsed
            }
        }

        // 4. Write new/overwrite file content
        if let content = firstString(dict, keys: ["Content", "CodeContent", "content", "text"]) {
            let rawLines = content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            let capped = Array(rawLines.prefix(260))
            let items = capped.enumerated().map { idx, line in
                DiffLineItem(id: idx, kind: .addition, text: line)
            }
            return ToolFileDiff(
                id: "\(path)-new-\(rawLines.count)",
                path: path,
                additions: rawLines.count,
                deletions: 0,
                isNewFile: true,
                lines: items
            )
        }

        // 5. Fallback: extract `(+X/-Y lines)` from output
        if let out = output, let parsed = parseOutputLineSummary(path: path, output: out) {
            return parsed
        }
        return nil
    }

    static func aggregateTurnDiffs(from blocks: [ContentBlock]) -> [ToolFileDiff] {
        var resultsById: [String: String] = [:]
        for b in blocks {
            if case .toolResult(let id, let out, _, _) = b, let id, let out {
                resultsById[id] = out
            }
        }
        var order: [String] = []
        var byPath: [String: (adds: Int, dels: Int, isNew: Bool, lines: [DiffLineItem])] = [:]
        for b in blocks {
            guard case .toolUse(let id, let name, let input, _, _) = b else { continue }
            let out = id.flatMap { resultsById[$0] }
            guard let diff = parse(toolName: name, input: input, output: out) else { continue }
            let key = diff.path.replacingOccurrences(of: "\\", with: "/")
            if var existing = byPath[key] {
                existing.adds += diff.additions
                existing.dels += diff.deletions
                existing.isNew = existing.isNew && diff.isNewFile
                let offset = existing.lines.count + 1
                existing.lines.append(DiffLineItem(id: offset, kind: .header, text: "@@ 后续变更 @@"))
                for (i, line) in diff.lines.enumerated() {
                    existing.lines.append(DiffLineItem(id: offset + 1 + i, kind: line.kind, text: line.text))
                }
                byPath[key] = existing
            } else {
                order.append(key)
                byPath[key] = (diff.additions, diff.deletions, diff.isNewFile, diff.lines)
            }
        }
        return order.compactMap { key in
            guard let entry = byPath[key] else { return nil }
            return ToolFileDiff(
                id: key,
                path: key,
                additions: entry.adds,
                deletions: entry.dels,
                isNewFile: entry.isNew,
                lines: entry.lines
            )
        }
    }

    private static func buildLineDiff(old: String, new: String, startId: inout Int) -> (lines: [DiffLineItem], additions: Int, deletions: Int) {
        let oldLines = old.isEmpty ? [] : old.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let newLines = new.isEmpty ? [] : new.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")

        // Trim common leading and trailing context lines so edits show crisp focused hunks (like git diff!)
        var prefix = 0
        let minLen = min(oldLines.count, newLines.count)
        while prefix < minLen && oldLines[prefix] == newLines[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < (minLen - prefix) &&
              oldLines[oldLines.count - 1 - suffix] == newLines[newLines.count - 1 - suffix] {
            suffix += 1
        }

        let removed = Array(oldLines[prefix..<(oldLines.count - suffix)])
        let added = Array(newLines[prefix..<(newLines.count - suffix)])

        var out: [DiffLineItem] = []
        let contextBefore = Array(oldLines[max(0, prefix - 2)..<prefix])
        let contextAfter = Array(oldLines[(oldLines.count - suffix)..<min(oldLines.count, oldLines.count - suffix + 2)])

        for l in contextBefore {
            out.append(DiffLineItem(id: startId, kind: .context, text: l))
            startId += 1
        }
        for l in removed.prefix(160) {
            out.append(DiffLineItem(id: startId, kind: .deletion, text: l))
            startId += 1
        }
        for l in added.prefix(160) {
            out.append(DiffLineItem(id: startId, kind: .addition, text: l))
            startId += 1
        }
        for l in contextAfter {
            out.append(DiffLineItem(id: startId, kind: .context, text: l))
            startId += 1
        }
        return (out, added.count, removed.count)
    }

    private static func parseUnifiedDiffFallback(path: String?, text: String?) -> ToolFileDiff? {
        guard let text, !text.isEmpty else { return nil }
        let rawLines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var resolvedPath = path ?? "变更"
        var items: [DiffLineItem] = []
        var adds = 0
        var dels = 0
        for (idx, line) in rawLines.prefix(300).enumerated() {
            if line.hasPrefix("+++ b/") {
                resolvedPath = String(line.dropFirst(6))
                continue
            }
            if line.hasPrefix("--- ") || line.hasPrefix("+++ ") || line.hasPrefix("diff --git") {
                continue
            }
            if line.hasPrefix("@@") {
                items.append(DiffLineItem(id: idx, kind: .header, text: line))
            } else if line.hasPrefix("+") {
                adds += 1
                items.append(DiffLineItem(id: idx, kind: .addition, text: String(line.dropFirst())))
            } else if line.hasPrefix("-") {
                dels += 1
                items.append(DiffLineItem(id: idx, kind: .deletion, text: String(line.dropFirst())))
            } else if !items.isEmpty {
                items.append(DiffLineItem(id: idx, kind: .context, text: line.hasPrefix(" ") ? String(line.dropFirst()) : line))
            }
        }
        guard adds > 0 || dels > 0 else { return nil }
        return ToolFileDiff(id: "\(resolvedPath)-\(adds)-\(dels)", path: resolvedPath, additions: adds, deletions: dels, isNewFile: false, lines: items)
    }

    private static func parseOutputLineSummary(path: String, output: String) -> ToolFileDiff? {
        // Matches `(+69/-2 lines)` or `+69 -2`
        guard let regex = try? NSRegularExpression(pattern: #"\+(\d+)\s*/?\s*-(\d+)"#),
              let match = regex.firstMatch(in: output, range: NSRange(output.startIndex..<output.endIndex, in: output)),
              let r1 = Range(match.range(at: 1), in: output),
              let r2 = Range(match.range(at: 2), in: output),
              let adds = Int(output[r1]),
              let dels = Int(output[r2]) else {
            return nil
        }
        return ToolFileDiff(id: "\(path)-\(adds)-\(dels)", path: path, additions: adds, deletions: dels, isNewFile: false, lines: [])
    }

    private static func firstString(_ dict: [String: Any], keys: [String]) -> String? {
        for k in keys {
            if let v = dict[k] as? String { return v }
        }
        return nil
    }
}

// MARK: - Plan Update Tool Parser (`update_steps`, `TodoWrite`, `update_plan`)

struct ToolPlanParser {
    private var order: [String] = []
    private var byID: [String: PlanEntry] = [:]

    static func parseEntries(toolName: String, input: String?, output: String? = nil) -> [PlanEntry]? {
        var parser = Self()
        return parser.apply(toolName: toolName, input: input, output: output)
    }

    static func summary(_ entries: [PlanEntry]) -> String {
        let done = entries.filter { $0.status == "completed" || $0.status == "done" }.count
        let current = entries.first { $0.status == "in_progress" } ?? entries.first { $0.status == "pending" } ?? entries.last
        return "\(done)/\(entries.count) · " + CodegPlainText.cleanSummary(current?.content ?? "更新计划", maxChars: 84)
    }

    private static let planToolNames = [
        "updatesteps", "todowrite", "updateplan", "writetodos", "updatingplan", "更新计划",
    ]

    static func mayBePlanTool(toolName: String, input: String?, output: String? = nil) -> Bool {
        let normalized = toolName.lowercased().filter { $0.isLetter }
        if planToolNames.contains(where: { normalized.contains($0) }) {
            if let input, !input.isEmpty { return true }
            if let output, !output.isEmpty { return true }
        }
        guard let input,
              input.contains("todos") || input.contains("plan") || input.contains("entries") || input.contains("steps") else {
            return false
        }
        if planToolNames.contains(where: { normalized.contains($0) }) { return true }
        return input.contains("\"variant\"")
    }

    static func projecting(_ blocks: [LiveBlock]) -> [LiveBlock] {
        // 当本回合已存在后端权威的 `todo`（`.plan`）条目时，不再把局部 `todo_write` 工具调用投影为残缺计划，
        // 避免 `merge: true` 只带 `id` 时盖出 `t4/t5/t6` 占位行，对齐网页端 `ai-elements-adapter.ts`。
        let hasAuthoritativePlan = blocks.contains { block in
            if case .plan(let entries) = block.kind, !entries.isEmpty { return true }
            return false
        }
        var parser = Self()
        var result: [LiveBlock] = []
        result.reserveCapacity(blocks.count)
        for block in blocks {
            guard case .toolCall(let tool) = block.kind, !tool.isError else {
                result.append(block)
                continue
            }
            let output = tool.rawOutput ?? tool.content
            let isPlanCall = tool.kind.lowercased() == "todo"
                || mayBePlanTool(toolName: tool.title, input: tool.rawInput, output: output)
            if hasAuthoritativePlan && isPlanCall {
                continue
            }
            if isPlanCall,
               let entries = parser.apply(toolName: tool.title, input: tool.rawInput, output: output) {
                result.append(LiveBlock(id: block.id, kind: .plan(entries)))
            } else {
                result.append(block)
            }
        }
        return result
    }

    private static func normalizeStatus(_ raw: String?) -> String {
        switch (raw ?? "pending").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "done", "completed", "complete", "x": return "completed"
        case "in_progress", "in-progress", "running", "active", "doing": return "in_progress"
        case "failed", "error": return "failed"
        case "skipped", "cancelled", "canceled": return "skipped"
        default: return "pending"
        }
    }

    /// 解析 `todo_write` 等计划工具返回的合并后完整列表文本（如 `- [completed] t1: 任务描述`），
    /// 避免增量 `merge: true` 只含 `id` 时缺失正文或条目不全。
    private static func parseOutputEntries(_ output: String?) -> [(id: String, entry: PlanEntry)]? {
        guard let output else { return nil }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 先尝试 JSON 格式输出（包含 todos / steps / entries / plan 数组，以及 Grok `TodosUpdated` 包装）
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("["),
           let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) {
            if let dict = obj as? [String: Any],
               let updated = dict["TodosUpdated"] as? [String: Any] {
                if let summary = updated["summary_for_prompt"] as? String,
                   let fromSummary = parseOutputEntries(summary) {
                    return fromSummary
                }
                if let todos = updated["todos"] as? [[String: Any]], !todos.isEmpty {
                    var parsed: [(String, PlanEntry)] = []
                    for (idx, item) in todos.enumerated() {
                        let id = (item["id"] as? String) ?? (item["id"] as? NSNumber)?.stringValue ?? "#\(idx)"
                        guard let title = ["content", "title", "step", "text"].compactMap({ item[$0] as? String }).first,
                              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                        let status = normalizeStatus(item["status"] as? String)
                        parsed.append((id, PlanEntry(content: title, priority: item["priority"] as? String, status: status)))
                    }
                    if !parsed.isEmpty { return parsed }
                }
            }
            let arr: [[String: Any]]?
            if let list = obj as? [[String: Any]] {
                arr = list
            } else if let dict = obj as? [String: Any] {
                arr = ["todos", "steps", "entries", "plan"].compactMap { dict[$0] as? [[String: Any]] }.first
            } else {
                arr = nil
            }
            if let arr, !arr.isEmpty {
                var parsed: [(String, PlanEntry)] = []
                for (idx, item) in arr.enumerated() {
                    let id = (item["id"] as? String) ?? (item["id"] as? NSNumber)?.stringValue ?? "#\(idx)"
                    guard let title = ["content", "title", "step", "text"].compactMap({ item[$0] as? String }).first,
                          !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    let status = normalizeStatus(item["status"] as? String)
                    parsed.append((id, PlanEntry(content: title, priority: item["priority"] as? String, status: status)))
                }
                if !parsed.isEmpty { return parsed }
            }
        }

        // 解析行式清单：`- [status] id: content` 或 `- [status] content`
        var rows: [(String, PlanEntry)] = []
        for (lineIdx, rawLine) in trimmed.components(separatedBy: .newlines).enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("- [") || line.hasPrefix("* [") else { continue }
            guard let closeIdx = line.firstIndex(of: "]") else { continue }
            let bracketStart = line.index(line.startIndex, offsetBy: 3)
            guard bracketStart <= closeIdx else { continue }
            let rawStatus = String(line[bracketStart..<closeIdx])
            let afterBracket = line[line.index(after: closeIdx)...].trimmingCharacters(in: .whitespaces)
            guard !afterBracket.isEmpty else { continue }

            let id: String
            let content: String
            if let colonRange = afterBracket.range(of: ": ") {
                let candidateId = String(afterBracket[..<colonRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let rest = String(afterBracket[colonRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !candidateId.isEmpty && !candidateId.contains(" ") && candidateId.count <= 32 && !rest.isEmpty {
                    id = candidateId
                    content = rest
                } else {
                    id = "#\(lineIdx)"
                    content = afterBracket
                }
            } else {
                id = "#\(lineIdx)"
                content = afterBracket
            }
            rows.append((id, PlanEntry(content: content, priority: nil, status: normalizeStatus(rawStatus))))
        }
        return rows.isEmpty ? nil : rows
    }

    mutating func apply(toolName: String, input: String?, output: String? = nil) -> [PlanEntry]? {
        guard Self.mayBePlanTool(toolName: toolName, input: input, output: output) else { return nil }

        // 若工具已返回合并后的完整清单（例如 `todo_write` 的 stdout），以输出为准并同步刷新累积状态。
        if let fromOutput = Self.parseOutputEntries(output) {
            order.removeAll(keepingCapacity: true)
            byID.removeAll(keepingCapacity: true)
            for (id, entry) in fromOutput {
                if byID[id] == nil { order.append(id) }
                byID[id] = entry
            }
            return order.compactMap { byID[$0] }
        }

        guard let input,
              let root = try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any] else { return nil }
        let dict = (root["arguments"] as? [String: Any]) ?? (root["input"] as? [String: Any]) ?? root
        let variant = (dict["variant"] as? String) ?? (root["variant"] as? String) ?? ""
        let name = (toolName + " " + variant).lowercased().filter { $0.isLetter }
        guard Self.planToolNames.contains(where: { name.contains($0) }),
              let arr = ["steps", "todos", "entries", "plan"].compactMap({ dict[$0] as? [[String: Any]] }).first else { return nil }
        let isMerge = dict["merge"] as? Bool == true
        if !isMerge { order.removeAll(); byID.removeAll() }
        for (index, item) in arr.enumerated() {
            let id = (item["id"] as? String) ?? (item["id"] as? NSNumber)?.stringValue ?? "#\(index)"
            let prior = byID[id]
            let explicitTitle = ["title", "content", "step", "text"]
                .compactMap { item[$0] as? String }
                .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            // 增量 merge 更新只携带 id 与 status 且无历史正文时，不伪造仅有 id（如 t4/t6）的残缺条目。
            guard let title = explicitTitle ?? prior?.content,
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let normalizedStatus = Self.normalizeStatus((item["status"] as? String) ?? prior?.status)
            if prior == nil { order.append(id) }
            byID[id] = PlanEntry(
                content: title,
                priority: (item["priority"] as? String) ?? prior?.priority,
                status: normalizedStatus
            )
        }
        let entries = order.compactMap { byID[$0] }
        return entries.isEmpty ? nil : entries
    }
}

// MARK: - Colorized Unified Diff Viewer

struct InlineDiffCodeView: View {
    @Environment(\.codegPalette) private var palette
    let lines: [DiffLineItem]

    var body: some View {
        ScrollView([.horizontal, .vertical], showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines) { line in
                    HStack(spacing: 6) {
                        Text(prefix(for: line.kind))
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(prefixColor(for: line.kind))
                            .frame(width: 12, alignment: .center)
                        Text(line.text.isEmpty ? " " : line.text)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(textColor(for: line.kind))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 1.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(rowBackground(for: line.kind))
                }
            }
            .textSelection(.enabled)
            .padding(.vertical, 6)
            .background(DisableScrollsToTop())
        }
    }

    private func prefix(for kind: DiffLineItem.Kind) -> String {
        switch kind {
        case .addition: return "+"
        case .deletion: return "-"
        case .header: return "@"
        case .context: return " "
        }
    }

    private func prefixColor(for kind: DiffLineItem.Kind) -> Color {
        switch kind {
        case .addition: return palette.success
        case .deletion: return palette.destructive
        case .header: return palette.accent
        case .context: return palette.textTertiary
        }
    }

    private func textColor(for kind: DiffLineItem.Kind) -> Color {
        switch kind {
        case .addition: return palette.text
        case .deletion: return palette.text.opacity(0.85)
        case .header: return palette.accent
        case .context: return palette.textSecondary
        }
    }

    private func rowBackground(for kind: DiffLineItem.Kind) -> Color {
        switch kind {
        case .addition: return palette.success.opacity(0.14)
        case .deletion: return palette.destructive.opacity(0.14)
        case .header: return palette.accent.opacity(0.08)
        case .context: return Color.clear
        }
    }
}

// MARK: - Turn Changed Files Summary Card (Web `ReplyArtifacts` Parity: "改动文件 | 6 个文件 | +269 -39 >")

struct TurnChangedFilesCard: View {
    @Environment(\.codegPalette) private var palette
    let files: [ToolFileDiff]

    @State private var expanded = false
    @State private var inspectingFile: ToolFileDiff?

    private var totalAdditions: Int { files.reduce(0) { $0 + $1.additions } }
    private var totalDeletions: Int { files.reduce(0) { $0 + $1.deletions } }

    var body: some View {
        if !files.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        expanded.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.badge.plus")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                        Text("改动文件")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.text)

                        Text("\(files.count) 个文件")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(palette.border, lineWidth: 0.5))

                        HStack(spacing: 5) {
                            Text("+\(totalAdditions)")
                                .foregroundStyle(palette.success)
                            Text("-\(totalDeletions)")
                                .foregroundStyle(palette.destructive)
                        }
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(palette.border, lineWidth: 0.5))

                        Spacer(minLength: 4)

                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.textTertiary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(CodegButtonStyle())

                if expanded {
                    Divider().overlay(palette.border)
                    VStack(spacing: 0) {
                        ForEach(Array(files.enumerated()), id: \.element.id) { idx, file in
                            Button {
                                inspectingFile = file
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: file.isNewFile ? "doc.badge.plus" : "doc.text")
                                        .font(.system(size: 13))
                                        .foregroundStyle(file.isNewFile ? palette.success : palette.textSecondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(file.fileName)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(palette.text)
                                            .lineLimit(1)
                                        if !file.directoryPath.isEmpty {
                                            Text(file.directoryPath)
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(palette.textTertiary)
                                                .lineLimit(1)
                                                .truncationMode(.head)
                                        }
                                    }
                                    Spacer(minLength: 6)
                                    HStack(spacing: 5) {
                                        if file.additions > 0 {
                                            Text("+\(file.additions)")
                                                .foregroundStyle(palette.success)
                                        }
                                        if file.deletions > 0 {
                                            Text("-\(file.deletions)")
                                                .foregroundStyle(palette.destructive)
                                        }
                                    }
                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(palette.textTertiary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(CodegButtonStyle())

                            if idx < files.count - 1 {
                                Divider().overlay(palette.border.opacity(0.6))
                            }
                        }
                    }
                }
            }
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))
            .sheet(item: $inspectingFile) { file in
                NavigationStack {
                    VStack(spacing: 0) {
                        HStack(spacing: 8) {
                            Text(file.shortPath)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                            Spacer()
                            HStack(spacing: 6) {
                                Text("+\(file.additions)").foregroundStyle(palette.success)
                                Text("-\(file.deletions)").foregroundStyle(palette.destructive)
                            }
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(palette.surface)
                        Divider().overlay(palette.border)

                        if file.lines.isEmpty {
                            Text("该编辑调用未返回详细行级 Diff。")
                                .font(CodegTheme.secondary)
                                .foregroundStyle(palette.textSecondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            InlineDiffCodeView(lines: file.lines)
                        }
                    }
                    .background(palette.background.ignoresSafeArea())
                    .navigationTitle(file.fileName)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { inspectingFile = nil }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
    }
}

// MARK: - Web-Parity Tool Step Classification & Activity Timeline Rows
// Mirrors `src/lib/activity/describe-tool-call.ts`, `group.ts`, and `src/components/message/activity/*`

enum ToolStepKind: String, Equatable {
    case read
    case search
    case glob
    case list
    case fetch
    case webSearch
    case memory
    case edit
    case write
    case command
    case agent
    case mcp
    case generic

    var isExplore: Bool {
        switch self {
        case .read, .search, .glob, .list, .fetch, .webSearch, .memory: return true
        default: return false
        }
    }

    var isCommand: Bool { self == .command }

    var iconName: String {
        switch self {
        case .read: return "doc.text"
        case .search: return "magnifyingglass"
        case .glob: return "doc.text.magnifyingglass"
        case .list: return "folder"
        case .fetch, .webSearch: return "globe"
        case .memory: return "brain"
        case .edit: return "square.and.pencil"
        case .write: return "doc.badge.plus"
        case .command: return "terminal"
        case .agent: return "person.2"
        case .mcp: return "powerplug"
        case .generic: return "wrench"
        }
    }

    var verbLabel: String {
        switch self {
        case .read: return "读取"
        case .search: return "搜索"
        case .glob: return "查找"
        case .list: return "列出"
        case .fetch: return "抓取"
        case .webSearch: return "联网搜索"
        case .memory: return "回忆"
        case .edit: return "编辑"
        case .write: return "新建"
        case .command: return "命令"
        case .agent: return "子代理"
        case .mcp: return "工具"
        case .generic: return "工具"
        }
    }
}

struct ToolStepDescriptor: Equatable {
    let kind: ToolStepKind
    let verb: String
    let target: String
    let fullDescription: String?
    let lineRangeBadge: String?
    let metricText: String?
    let diff: ToolFileDiff?
    let extraLinesBadge: String?
    let isMonospaceTarget: Bool
    /// 当读取步骤指向本地图片文件时保留原始路径，用于内联渲染图片预览。
    let readImagePath: String?

    init(
        kind: ToolStepKind,
        verb: String,
        target: String,
        fullDescription: String? = nil,
        lineRangeBadge: String?,
        metricText: String?,
        diff: ToolFileDiff?,
        extraLinesBadge: String?,
        isMonospaceTarget: Bool,
        readImagePath: String? = nil
    ) {
        self.kind = kind
        self.verb = verb
        self.target = target
        self.fullDescription = fullDescription
        self.lineRangeBadge = lineRangeBadge
        self.metricText = metricText
        self.diff = diff
        self.extraLinesBadge = extraLinesBadge
        self.isMonospaceTarget = isMonospaceTarget
        self.readImagePath = readImagePath
    }

    var compactSummary: String {
        var parts = [verb]
        if !target.isEmpty { parts.append(target) }
        if let lineRangeBadge, !lineRangeBadge.isEmpty { parts.append(lineRangeBadge) }
        if let diff, (diff.additions > 0 || diff.deletions > 0) {
            parts.append("+\(diff.additions) -\(diff.deletions)")
        } else if let metricText, !metricText.isEmpty {
            parts.append(metricText)
        }
        return parts.joined(separator: " ")
    }
}

enum ToolStepClassifier {
    static func describe(_ tool: ToolPieceData) -> ToolStepDescriptor {
        let rawName = tool.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerName = rawName.lowercased()
        let lowerKind = (tool.kind ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let dict = parseDict(tool.input)
        let parsedDiff = ToolDiffParser.parse(toolName: rawName, kind: tool.kind, input: tool.input, output: tool.output)

        // 1. Determine canonical kind (mirroring Web `inferLiveToolName` + `describeToolCall`)
        let isAgent = tool.childSessionId != nil || GrokChildReference.isLaunch(dict)
        let kind: ToolStepKind = isAgent ? .agent : classifyKind(
            rawName: rawName,
            lowerName: lowerName,
            lowerKind: lowerKind,
            dict: dict,
            diff: parsedDiff
        )

        // 2. Build verb, target, line range, and right-aligned metric
        switch kind {
        case .edit, .write:
            let path = parsedDiff?.shortPath
                ?? shortPath(extractPath(from: dict, fallbackTitle: rawName))
            let verb = (parsedDiff?.isNewFile == true || kind == .write) ? "新建" : "编辑"
            return ToolStepDescriptor(
                kind: kind,
                verb: verb,
                target: path,
                lineRangeBadge: nil,
                metricText: nil,
                diff: parsedDiff,
                extraLinesBadge: nil,
                isMonospaceTarget: true
            )

        case .read:
            let fullPath = extractPath(from: dict, fallbackTitle: rawName)
            let isImage = Self.imageMimeType(for: fullPath) != nil
            let path = isImage ? Self.imageFileName(for: fullPath) : shortPath(fullPath)
            let range = isImage ? nil : extractLineRange(from: dict)
            let linesCount = isImage ? nil : extractReadLineCount(from: tool.output, dict: dict)
            return ToolStepDescriptor(
                kind: .read,
                verb: "读取",
                target: path,
                lineRangeBadge: range,
                metricText: linesCount.map { "\($0) 行" },
                diff: nil,
                extraLinesBadge: nil,
                isMonospaceTarget: true,
                readImagePath: isImage ? fullPath : nil
            )

        case .command:
            let cmd = extractCommand(from: dict, fallbackTitle: rawName)
            if let description = extractCommandDescription(from: dict),
               description != cmd.trimmingCharacters(in: .whitespacesAndNewlines) {
                let singleLine = normalizedOneLine(description)
                return ToolStepDescriptor(
                    kind: .command,
                    verb: "命令",
                    target: compactOneLine(singleLine, limit: 68),
                    fullDescription: singleLine.isEmpty ? nil : singleLine,
                    lineRangeBadge: nil,
                    metricText: nil,
                    diff: nil,
                    extraLinesBadge: nil,
                    isMonospaceTarget: false
                )
            }
            let lines = cmd.replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let firstLine = compactOneLine(lines.first ?? cmd, limit: 68)
            let extra = lines.count > 1 ? "+\(lines.count - 1) 行" : nil
            return ToolStepDescriptor(
                kind: .command,
                verb: "命令",
                target: firstLine,
                lineRangeBadge: nil,
                metricText: nil,
                diff: nil,
                extraLinesBadge: extra,
                isMonospaceTarget: true
            )

        case .search:
            let pattern = firstString(dict, keys: ["pattern", "Query", "query", "regex", "text", "search_term"])
                ?? stripPrefix(rawName, prefixes: ["grep ", "search ", "search for "])
            let metric = extractSearchMetric(tool.output)
            return ToolStepDescriptor(
                kind: .search,
                verb: "搜索",
                target: compactOneLine(pattern, limit: 64),
                lineRangeBadge: nil,
                metricText: metric,
                diff: nil,
                extraLinesBadge: nil,
                isMonospaceTarget: true
            )

        case .glob:
            let pattern = firstString(dict, keys: ["pattern", "glob", "Pattern", "Path", "path"])
                ?? stripPrefix(rawName, prefixes: ["glob ", "find "])
            let metric = extractFileListMetric(tool.output)
            return ToolStepDescriptor(
                kind: .glob,
                verb: "查找",
                target: compactOneLine(pattern, limit: 64),
                lineRangeBadge: nil,
                metricText: metric,
                diff: nil,
                extraLinesBadge: nil,
                isMonospaceTarget: true
            )

        case .list:
            let dir = shortPath(firstString(dict, keys: ["path", "Path", "directory", "DirectoryPath", "dir"]) ?? "")
            let metric = extractFileListMetric(tool.output)
            return ToolStepDescriptor(
                kind: .list,
                verb: "列出",
                target: dir,
                lineRangeBadge: nil,
                metricText: metric,
                diff: nil,
                extraLinesBadge: nil,
                isMonospaceTarget: true
            )

        case .fetch:
            let urlStr = firstString(dict, keys: ["url", "Url", "URL", "uri"]) ?? ""
            return ToolStepDescriptor(
                kind: .fetch,
                verb: "抓取",
                target: compactOneLine(urlStr, limit: 64),
                lineRangeBadge: nil,
                metricText: nil,
                diff: nil,
                extraLinesBadge: nil,
                isMonospaceTarget: true
            )

        case .webSearch:
            let query = firstString(dict, keys: ["query", "Query", "q"]) ?? stripPrefix(rawName, prefixes: ["searching the web for:", "web search:"])
            return ToolStepDescriptor(
                kind: .webSearch,
                verb: "联网搜索",
                target: compactOneLine(query, limit: 64),
                lineRangeBadge: nil,
                metricText: nil,
                diff: nil,
                extraLinesBadge: nil,
                isMonospaceTarget: false
            )

        case .memory:
            let query = firstString(dict, keys: ["query", "topic", "key"]) ?? ""
            return ToolStepDescriptor(
                kind: .memory,
                verb: "回忆",
                target: compactOneLine(query, limit: 60),
                lineRangeBadge: nil,
                metricText: nil,
                diff: nil,
                extraLinesBadge: nil,
                isMonospaceTarget: false
            )

        case .agent:
            let desc = firstString(dict, keys: ["Role", "role", "description", "toolSummary", "agent_type", "subagent_type", "Prompt", "prompt", "task"]) ?? ""
            let singleLine = normalizedOneLine(desc)
            return ToolStepDescriptor(
                kind: .agent,
                verb: "子代理",
                target: compactOneLine(singleLine, limit: 60),
                fullDescription: singleLine.isEmpty ? nil : singleLine,
                lineRangeBadge: nil,
                metricText: nil,
                diff: nil,
                extraLinesBadge: nil,
                isMonospaceTarget: false
            )

        case .mcp, .generic:
            let cleanName = cleanToolName(rawName)
            let summary = firstString(dict, keys: [
                "toolSummary", "description", "Prompt", "prompt", "message", "Message",
                "query", "task", "name", "subject", "title", "Action", "action",
            ]) ?? ""
            let singleLine = normalizedOneLine(summary)
            return ToolStepDescriptor(
                kind: kind,
                verb: cleanName.isEmpty ? "工具" : cleanName,
                target: compactOneLine(singleLine, limit: 64),
                fullDescription: singleLine.isEmpty ? nil : singleLine,
                lineRangeBadge: nil,
                metricText: nil,
                diff: nil,
                extraLinesBadge: false ? nil : nil,
                isMonospaceTarget: false
            )
        }
    }

    private static func classifyKind(
        rawName: String,
        lowerName: String,
        lowerKind: String,
        dict: [String: Any]?,
        diff: ToolFileDiff?
    ) -> ToolStepKind {
        // Explicit diff/edit detection first
        if let diff {
            return diff.isNewFile ? .write : .edit
        }
        if lowerName == "write_file" || lowerName == "write" || lowerName == "write_to_file" || lowerName == "create_file" {
            return .write
        }
        if lowerName == "edit_file" || lowerName == "edit" || lowerName == "apply_patch" || lowerName == "str_replace"
            || lowerName == "replace_file_content" || lowerName == "multi_replace_file_content" || lowerName == "replace_in_file"
            || lowerName == "notebookedit" || lowerName == "multiedit" {
            return .edit
        }

        // Antigravity live stream uses `File /C:/...` for read_file (and edit if kind == "edit")
        if rawName.hasPrefix("File /") || rawName.hasPrefix("File \\") || lowerName.hasPrefix("read file") || lowerName.hasPrefix("read ") {
            if lowerKind == "edit" || lowerKind == "write" { return .edit }
            return .read
        }

        // Exact & suffix tool names
        if lowerName == "read_file" || lowerName == "read" || lowerName == "read_text_file"
            || lowerName == "view_file" || lowerName == "view"
            || lowerName == "view_image" || lowerName == "read_image"
            || lowerName == "inspect_image" || lowerName == "show_image" || lowerName == "open_image" {
            return .read
        }
        if lowerName == "run_command" || lowerName == "bash" || lowerName == "exec_command" || lowerName == "execute_command"
            || lowerName == "shell" || lowerName == "shell_command" || lowerName == "powershell" || lowerName == "run_terminal_command"
            || lowerName == "execute" {
            return .command
        }
        if lowerName == "grep" || lowerName == "grep_search" || lowerName == "search_files" || lowerName == "search_text" || lowerName == "searchtext" || lowerName == "ripgrep" {
            return .search
        }
        if lowerName == "glob" || lowerName == "find" || lowerName == "find_by_name" {
            return .glob
        }
        if lowerName == "ls" || lowerName == "list_dir" || lowerName == "list_files" {
            return .list
        }
        if lowerName == "webfetch" || lowerName == "web_fetch" || lowerName == "fetch" || lowerName == "read_url_content" || lowerName == "browser_action" {
            return .fetch
        }
        if lowerName == "websearch" || lowerName == "web_search" || lowerName == "search_web" || lowerName.hasPrefix("searching the web for:") || lowerName.hasPrefix("web search") {
            return .webSearch
        }
        if lowerName == "memory_recall" {
            return .memory
        }
        if lowerName == "agent" || lowerName == "invoke_subagent" || lowerName == "spawn_agent" || lowerName == "spawn_subagent"
            || lowerName.hasSuffix("delegate_to_agent") {
            return .agent
        }

        // Input-shape heuristics (critical for Antigravity live `run_command` where `title` IS the command!)
        if let dict {
            if hasNonEmpty(dict, keys: ["CommandLine", "command_line", "command", "cmd", "script"]) {
                return .command
            }
            if hasNonEmpty(dict, keys: ["Target", "Replacement", "Edits", "edits", "old_string", "new_string", "oldString", "newString", "TargetContent"]) {
                return .edit
            }
            if hasNonEmpty(dict, keys: ["url", "Url", "URL"]) {
                return .fetch
            }
            if hasNonEmpty(dict, keys: ["pattern", "Pattern"]) {
                return hasNonEmpty(dict, keys: ["glob"]) ? .glob : .search
            }
            if hasNonEmpty(dict, keys: ["glob"]) {
                return .glob
            }
            if hasNonEmpty(dict, keys: ["Path", "path", "file_path", "filePath", "TargetFile", "image_path", "imagePath", "local_path"]) {
                if hasNonEmpty(dict, keys: ["Content", "CodeContent", "content"]) { return .write }
                if lowerKind == "edit" { return .edit }
                return .read
            }
        }

        // ACP `kind` fallback
        switch lowerKind {
        case "read": return .read
        case "edit": return .edit
        case "execute": return .command
        case "search": return .search
        case "fetch": return .fetch
        default: break
        }

        if lowerName.hasPrefix("mcp_") || lowerName.hasPrefix("mcp__") {
            return .mcp
        }
        return .generic
    }

    static func exploreGroupSummary(_ tools: [ToolPieceData]) -> String {
        var reads = 0
        var searches = 0
        var listings = 0
        var fetches = 0
        var webSearches = 0
        var memories = 0
        for tool in tools {
            switch describe(tool).kind {
            case .read: reads += 1
            case .search, .glob: searches += 1
            case .list: listings += 1
            case .fetch: fetches += 1
            case .webSearch: webSearches += 1
            case .memory: memories += 1
            default: reads += 1
            }
        }
        var parts: [String] = []
        if reads > 0 { parts.append("\(reads) 个文件") }
        if searches > 0 { parts.append("\(searches) 次搜索") }
        if listings > 0 { parts.append("\(listings) 次列目录") }
        if fetches > 0 { parts.append("\(fetches) 个网页") }
        if webSearches > 0 { parts.append("\(webSearches) 次联网搜索") }
        if memories > 0 { parts.append("\(memories) 次记忆检索") }
        return parts.isEmpty ? "\(tools.count) 项" : parts.joined(separator: "，")
    }

    private static func parseDict(_ raw: String?) -> [String: Any]? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.hasPrefix("{"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func firstString(_ dict: [String: Any]?, keys: [String]) -> String? {
        guard let dict else { return nil }
        for k in keys {
            if let s = dict[k] as? String {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return t }
            }
        }
        return nil
    }

    private static func hasNonEmpty(_ dict: [String: Any], keys: [String]) -> Bool {
        for k in keys {
            if let v = dict[k] {
                if let s = v as? String, s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                if v is NSNull { continue }
                return true
            }
        }
        return false
    }

    private static let imageMimeByExtension: [String: String] = [
        "png": "image/png",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "webp": "image/webp",
        "gif": "image/gif",
        "svg": "image/svg+xml",
        "avif": "image/avif",
        "bmp": "image/bmp",
        "ico": "image/x-icon",
        "heic": "image/heic",
        "heif": "image/heif",
    ]

    /// 按文件后缀识别本地图片 MIME 类型，非图片返回 nil。
    static func imageMimeType(for rawPath: String) -> String? {
        let cleaned = normalizeFilePath(rawPath)
        guard !cleaned.isEmpty else { return nil }
        let noQuery = cleaned.split(separator: "?", maxSplits: 1).first.map(String.init) ?? cleaned
        let ext = (noQuery as NSString).pathExtension.lowercased()
        return imageMimeByExtension[ext]
    }

    /// 提取用于卡片标题展示的文件名。
    static func imageFileName(for rawPath: String) -> String {
        let normalized = normalizeFilePath(rawPath).replacingOccurrences(of: "\\", with: "/")
        let last = normalized.split(separator: "/").last.map(String.init) ?? normalized
        return last.isEmpty ? shortPath(rawPath) : last
    }

    /// 清理路径中的引号与 `file://` 协议前缀，保留原始分隔符语义供服务端读取。
    static func normalizeFilePath(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "'\"`"))
        if text.lowercased().hasPrefix("file://") {
            if let url = URL(string: text), url.isFileURL {
                text = url.path
            } else {
                text = String(text.dropFirst(7))
            }
            // Windows file:///C:/... 规范为 C:/...
            if text.hasPrefix("/"), text.count > 2 {
                let idx = text.index(text.startIndex, offsetBy: 2)
                if text[idx] == ":" {
                    text = String(text.dropFirst())
                }
            }
        }
        return text
    }

    private static func extractPath(from dict: [String: Any]?, fallbackTitle: String) -> String {
        if let p = firstString(dict, keys: [
            "Path", "path", "file_path", "filePath", "TargetFile", "target_file",
            "image_path", "imagePath", "local_path", "localPath", "file_uri", "uri",
            "notebook_path", "file", "filepath",
        ]) {
            return normalizeFilePath(p)
        }
        var t = fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["File /", "File \\", "Read file ", "Read ", "View image ", "View ", "Edit ", "Write "] {
            if t.hasPrefix(prefix) {
                t = String(t.dropFirst(prefix.count))
                break
            }
        }
        return normalizeFilePath(t)
    }

    private static func extractCommandDescription(from dict: [String: Any]?) -> String? {
        guard let dict else { return nil }
        let sources: [[String: Any]?] = [
            dict,
            dict["arguments"] as? [String: Any],
            dict["input"] as? [String: Any],
        ]
        for source in sources {
            if let summary = firstString(source, keys: ["description", "toolSummary"]) {
                return summary
            }
        }
        return nil
    }

    private static func extractCommand(from dict: [String: Any]?, fallbackTitle: String) -> String {
        let sources: [[String: Any]?] = [
            dict,
            dict?["arguments"] as? [String: Any],
            dict?["input"] as? [String: Any],
        ]
        for source in sources {
            if let cmd = firstString(source, keys: ["CommandLine", "command_line", "command", "cmd", "script"]) {
                return cmd
            }
        }
        let lower = fallbackTitle.lowercased()
        if lower == "run_command" || lower == "run_terminal_command" || lower == "bash" || lower == "exec_command" || lower == "shell" {
            return ""
        }
        return fallbackTitle
    }

    private static func extractLineRange(from dict: [String: Any]?) -> String? {
        guard let dict else { return nil }
        let start = intVal(dict["StartLine"]) ?? intVal(dict["start_line"]) ?? intVal(dict["offset"])
        let end = intVal(dict["EndLine"]) ?? intVal(dict["end_line"])
        let limit = intVal(dict["limit"])
        if let start, let end, end >= start {
            return "L\(start)–\(end)"
        }
        if let start, let limit, limit > 0 {
            return "L\(start)–\(start + limit - 1)"
        }
        if let start {
            return "L\(start)+"
        }
        return nil
    }

    private static func extractReadLineCount(from output: String?, dict: [String: Any]?) -> Int? {
        if let output, !output.isEmpty {
            // Antigravity format: "Showing lines 1-60 of 137" or raw lines
            if let regex = try? NSRegularExpression(pattern: #"Showing lines (\d+)-(\d+)"#),
               let m = regex.firstMatch(in: output, range: NSRange(output.startIndex..<output.endIndex, in: output)),
               let r1 = Range(m.range(at: 1), in: output),
               let r2 = Range(m.range(at: 2), in: output),
               let a = Int(output[r1]), let b = Int(output[r2]), b >= a {
                return b - a + 1
            }
            let lines = output.components(separatedBy: "\n").filter { !$0.isEmpty }
            if !lines.isEmpty { return lines.count }
        }
        if let dict,
           let s = intVal(dict["StartLine"]) ?? intVal(dict["start_line"]),
           let e = intVal(dict["EndLine"]) ?? intVal(dict["end_line"]),
           e >= s {
            return e - s + 1
        }
        return nil
    }

    private static func extractSearchMetric(_ output: String?) -> String? {
        guard let output else { return nil }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased().contains("no match") || trimmed.lowercased().contains("0 match") {
            return "无匹配"
        }
        let lines = trimmed.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return lines.isEmpty ? nil : "\(lines.count) 处"
    }

    private static func extractFileListMetric(_ output: String?) -> String? {
        guard let output else { return nil }
        let lines = output.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return lines.isEmpty ? nil : "\(lines.count) 个文件"
    }

    private static func intVal(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let d = raw as? Double { return Int(d) }
        if let s = raw as? String { return Int(s) }
        return nil
    }

    static func shortPath(_ raw: String) -> String {
        let norm = raw.replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !norm.isEmpty else { return "" }
        // Strip leading workspace prefixes like /C:/Users/<user>/<repo>/ or C:/Users/<user>/<repo>/
        var cleaned = norm
        if cleaned.hasPrefix("/") && cleaned.count > 2 && cleaned[cleaned.index(cleaned.startIndex, offsetBy: 2)] == ":" {
            cleaned = String(cleaned.dropFirst())
        }
        let comps = cleaned.split(separator: "/").map(String.init)
        if comps.count >= 4 && (comps[1].lowercased() == "users" || comps[0].lowercased() == "users" || comps[0].lowercased() == "home") {
            // Drop drive + Users + username + project root if >= 5 parts
            let dropIdx = comps[0].hasSuffix(":") ? 4 : 3
            if comps.count > dropIdx {
                let rel = comps.dropFirst(dropIdx).joined(separator: "/")
                return rel.count <= 46 ? rel : "…/" + comps.suffix(3).joined(separator: "/")
            }
        }
        if comps.count <= 3 { return cleaned }
        return "…/" + comps.suffix(3).joined(separator: "/")
    }

    private static func cleanToolName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip mcp__server__ or mcp_codeg-mcp_ prefixes
        if let range = name.range(of: #"^mcp__[^_]+__"#, options: .regularExpression) {
            name = String(name[range.upperBound...])
        } else if let range = name.range(of: #"^mcp_[^_]+_"#, options: .regularExpression) {
            name = String(name[range.upperBound...])
        } else if name.hasPrefix("default_api:") {
            name = String(name.dropFirst("default_api:".count))
        }
        return name
    }

    private static func stripPrefix(_ text: String, prefixes: [String]) -> String {
        let lower = text.lowercased()
        for p in prefixes {
            if lower.hasPrefix(p) {
                return String(text.dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text
    }

    private static func normalizedOneLine(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func compactOneLine(_ raw: String, limit: Int) -> String {
        let single = normalizedOneLine(raw)
        if single.count <= limit { return single }
        return String(single.prefix(max(1, limit - 1))) + "…"
    }
}

// MARK: - Web-Style Circular Rail Icon Badge

struct ActivityRailBadge: View {
    @Environment(\.codegPalette) private var palette
    let iconName: String
    var isRunning: Bool = false
    var isError: Bool = false
    var isCancelled: Bool = false

    var body: some View {
        ZStack {
            Circle()
                .fill(isError ? palette.destructive.opacity(0.14) : palette.surface)
                .frame(width: 22, height: 22)
            Circle()
                .stroke(
                    isError ? palette.destructive.opacity(0.55)
                        : (isRunning ? palette.accent.opacity(0.75) : palette.borderStrong),
                    lineWidth: isRunning ? 1.2 : 0.8
                )
                .frame(width: 22, height: 22)
            if isRunning {
                ProgressView()
                    .controlSize(.mini)
                    .tint(palette.accent)
                    .scaleEffect(0.68)
            } else {
                Image(systemName: iconName)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(
                        isError ? palette.destructive
                            : (isCancelled ? palette.textTertiary : palette.textSecondary)
                    )
            }
        }
        .frame(width: 22, height: 22)
    }
}

// MARK: - Single Detailed Tool Timeline Row (Edit / Read / Command / Search / Generic)

struct ActivityToolRow: View, Equatable {
    @Environment(\.codegPalette) private var palette
    let tool: ToolPieceData
    var compactNested: Bool = false
    var precomputedDescriptor: ToolStepDescriptor? = nil
    @Environment(\.liveDisclosures) private var disclosures
    @State private var localExpanded = false
    private var expanded: Bool {
        get { disclosures?.open.contains("tool-\(tool.id)") ?? localExpanded }
        nonmutating set {
            if let disclosures { disclosures.set("tool-\(tool.id)", expanded: newValue) }
            else { localExpanded = newValue }
        }
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tool == rhs.tool && lhs.compactNested == rhs.compactNested
    }

    private var descriptor: ToolStepDescriptor {
        precomputedDescriptor ?? ToolStepClassifier.describe(tool)
    }

    private var hasExpandableBody: Bool {
        if let diff = descriptor.diff, !diff.lines.isEmpty { return true }
        if descriptor.readImagePath != nil { return true }
        if let i = tool.input, !i.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if let o = tool.output, !o.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return false
    }

    private func toggleExpanded() {
        guard hasExpandableBody else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            expanded.toggle()
        }
    }

    var body: some View {
        let desc = descriptor
        VStack(alignment: .leading, spacing: 0) {
            if let scrollableDesc = desc.fullDescription, !scrollableDesc.isEmpty {
                // Keep the horizontal ScrollView outside a Button so sideways dragging pans the full description smoothly.
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        ActivityRailBadge(
                            iconName: desc.kind.iconName,
                            isRunning: !tool.isFinished,
                            isError: tool.isError || tool.status == "failed",
                            isCancelled: tool.isCancelled
                        )
                        Text(desc.verb)
                            .font(.system(size: compactNested ? 12.5 : 13, weight: .medium))
                            .foregroundStyle(palette.text)
                            .fixedSize(horizontal: true, vertical: false)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { toggleExpanded() }

                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(scrollableDesc)
                            .font(.system(size: compactNested ? 12 : 12.5))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .background(DisableScrollsToTop())
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { toggleExpanded() }

                    trailingBadgesAndStatus(desc: desc)
                        .contentShape(Rectangle())
                        .onTapGesture { toggleExpanded() }
                }
                .padding(.vertical, compactNested ? 4 : 5)
            } else {
                Button {
                    toggleExpanded()
                } label: {
                    HStack(spacing: 8) {
                        ActivityRailBadge(
                            iconName: desc.kind.iconName,
                            isRunning: !tool.isFinished,
                            isError: tool.isError || tool.status == "failed",
                            isCancelled: tool.isCancelled
                        )

                        Text(desc.verb)
                            .font(.system(size: compactNested ? 12.5 : 13, weight: .medium))
                            .foregroundStyle(palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .lineLimit(2)
                            .layoutPriority(1)

                        if !desc.target.isEmpty {
                            Text(desc.target)
                                .font(.system(size: compactNested ? 12 : 12.5, design: desc.isMonospaceTarget ? .monospaced : .default))
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                                .truncationMode(desc.isMonospaceTarget ? .middle : .tail)
                        }

                        if let range = desc.lineRangeBadge {
                            Text(range)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(palette.textTertiary)
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        if let extra = desc.extraLinesBadge {
                            Text(extra)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.textTertiary)
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        Spacer(minLength: 4)

                        trailingBadgesAndStatus(desc: desc)
                    }
                    .padding(.vertical, compactNested ? 4 : 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            GrokChildToolLink(tool: tool)

            if expanded {
                expandedBody(desc: desc)
                    .padding(.leading, 30)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
            }
        }
    }

    @ViewBuilder
    private func trailingBadgesAndStatus(desc: ToolStepDescriptor) -> some View {
        if tool.isError || tool.status == "failed" {
            Text("失败")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(palette.destructive)
                .fixedSize(horizontal: true, vertical: false)
        } else if tool.isCancelled {
            Text("已中断")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.textTertiary)
                .fixedSize(horizontal: true, vertical: false)
        } else if let diff = desc.diff, (diff.additions > 0 || diff.deletions > 0) {
            HStack(spacing: 4) {
                if diff.additions > 0 {
                    Text("+\(diff.additions)")
                        .foregroundStyle(palette.success)
                }
                if diff.deletions > 0 {
                    Text("-\(diff.deletions)")
                        .foregroundStyle(palette.destructive)
                }
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .fixedSize(horizontal: true, vertical: false)
        } else if let metric = desc.metricText {
            Text(metric)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(palette.textTertiary)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private func expandedBody(desc: ToolStepDescriptor) -> some View {
        if let diff = desc.diff, !diff.lines.isEmpty {
            InlineDiffCodeView(lines: diff.lines)
                .frame(maxHeight: 280)
                .background(palette.codeBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.5))
        } else if let imagePath = desc.readImagePath,
                  let mime = ToolStepClassifier.imageMimeType(for: imagePath) {
            ReadImageStepPreview(
                path: imagePath,
                mime: mime,
                rawInput: tool.input,
                rawOutput: tool.output
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let input = tool.input, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(desc.kind == .command ? "命令" : "输入")
                            .font(CodegTheme.micro.weight(.semibold))
                            .foregroundStyle(palette.textTertiary)
                        BoundedToolText(source: input)
                            .font(CodegTheme.code)
                            .foregroundStyle(palette.textSecondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let output = tool.output, !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("输出")
                            .font(CodegTheme.micro.weight(.semibold))
                            .foregroundStyle(palette.textTertiary)
                        BoundedToolText(source: output)
                            .font(CodegTheme.code)
                            .foregroundStyle(tool.isError ? palette.destructive : palette.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(10)
                .background(DisableScrollsToTop())
            }
            .frame(maxHeight: 240)
            .background(palette.codeBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.5))
        }
    }
}

// MARK: - Grouped Explore / Command Timeline Row ("查看 2 个文件" / "运行了 2 条命令")

struct ActivityToolGroupRow: View, Equatable {
    @Environment(\.codegPalette) private var palette
    enum GroupKind: Equatable {
        case explore
        case command
    }
    let groupKind: GroupKind
    let tools: [ToolPieceData]
    @Environment(\.liveDisclosures) private var disclosures
    @State private var localExpanded = false
    private var expanded: Bool {
        get { disclosures?.open.contains("group-\(tools.first?.id ?? "")") ?? localExpanded }
        nonmutating set {
            if let disclosures { disclosures.set("group-\(tools.first?.id ?? "")", expanded: newValue) }
            else { localExpanded = newValue }
        }
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.groupKind == rhs.groupKind && lhs.tools == rhs.tools
    }

    private var hasRunning: Bool { tools.contains { !$0.isFinished } }
    private var hasError: Bool { tools.contains { $0.isError || $0.status == "failed" } }
    private var allCancelled: Bool { !tools.isEmpty && tools.allSatisfy(\.isCancelled) }

    private var verbLabel: String {
        switch groupKind {
        case .explore: return hasRunning ? "正在查看" : "查看"
        case .command: return hasRunning ? "正在运行" : "运行了"
        }
    }

    private var summaryTarget: String {
        switch groupKind {
        case .explore: return ToolStepClassifier.exploreGroupSummary(tools)
        case .command: return "\(tools.count) 条命令"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    ActivityRailBadge(
                        iconName: groupKind == .explore ? "square.stack.3d.up" : "terminal",
                        isRunning: hasRunning,
                        isError: hasError,
                        isCancelled: allCancelled
                    )

                    Text(verbLabel)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.text)
                        .fixedSize(horizontal: true, vertical: false)

                    Text(summaryTarget)
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if hasError {
                        let failCount = tools.filter { $0.isError || $0.status == "failed" }.count
                        Text("\(failCount) 失败")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.destructive)
                    }

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(tools) { tool in
                        ActivityToolRow(tool: tool, compactNested: true)
                    }
                }
                .padding(.leading, 22)
                .padding(.top, 2)
                .padding(.bottom, 4)
            }
        }
    }
}

// MARK: - Inline Image Preview for Read/View Image Tool Steps (Matches Web `ReadImagePreview`)

/// 工具步骤中读取本地图片时使用的加载上下文（连接客户端 + 工作区根目录）。
struct ReadImageLoader {
    let client: CodegClient
    let workspaceRoot: String?
}

extension EnvironmentValues {
    @Entry var readImageLoader: ReadImageLoader? = nil
}

/// 内存级图片缓存，避免步骤折叠展开或列表复用时重复从服务端下载图片。
private final class ReadImageFileCache {
    final class Entry: NSObject {
        let data: Data
        let image: UIImage
        init(data: Data, image: UIImage) {
            self.data = data
            self.image = image
        }
    }

    static let shared = ReadImageFileCache()
    private let cache: NSCache<NSString, Entry> = {
        let c = NSCache<NSString, Entry>()
        c.countLimit = 48
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()

    func entry(for key: String) -> Entry? {
        cache.object(forKey: key as NSString)
    }

    func store(data: Data, image: UIImage, for key: String) {
        let entry = Entry(data: data, image: image)
        cache.setObject(entry, forKey: key as NSString, cost: data.count)
    }
}

/// 对齐网页端 `ReadImagePreview`：在模型读取图片的工具步骤中内联渲染图片卡片，支持点击进入全屏缩放画廊。
struct ReadImageStepPreview: View {
    @Environment(\.codegPalette) private var palette
    @Environment(\.readImageLoader) private var loader

    let path: String
    let mime: String
    let rawInput: String?
    let rawOutput: String?

    @State private var imageData: Data?
    @State private var image: UIImage?
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var showRawPayload = false

    private var fileName: String {
        ToolStepClassifier.imageFileName(for: path)
    }

    private var cacheKey: String {
        "\(loader?.workspaceRoot ?? "")|\(path)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(fileName)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if hasRawDetails {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showRawPayload.toggle()
                        }
                    } label: {
                        Text(showRawPayload ? "隐藏参数" : "原始参数")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(palette.surface.opacity(0.6))

            Divider().overlay(palette.border.opacity(0.7))

            VStack(alignment: .leading, spacing: 8) {
                if let image, let imageData {
                    let piece = ImagePieceData(
                        id: "read-image-\(path)",
                        data: nil,
                        rawData: imageData,
                        mimeType: mime,
                        uri: path
                    )
                    GalleryButton(items: [piece], fittedSize: image.size) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 280)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(palette.borderStrong.opacity(0.6), lineWidth: 0.5)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                } else if loading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在加载图片…")
                            .font(CodegTheme.caption)
                            .foregroundStyle(palette.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                } else if let errorMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.destructive)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(errorMessage)
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textSecondary)
                            Text(path)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.textTertiary)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                } else {
                    Text(path)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(palette.textSecondary)
                        .textSelection(.enabled)
                }

                if showRawPayload {
                    Divider().overlay(palette.border.opacity(0.5))
                    if let rawInput, !rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("输入")
                            .font(CodegTheme.micro.weight(.semibold))
                            .foregroundStyle(palette.textTertiary)
                        BoundedToolText(source: rawInput)
                            .font(CodegTheme.code)
                            .foregroundStyle(palette.textSecondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let rawOutput, !rawOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("输出")
                            .font(CodegTheme.micro.weight(.semibold))
                            .foregroundStyle(palette.textTertiary)
                        BoundedToolText(source: rawOutput)
                            .font(CodegTheme.code)
                            .foregroundStyle(palette.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(10)
        }
        .background(palette.codeBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(palette.border, lineWidth: 0.6)
        )
        .task(id: cacheKey) {
            await loadImage()
        }
    }

    private var hasRawDetails: Bool {
        if let rawInput, !rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if let rawOutput, !rawOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return false
    }

    private static func isHomeRelative(_ value: String) -> Bool {
        value == "~" || value.hasPrefix("~/") || value.hasPrefix("~\\")
    }

    private static func isAbsolute(_ value: String) -> Bool {
        if value.hasPrefix("/") || value.hasPrefix("\\\\") { return true }
        guard value.count >= 3 else { return false }
        let chars = Array(value.prefix(3))
        return chars[0].isLetter && chars[1] == ":" && (chars[2] == "\\" || chars[2] == "/")
    }

    @MainActor
    private func loadImage() async {
        let key = cacheKey
        if let cached = ReadImageFileCache.shared.entry(for: key) {
            imageData = cached.data
            image = cached.image
            errorMessage = nil
            loading = false
            return
        }
        guard let loader else {
            errorMessage = "当前视图不支持加载远程图片"
            return
        }
        loading = true
        errorMessage = nil
        defer { loading = false }

        do {
            let maxBytes = 12 * 1024 * 1024
            let b64: String
            if Self.isHomeRelative(path) {
                let home = try await loader.client.getHomeDirectory()
                let suffix = String(path.dropFirst(1))
                let trimmedHome = home.hasSuffix("/") || home.hasSuffix("\\") ? String(home.dropLast()) : home
                let resolved = trimmedHome + suffix
                b64 = try await loader.client.readFileBase64(path: resolved, maxBytes: maxBytes)
            } else if Self.isAbsolute(path) {
                b64 = try await loader.client.readFileBase64(path: path, maxBytes: maxBytes)
            } else if let root = loader.workspaceRoot, !root.isEmpty {
                b64 = try await loader.client.readWorkspaceFileBase64(rootPath: root, path: path, maxBytes: maxBytes)
            } else {
                errorMessage = "缺少工作区路径，无法读取相对图片路径"
                return
            }
            guard !Task.isCancelled else { return }
            guard let decoded = Data(base64Encoded: b64) else {
                errorMessage = "图片数据解码失败"
                return
            }
            guard let uiImage = UIImage(data: decoded) else {
                errorMessage = mime == "image/svg+xml" ? "SVG 矢量图暂不支持直接渲染预览" : "图片格式不受支持或文件已损坏"
                return
            }
            ReadImageFileCache.shared.store(data: decoded, image: uiImage, for: key)
            imageData = decoded
            image = uiImage
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = "图片加载失败：\(error.localizedDescription)"
        }
    }
}
