import SwiftUI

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

    static func parse(toolName: String, input: String?, output: String?) -> ToolFileDiff? {
        guard isFileEditTool(name: toolName) else { return nil }
        guard let rawInput = input?.trimmingCharacters(in: .whitespacesAndNewlines), !rawInput.isEmpty else {
            return parseUnifiedDiffFallback(path: nil, text: output)
        }
        guard let data = rawInput.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return parseUnifiedDiffFallback(path: nil, text: rawInput) ?? parseUnifiedDiffFallback(path: nil, text: output)
        }

        let path = firstString(dict, keys: ["Path", "path", "file_path", "TargetFile", "target_file", "file", "filepath"]) ?? "文件"

        // 1. Multi-edit arrays: `Edits` (`Target`/`Replacement`), `edits`, `ReplacementChunks` (`TargetContent`/`ReplacementContent`)
        if let edits = (dict["Edits"] as? [[String: Any]]) ?? (dict["edits"] as? [[String: Any]]) ?? (dict["ReplacementChunks"] as? [[String: Any]]), !edits.isEmpty {
            var allLines: [DiffLineItem] = []
            var adds = 0
            var dels = 0
            var seq = 0
            for (idx, item) in edits.enumerated() {
                let target = firstString(item, keys: ["Target", "TargetContent", "old_string", "oldText", "old_str"]) ?? ""
                let replacement = firstString(item, keys: ["Replacement", "ReplacementContent", "new_string", "newText", "new_str"]) ?? ""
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
        let oldStr = firstString(dict, keys: ["Target", "TargetContent", "old_string", "oldText", "old_str"])
        let newStr = firstString(dict, keys: ["Replacement", "ReplacementContent", "new_string", "newText", "new_str"])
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
            if case .toolResult(let id, let out, _) = b, let id, let out {
                resultsById[id] = out
            }
        }
        var order: [String] = []
        var byPath: [String: (adds: Int, dels: Int, isNew: Bool, lines: [DiffLineItem])] = [:]
        for b in blocks {
            guard case .toolUse(let id, let name, let input, _) = b else { continue }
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

enum ToolPlanParser {
    static func parseEntries(toolName: String, input: String?) -> [PlanEntry]? {
        let lower = toolName.lowercased()
        let isPlanTool = lower.contains("update_steps")
            || lower.contains("todowrite")
            || lower.contains("todo_write")
            || lower.contains("update_plan")
            || lower.contains("write_todos")
        guard isPlanTool,
              let raw = input?.trimmingCharacters(in: .whitespacesAndNewlines),
              let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let arr = (dict["steps"] as? [[String: Any]])
            ?? (dict["todos"] as? [[String: Any]])
            ?? (dict["entries"] as? [[String: Any]])
            ?? (dict["plan"] as? [[String: Any]])
        guard let arr, !arr.isEmpty else { return nil }
        let entries: [PlanEntry] = arr.compactMap { item in
            let title = (item["title"] as? String)
                ?? (item["content"] as? String)
                ?? (item["step"] as? String)
                ?? (item["text"] as? String)
                ?? ""
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let rawStatus = ((item["status"] as? String) ?? "pending").lowercased()
            let normalizedStatus: String
            switch rawStatus {
            case "done", "completed": normalizedStatus = "completed"
            case "in_progress", "running", "active": normalizedStatus = "in_progress"
            case "failed", "error": normalizedStatus = "failed"
            case "skipped", "cancelled": normalizedStatus = "skipped"
            default: normalizedStatus = "pending"
            }
            return PlanEntry(
                content: title,
                priority: item["priority"] as? String,
                status: normalizedStatus
            )
        }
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
