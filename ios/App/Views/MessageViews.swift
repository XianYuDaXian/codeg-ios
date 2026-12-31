import SwiftUI
import UIKit

struct ToolPieceData: Identifiable, Equatable {
    let id: String
    let name: String
    let kind: String?
    let status: String
    let input: String?
    let output: String?
    let isError: Bool
    let toolCallId: String?
    let childSessionId: String?

    init(
        id: String,
        name: String,
        kind: String? = nil,
        status: String,
        input: String?,
        output: String?,
        isError: Bool,
        toolCallId: String? = nil,
        childSessionId: String? = nil
    ) {
        self.toolCallId = toolCallId
        self.childSessionId = childSessionId
        self.id = id
        let question = QuestionPresentation.parse(name: name, input: input, output: output)
        self.name = question == nil ? name : "用户问答"
        self.kind = kind
        self.status = status
        self.input = question?.prompt ?? input
        self.output = question == nil ? output : question?.answer
        self.isError = isError
    }

    var summaryLine: String {
        guard let raw = input?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return ""
        }
        if let data = raw.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["description", "role", "toolSummary", "CommandLine", "command", "cmd", "Path", "path", "file_path", "TargetFile", "query", "pattern", "prompt", "task"] {
                if let val = dict[key] as? String, !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return Self.compact(val)
                }
            }
        }
        return Self.compact(raw)
    }

    var isCancelled: Bool {
        let lower = status.lowercased()
        return lower == "cancelled" || lower == "stopped"
    }

    var isFinished: Bool {
        let lower = status.lowercased()
        return lower == "completed" || lower == "failed" || lower == "cancelled" || lower == "stopped" || isError
    }

    private static func compact(_ raw: String) -> String {
        let single = raw.replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        if single.count <= 68 { return single }
        return String(single.prefix(65)) + "…"
    }
}

struct ImagePieceData: Identifiable, Equatable {
    let id: String
    let data: String?
    let rawData: Data?
    let mimeType: String?
    let uri: String?

    init(id: String, data: String? = nil, rawData: Data? = nil, mimeType: String? = nil, uri: String? = nil) {
        self.id = id
        self.data = data
        self.rawData = rawData
        self.mimeType = mimeType
        self.uri = uri
    }

    var caption: String {
        if let mimeType, !mimeType.isEmpty { return mimeType }
        if let uri, !uri.isEmpty { return uri }
        return "图片"
    }
}

struct TurnPiece: Identifiable {
    enum Body {
        case text(String)
        case thinking(String)
        case toolGroup([ToolPieceData])
        case image(data: String?, mimeType: String?, uri: String?)
        case imageGroup([ImagePieceData])
        case error(String)
        case plan([PlanEntry])
        case note(String)
        case question(QuestionPresentation)
    }

    let id: String
    let body: Body
}

func turnPieces(_ blocks: [ContentBlock], isHistorical: Bool = true) -> [TurnPiece] {
    var results: [String: (String?, Bool, String?)] = [:]
    for block in blocks {
        if case .toolResult(let id, let output, let isError, let childId) = block, let id, !id.isEmpty {
            results[id] = (output, isError, childId)
        }
    }
    var used = Set<String>()
    var plan = ToolPlanParser()
    let hasAuthoritativePlan = blocks.contains { block in
        if case .plan(let entries) = block, !entries.isEmpty { return true }
        return false
    }
    var rawPieces: [TurnPiece] = []
    var pendingTools: [ToolPieceData] = []
    var pendingImages: [ImagePieceData] = []

    func flushTools(_ anchorIndex: Int) {
        guard !pendingTools.isEmpty else { return }
        rawPieces.append(TurnPiece(id: "tools-\(anchorIndex)-\(pendingTools[0].id)", body: .toolGroup(pendingTools)))
        pendingTools.removeAll()
    }

    func flushImages(_ anchorIndex: Int) {
        guard !pendingImages.isEmpty else { return }
        if pendingImages.count == 1, let only = pendingImages.first {
            rawPieces.append(TurnPiece(id: only.id, body: .image(data: only.data, mimeType: only.mimeType, uri: only.uri)))
        } else {
            rawPieces.append(TurnPiece(id: "images-\(anchorIndex)-\(pendingImages[0].id)", body: .imageGroup(pendingImages)))
        }
        pendingImages.removeAll()
    }

    for (index, block) in blocks.enumerated() {
        switch block {
        case .toolUse(let id, let name, let input, let status, let childId):
            flushImages(index)
            let matchedOutput = id.flatMap { results[$0]?.0 }
            if hasAuthoritativePlan,
               ToolPlanParser.mayBePlanTool(toolName: name, input: input, output: matchedOutput) {
                if let id, !id.isEmpty { used.insert(id) }
                continue
            }
            if status != "failed", id.flatMap({ results[$0]?.1 }) != true, let planEntries = plan.apply(toolName: name, input: input, output: matchedOutput) {
                flushTools(index)
                if let id, !id.isEmpty { used.insert(id) }
                rawPieces.append(TurnPiece(id: "plan-tool-\(index)", body: .plan(planEntries)))
                continue
            }
            let matched = id.flatMap { results[$0] }
            if let id, !id.isEmpty { used.insert(id) }
            if let card = QuestionPresentation.parse(name: name, input: input, output: matched?.0) {
                flushTools(index)
                rawPieces.append(TurnPiece(id: "question-\(index)", body: .question(card)))
                continue
            }
            let isErr = matched?.1 ?? (status == "failed")
            let inferredStatus: String
            if let matched {
                inferredStatus = matched.1 ? "failed" : "completed"
            } else if let s = status?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                let lower = s.lowercased()
                if isHistorical && (lower == "in_progress" || lower == "pending" || lower == "running") {
                    inferredStatus = "cancelled"
                } else {
                    inferredStatus = s
                }
            } else {
                // Historical persisted tool_use in a completed turn defaults to completed rather than stuck clock.
                inferredStatus = "completed"
            }
            pendingTools.append(ToolPieceData(
                id: "tool-\(index)",
                name: name.isEmpty ? "工具" : name,
                status: inferredStatus,
                input: input,
                output: matched?.0,
                isError: isErr,
                toolCallId: id,
                childSessionId: childId ?? matched?.2
            ))
        case .toolResult(let id, let output, let isError, let childId):
            flushImages(index)
            let paired = id.map { used.contains($0) } ?? false
            if !paired {
                pendingTools.append(ToolPieceData(
                    id: "result-\(index)",
                    name: "工具结果",
                    status: isError ? "failed" : "completed",
                    input: nil,
                    output: output,
                    isError: isError,
                    toolCallId: id,
                    childSessionId: childId
                ))
            }
        case .text(let text):
            flushTools(index)
            flushImages(index)
            if !text.isEmpty {
                rawPieces.append(TurnPiece(id: "text-\(index)", body: .text(text)))
            }
        case .thinking(let text):
            flushTools(index)
            flushImages(index)
            if !text.isEmpty {
                rawPieces.append(TurnPiece(id: "think-\(index)", body: .thinking(text)))
            }
        case .image(let data, let mime, let uri):
            flushTools(index)
            pendingImages.append(ImagePieceData(id: "image-\(index)", data: data, rawData: nil, mimeType: mime, uri: uri))
        case .turnError(let message):
            flushTools(index)
            flushImages(index)
            rawPieces.append(TurnPiece(id: "err-\(index)", body: .error(message)))
        case .plan(let entries):
            flushTools(index)
            flushImages(index)
            rawPieces.append(TurnPiece(id: "plan-\(index)", body: .plan(entries)))
        case .other(let type):
            flushTools(index)
            flushImages(index)
            if !type.isEmpty {
                rawPieces.append(TurnPiece(id: "other-\(index)", body: .note(type)))
            }
        }
    }
    flushTools(blocks.count)
    flushImages(blocks.count)
    return rawPieces
}

/// Strips injected harness/context wrapper tags from user prompts when viewing cross-agent sessions
/// (e.g. `<image_files>...</image_files>`, `<system-reminder>...</system-reminder>`, Grok `<user_query>` interjection envelope).
/// 跨智能体或跨账号切换时从服务端交接消息中提取的结构化元信息。
struct HandoffMetadata: Equatable {
    let fromAgentHint: String?
    let carriedLabel: String
    let isAutoContinuation: Bool
}

/// 跨智能体切换分隔线展示参数（与网页端 `SegmentBoundaryPart` 看齐）。
struct SegmentSwitchBannerInfo: Equatable {
    let toAgentName: String
    let carriedLabel: String?
    let modelLabel: String?
}

/// 解析 v0.62 `<codeg-handoff ... version="...">...</codeg-handoff>` 交接包（对齐 `src/lib/handoff-text.ts`）。
struct HandoffBundle: Equatable {
    let owner: String?
    let notes: String?
    let task: String?

    var summaryText: String {
        [owner, task, notes]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
    }
}

enum HandoffBundleParser {
    private static let openRegex = try? NSRegularExpression(
        pattern: #"^\s*<codeg-handoff [a-z]+="[^"\n]*" version="\d+">\n"#
    )
    private static let closeTag = "</codeg-handoff>"
    private static let headingRegex = try? NSRegularExpression(
        pattern: #"(?m)^## (.+)\n(?=(?:- )?\[handoff v\d+ · )"#
    )

    private enum SectionKind {
        case owner, context, notes, contract, external
    }

    private static let sectionMap: [String: SectionKind] = [
        "Owner's words": .owner,
        "Context (assistant replies, not requirements)": .context,
        "Notes (understanding or suggestions)": .notes,
        "Task contract (codeg)": .contract,
        "External data": .external,
    ]

    private static let labelRegexes: [SectionKind: NSRegularExpression] = {
        let patterns: [SectionKind: String] = [
            .owner: #"(?m)^\[handoff v\d+ · .+ · owner · .+\](?: \(primary\))?$"#,
            .context: #"(?m)^\[handoff v\d+ · .+$"#,
            .notes: #"(?m)^- \[handoff v\d+ · [^\]\n]+\] from .+?: "#,
            .contract: #"(?m)^\[handoff v\d+ · .+\]$"#,
            .external: #"(?m)^\[handoff v\d+ · .+\]$"#,
        ]
        var result: [SectionKind: NSRegularExpression] = [:]
        for (k, p) in patterns {
            if let r = try? NSRegularExpression(pattern: p) { result[k] = r }
        }
        return result
    }()

    static func isHandoffText(_ text: String) -> Bool {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard normalized.contains(closeTag), let openRegex else { return false }
        let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        return openRegex.firstMatch(in: normalized, options: [], range: range) != nil
    }

    static func parse(_ raw: String) -> HandoffBundle? {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        guard isHandoffText(text),
              let closeRange = text.range(of: closeTag, options: .backwards),
              let headingRegex else {
            return nil
        }
        let bundle = String(text[..<closeRange.lowerBound])
        let nsBundle = bundle as NSString
        let fullRange = NSRange(location: 0, length: nsBundle.length)
        let matches = headingRegex.matches(in: bundle, options: [], range: fullRange)

        struct HeadingHit {
            let kind: SectionKind
            let start: Int
            let bodyStart: Int
        }
        var hits: [HeadingHit] = []
        for m in matches {
            guard m.numberOfRanges >= 2 else { continue }
            let title = nsBundle.substring(with: m.range(at: 1))
            guard let kind = sectionMap[title] else { continue }
            hits.append(HeadingHit(
                kind: kind,
                start: m.range.location,
                bodyStart: m.range.location + m.range.length
            ))
        }

        func words(for target: SectionKind) -> String? {
            guard let labelRegex = labelRegexes[target] else { return nil }
            var found: [String] = []
            for (i, hit) in hits.enumerated() where hit.kind == target {
                let end = i + 1 < hits.count ? hits[i + 1].start : nsBundle.length
                guard end > hit.bodyStart else { continue }
                let body = nsBundle.substring(with: NSRange(location: hit.bodyStart, length: end - hit.bodyStart))
                let nsBody = body as NSString
                let labelMatches = labelRegex.matches(in: body, options: [], range: NSRange(location: 0, length: nsBody.length))
                var cursor = 0
                for lm in labelMatches {
                    if lm.range.location > cursor {
                        let piece = nsBody.substring(with: NSRange(location: cursor, length: lm.range.location - cursor))
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !piece.isEmpty { found.append(piece) }
                    }
                    cursor = lm.range.location + lm.range.length
                }
                if cursor < nsBody.length {
                    let tail = nsBody.substring(with: NSRange(location: cursor, length: nsBody.length - cursor))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !tail.isEmpty { found.append(tail) }
                }
            }
            return found.isEmpty ? nil : found.joined(separator: "\n\n")
        }

        let owner = words(for: .owner)
        let notes = words(for: .notes)
        let task = owner != nil ? nil : (words(for: .contract) ?? words(for: .external))
        guard owner != nil || notes != nil || task != nil else { return nil }
        return HandoffBundle(owner: owner, notes: notes, task: task)
    }
}

/// 展示 `<codeg-handoff>` 交接包的折叠卡片（对齐网页端 `HandoffTextCard`）。
struct HandoffTextCardView: View {
    @Environment(\.codegPalette) private var palette
    let bundle: HandoffBundle
    let rawText: String
    @State private var showFull = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Text("工作交接")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.text)
                }
                Spacer()
                Button {
                    showFull.toggle()
                } label: {
                    Text(showFull ? "收起全文" : "查看全文")
                        .font(CodegTheme.caption.weight(.medium))
                        .foregroundStyle(palette.textSecondary)
                }
                .buttonStyle(.plain)
            }

            if showFull {
                Text(rawText)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(palette.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if let task = bundle.task, !task.isEmpty {
                    Text(task)
                        .font(.system(size: 14))
                        .foregroundStyle(palette.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let owner = bundle.owner, !owner.isEmpty {
                    labeledRow(title: "用户原话", content: owner)
                }
                if let notes = bundle.notes, !notes.isEmpty {
                    labeledRow(title: "备注", content: notes)
                }
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .frame(maxWidth: 340, alignment: .leading)
        .background(palette.userBubble, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(palette.border, lineWidth: 0.6)
        )
    }

    private func labeledRow(title: String, content: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(CodegTheme.micro.weight(.semibold))
                .foregroundStyle(palette.textTertiary)
            Text(content)
                .font(.system(size: 14))
                .foregroundStyle(palette.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 2)
    }
}

enum UserMessageSanitizer {
    private static let interjectionPrefix = "The user sent a message while you were working:\n<user_query>\n"
    private static let interjectionSuffix = "\n</user_query>\nIf the user is asking for a response, address the user first. After replying, complete any unfinished tasks from previous turns."

    /// 与后端 `moves::handoff` / 前端 `relay-messages.ts` 保持一致的交接标记。
    private static let handoffStart = "This conversation continues from an earlier session ("
    private static let handoffEnd = "[end of the earlier conversation]"
    private static let continuationMessage =
        "The service this conversation was running on can't be used right now, so the conversation now continues on another one. Continue the task from where it stopped. Do not repeat work that is already finished. Keep using the same models as before where they are available, including for subagents."
    private static let resetMessage =
        "The service can be used again. Continue from where you stopped. Do not repeat work that is already finished."
    private static let restartPrefixes = [
        "Codeg was restarted, and your last turn was cut off.",
        "Codeg was restarted, and background work of this conversation ended with it.",
    ]

    private static let stripRegexes: [NSRegularExpression] = [
        "<image_files\\b[^>]*>[\\s\\S]*?</image_files>",
        "<system-reminder\\b[^>]*>[\\s\\S]*?</system-reminder>",
        "<CONTEXT_SUMMARY\\b[^>]*>[\\s\\S]*?</CONTEXT_SUMMARY>",
        "<SYSTEM_MESSAGE\\b[^>]*>[\\s\\S]*?</SYSTEM_MESSAGE>",
        "<ADDITIONAL_METADATA\\b[^>]*>[\\s\\S]*?</ADDITIONAL_METADATA>",
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private static let unwrapRegexes: [NSRegularExpression] = [
        "The user sent a message while you were working:\\s*<user_query>\\s*([\\s\\S]*?)\\s*</user_query>\\s*If the user is asking for a response[^\\n]*",
        "<user_query>\\s*([\\s\\S]*?)\\s*</user_query>",
        "<USER_REQUEST>\\s*([\\s\\S]*?)\\s*</USER_REQUEST>",
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private static func isSystemContinuation(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == continuationMessage || trimmed == resetMessage { return true }
        return restartPrefixes.contains { trimmed.hasPrefix($0) }
    }

    /// 剥离跨智能体交接上下文与系统续接指令，并返回提取出的交接元信息。
    static func inspectAndClean(_ raw: String) -> (text: String, handoff: HandoffMetadata?) {
        var working = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var handoffMeta: HandoffMetadata?

        let leadTrimmed = working.drop(while: \.isWhitespace)
        if leadTrimmed.hasPrefix(handoffStart) {
            let leadString = String(leadTrimmed)
            // 从交接头部提取上一段智能体名称与携带方式。
            let headerPrefix = String(leadString.prefix(420))
            var fromHint: String?
            if let openParen = headerPrefix.firstIndex(of: "("),
               let closeParen = headerPrefix[openParen...].firstIndex(of: ")") {
                let inside = String(headerPrefix[headerPrefix.index(after: openParen)..<closeParen])
                if let colon = inside.range(of: ": ") {
                    let parsed = String(inside[colon.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !parsed.isEmpty { fromHint = parsed }
                }
            }
            let carried = headerPrefix.contains("What happened since your last message here")
                ? "带上次之后的内容"
                : "只带最近内容"

            if let endRange = leadString.range(of: handoffEnd, options: .backwards) {
                working = String(leadString[endRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                // 若该块是独立的交接记录且不含结束标记（例如历史截断），视为纯交接块整段隐藏。
                working = ""
            }
            let autoCont = isSystemContinuation(working)
            if autoCont { working = "" }
            handoffMeta = HandoffMetadata(fromAgentHint: fromHint, carriedLabel: carried, isAutoContinuation: autoCont)
        } else if isSystemContinuation(working) {
            return ("", HandoffMetadata(fromAgentHint: nil, carriedLabel: "自动续接", isAutoContinuation: true))
        }

        if working.isEmpty {
            return ("", handoffMeta)
        }

        // v0.62 `<codeg-handoff>` 交接包提取可读摘要（供消息导航与预览展示）。
        if let bundle = HandoffBundleParser.parse(working) {
            return (bundle.summaryText, handoffMeta)
        }

        // 无 XML 包装标签时走快速路径。
        if !working.contains("<") {
            return (working.trimmingCharacters(in: .whitespacesAndNewlines), handoffMeta)
        }

        var text = working
        for regex in stripRegexes {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(interjectionPrefix) && trimmed.hasSuffix(interjectionSuffix) {
            let start = trimmed.index(trimmed.startIndex, offsetBy: interjectionPrefix.count)
            let end = trimmed.index(trimmed.endIndex, offsetBy: -interjectionSuffix.count)
            text = String(trimmed[start..<end])
        } else if trimmed.contains("<") {
            for regex in unwrapRegexes {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "$1")
            }
        }
        let finalCleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isSystemContinuation(finalCleaned) {
            return ("", handoffMeta ?? HandoffMetadata(fromAgentHint: nil, carriedLabel: "自动续接", isAutoContinuation: true))
        }
        return (finalCleaned, handoffMeta)
    }

    static func clean(_ raw: String) -> String {
        inspectAndClean(raw).text
    }

    /// Cleans user text while shifting UTF-16 `KsRewriteSpan` offsets when only leading/trailing
    /// whitespace is trimmed, or re-anchoring spans safely when wrapper tags are stripped.
    static func cleanWithSpans(_ raw: String, spans: [KsRewriteSpan]?) -> (text: String, spans: [KsRewriteSpan]) {
        guard let spans, !spans.isEmpty else {
            return (clean(raw), [])
        }
        if !raw.contains("<") && !raw.drop(while: \.isWhitespace).hasPrefix(handoffStart) && !isSystemContinuation(raw) {
            let leadingCount = raw.prefix(while: \.isWhitespace).utf16.count
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanedLen = cleaned.utf16.count
            let shifted: [KsRewriteSpan] = spans.compactMap { span in
                let start = span.start - leadingCount
                let end = span.end - leadingCount
                guard start >= 0, end <= cleanedLen, start < end else { return nil }
                return KsRewriteSpan(start: start, end: end, replacement: span.replacement, original: span.original)
            }
            return (cleaned, shifted)
        }
        let cleaned = clean(raw)
        let cleanedLen = cleaned.utf16.count
        if cleaned == raw {
            let valid = spans.filter { $0.start >= 0 && $0.end <= cleanedLen && $0.start < $0.end }
            return (cleaned, valid)
        }
        // Fallback when wrapper tags were stripped: relocate spans in order by `original` if available.
        let ns = cleaned as NSString
        var cursor = 0
        var relocated: [KsRewriteSpan] = []
        for span in spans {
            if let orig = span.original, !orig.isEmpty, cursor < cleanedLen {
                let found = ns.range(of: orig, options: [], range: NSRange(location: cursor, length: cleanedLen - cursor))
                if found.location != NSNotFound && found.length > 0 {
                    relocated.append(KsRewriteSpan(
                        start: found.location,
                        end: found.location + found.length,
                        replacement: span.replacement,
                        original: orig
                    ))
                    cursor = found.location + found.length
                    continue
                }
            }
            if span.start >= cursor && span.end <= cleanedLen && span.start < span.end {
                relocated.append(span)
                cursor = span.end
            }
        }
        return (cleaned, relocated)
    }
}

func assistantPlainText(_ blocks: [ContentBlock]) -> String {
    blocks.compactMap { block in
        if case .text(let text) = block, !text.isEmpty { return text }
        return nil
    }.joined(separator: "\n")
}

struct TurnStepSegment {
    let steps: [TurnPiece]
    let finalOutputs: [TurnPiece]
}

struct PreparedAssistant {
    let blocks: [ContentBlock]
    let sections: [CompactionSection]
    let sectionSegments: [[TurnStepSegment]]
    let groups: [(steps: [TurnPiece], finalOutputs: [TurnPiece])]
    let changedFiles: [ToolFileDiff]
    let plain: String

    init(_ blocks: [ContentBlock]) {
        self.blocks = blocks
        sections = CompactionSection.split(blocks)
        let segmented = sections.map { TurnView.splitTurnSegments(turnPieces($0.blocks)) }
        sectionSegments = segmented
        groups = segmented.flatMap { $0.map { ($0.steps, $0.finalOutputs) } }
        changedFiles = ToolDiffParser.aggregateTurnDiffs(from: blocks)
        plain = assistantPlainText(blocks)
    }

    // Nonisolated async work runs on the generic executor, outside SwiftUI layout.
    static func load(_ blocks: [ContentBlock]) async -> Self { Self(blocks) }
}

struct TurnView: View {
    @Environment(\.executionPreview) private var executionPreview
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.messageActions) private var messageActions
    let turn: MessageTurn
    var previousUserTurnId: String? = nil
    var previousUserText: String? = nil
    var canonicalCheckText: String? = nil
    var messageChecks: [MessageCheckView] = []
    /// 跨智能体切换横幅（由历史分段或交接上下文触发，与网页端分隔线样式一致）。
    var switchedAgentBanner: SegmentSwitchBannerInfo? = nil
    /// 搜索或导航跳转落地后的瞬态整行高亮。
    var isJumpHighlighted: Bool = false
    /// 搜索跳转后在目标消息正文内保持高亮的关键词查询串。
    var highlightQuery: String? = nil
    @State private var copied = false
    @State private var shareItem: ShareTextItem?
    @State private var showModelPopover = false
    @State private var showUsagePopover = false
    @State private var prepared: PreparedAssistant?

    var body: some View {
        VStack(alignment: role == "user" ? .trailing : .leading, spacing: CodegTheme.s8) {
            if isJumpHighlighted, let q = highlightQuery, !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "sparkle.magnifyingglass")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("已定位「\(q.trimmingCharacters(in: .whitespacesAndNewlines))」")
                        .font(CodegTheme.micro.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.orange.opacity(0.14), in: Capsule())
                .transition(.opacity)
            }
            if role == "user" {
                userBody
            } else if role == "system" {
                systemBody
            } else if turn.blocks.count > 16 || turn.blocks.contains(where: { if case .toolUse = $0 { return true }; return false }) {
                Group {
                    if let prepared {
                        assistantBody(prepared)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .task(id: turn.blocks) {
                    if let prepared, prepared.blocks == turn.blocks { return }
                    let start = ProcessInfo.processInfo.systemUptime
                    let result = await PreparedAssistant.load(turn.blocks)
                    let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                    ClientLog.shared.record("history", "prepared blocks=\(turn.blocks.count) sections=\(result.sections.count) outputs=\(result.groups.reduce(0) { $0 + $1.finalOutputs.count }) ms=\(elapsed) cancelled=\(Task.isCancelled)")
                    if !Task.isCancelled { prepared = result }
                }
            } else {
                assistantBody(PreparedAssistant(turn.blocks))
            }
        }
        .padding(.horizontal, isJumpHighlighted ? 8 : 0)
        .padding(.vertical, isJumpHighlighted ? 6 : 0)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isJumpHighlighted ? Color.orange.opacity(palette.appearance == .paper ? 0.11 : 0.16) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isJumpHighlighted ? Color.orange.opacity(0.55) : Color.clear, lineWidth: 1)
        )
        .animation(.easeOut(duration: 0.45), value: isJumpHighlighted)
        .frame(maxWidth: .infinity, alignment: role == "user" ? .trailing : .leading)
        .onChange(of: copied) { _, isCopied in
            guard isCopied else { return }
            Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                copied = false
            }
        }
        .sheet(item: $shareItem) { item in
            ShareActivitySheet(text: item.text)
        }
    }

    private var role: String { turn.role }

    /// 提取当前用户消息块中的交接上下文信息（用于补全分隔线上的携带方式文案）。
    private var detectedHandoff: HandoffMetadata? {
        for block in turn.blocks {
            if case .text(let text) = block,
               let meta = UserMessageSanitizer.inspectAndClean(text).handoff {
                return meta
            }
        }
        return nil
    }

    @ViewBuilder
    private var userBody: some View {
        let pieces = turnPieces(turn.blocks)
        let textSpanMap = Self.keysmithSpansByPieceId(blocks: turn.blocks, allSpans: turn.keysmithSpans)
        let handoff = detectedHandoff

        if let banner = switchedAgentBanner {
            SegmentBoundaryDivider(
                toAgentName: banner.toAgentName,
                carriedLabel: banner.carriedLabel ?? handoff?.carriedLabel,
                modelLabel: banner.modelLabel
            )
        } else if let handoff {
            SegmentBoundaryDivider(
                toAgentName: nil,
                carriedLabel: handoff.carriedLabel,
                modelLabel: nil
            )
        }

        if pieces.isEmpty, let fallback = joinedText, !fallback.isEmpty {
            if let bundle = HandoffBundleParser.parse(fallback) {
                HandoffTextCardView(bundle: bundle, rawText: fallback)
            } else {
                let resolved = UserMessageSanitizer.cleanWithSpans(fallback, spans: turn.keysmithSpans?.first)
                if !resolved.text.isEmpty {
                    UserBubble(text: resolved.text, rewriteSpans: resolved.spans, highlightQuery: highlightQuery)
                }
            }
        }
        ForEach(pieces) { piece in
            switch piece.body {
            case .text(let text):
                if let bundle = HandoffBundleParser.parse(text) {
                    HandoffTextCardView(bundle: bundle, rawText: text)
                } else {
                    let resolved = UserMessageSanitizer.cleanWithSpans(text, spans: textSpanMap[piece.id])
                    if !resolved.text.isEmpty {
                        UserBubble(text: resolved.text, rewriteSpans: resolved.spans, highlightQuery: highlightQuery)
                    }
                }
            case .image(let data, let mime, let uri):
                BlockImage(data: data, mimeType: mime, uri: uri)
            case .imageGroup(let items):
                PhotoStackView(items: items, alignment: .trailing)
            default:
                pieceView(piece)
            }
        }
    }

    /// Maps 2D `keysmith_spans` (indexed by `.text` block ordinal, mirroring Web `content-parts-renderer.tsx:419`)
    /// onto `TurnPiece.id` (`"text-\(blockIndex)"`).
    static func keysmithSpansByPieceId(
        blocks: [ContentBlock],
        allSpans: [[KsRewriteSpan]]?
    ) -> [String: [KsRewriteSpan]] {
        guard let allSpans, !allSpans.isEmpty else { return [:] }
        var map: [String: [KsRewriteSpan]] = [:]
        var textIndex = 0
        for (blockIndex, block) in blocks.enumerated() {
            if case .text = block {
                if textIndex < allSpans.count, !allSpans[textIndex].isEmpty {
                    map["text-\(blockIndex)"] = allSpans[textIndex]
                }
                textIndex += 1
            }
        }
        return map
    }

    private func assistantBody(_ content: PreparedAssistant) -> some View {
        let sections = content.sections
        let hasContent = sections.contains { !$0.blocks.isEmpty }
        let totalStepGroups = content.groups.reduce(0) { $0 + ($1.steps.isEmpty ? 0 : 1) }
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                let segments = content.sectionSegments[index]
                ForEach(Array(segments.enumerated()), id: \.offset) { segIndex, segment in
                    if !segment.steps.isEmpty {
                        TurnStepsCollapseGroup(
                            steps: segment.steps,
                            turnId: turn.id,
                            groupId: segments.count == 1
                                ? "\(turn.id)-steps-\(section.id)"
                                : "\(turn.id)-steps-\(section.id)-\(segIndex)",
                            isLive: false,
                            latestActionText: Self.latestActionSummary(from: segment.steps, isLive: false),
                            durationMs: totalStepGroups == 1 ? turn.durationMs : nil
                        )
                    }
                    ForEach(segment.finalOutputs) { piece in pieceView(piece) }
                }
                if let status = section.status { CompactionDivider(status: status) }
            }
            let changedFiles = content.changedFiles
            if !executionPreview && !changedFiles.isEmpty {
                TurnChangedFilesCard(files: changedFiles)
            }
            if !messageChecks.isEmpty {
                MessageCheckMarksStrip(checks: messageChecks) { check in
                    messageActions.onOpenCheckDetail?(check, checkTargetText, previousUserText)
                }
            }
            if !executionPreview && hasContent && (!plain.isEmpty || messageActions.onForkTurn != nil || messageActions.onRewindTurn != nil || turn.usage?.hasCounts == true || turn.model != nil || completedTimeLabel != nil) {
                assistantFooterRow(showDurationInFooter: totalStepGroups != 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            if !plain.isEmpty {
                messageContextMenuItems(for: plain, turnId: turn.id)
            }
        }
    }

    private var completedTimeLabel: String? {
        guard let raw = turn.completedAt ?? turn.timestamp,
              let date = ChineseTime.parseDate(raw) else { return nil }
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df.string(from: date)
    }

    private func assistantFooterRow(showDurationInFooter: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                if !plain.isEmpty {
                    Button {
                        UIPasteboard.general.string = plain
                        copied = true
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 12.5))
                            Text(copied ? "已复制" : "复制")
                        }
                        .font(CodegTheme.caption)
                        .foregroundStyle(copied ? palette.success : palette.textTertiary)
                        .padding(.horizontal, 7)
                        .frame(minHeight: 30)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(CodegButtonStyle())

                    if let onSelectText = messageActions.onSelectText {
                        Button {
                            onSelectText(plain)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "text.cursor")
                                    .font(.system(size: 12))
                                Text("选词")
                            }
                            .font(CodegTheme.caption)
                            .foregroundStyle(palette.textTertiary)
                            .padding(.horizontal, 7)
                            .frame(minHeight: 30)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(CodegButtonStyle())
                    }

                    if let onQuote = messageActions.onQuote {
                        Button {
                            onQuote(plain)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "text.quote")
                                    .font(.system(size: 12))
                                Text("引用")
                            }
                            .font(CodegTheme.caption)
                            .foregroundStyle(palette.textTertiary)
                            .padding(.horizontal, 7)
                            .frame(minHeight: 30)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(CodegButtonStyle())
                    }

                    TurnSpeakButton(
                        turnId: turn.id,
                        text: plain,
                        voiceUI: model.voiceUI
                    )

                    if let onCheckMessage = messageActions.onCheckMessage {
                        let wholeCheck = messageChecks.first { $0.quoteFp.isEmpty }
                        Button {
                            if let wholeCheck, let onOpen = messageActions.onOpenCheckDetail {
                                onOpen(wholeCheck, checkTargetText, previousUserText)
                            } else {
                                onCheckMessage(checkTargetText, previousUserText, nil)
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: wholeCheck != nil ? "checkmark.shield.fill" : "checkmark.shield")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(wholeCheck != nil ? "已核查" : "核查")
                            }
                            .font(CodegTheme.caption)
                            .foregroundStyle(wholeCheck != nil ? palette.accent : palette.textTertiary)
                            .padding(.horizontal, 7)
                            .frame(minHeight: 30)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(CodegButtonStyle())
                        .disabled(messageActions.isCheckingBusy && wholeCheck == nil)
                        .accessibilityLabel("让助手核查")
                    }
                }

                if let onRewindTurn = messageActions.onRewindTurn {
                    Button {
                        onRewindTurn(turn.actionTurnId)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 12.5, weight: .medium))
                            Text("回溯")
                        }
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textTertiary)
                        .padding(.horizontal, 7)
                        .frame(minHeight: 30)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(CodegButtonStyle())
                    .accessibilityLabel("从此处回溯")
                }

                if let onForkTurn = messageActions.onForkTurn {
                    Button {
                        guard !messageActions.isForkBusy else { return }
                        onForkTurn(turn.actionTurnId)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.system(size: 12.5, weight: .medium))
                            Text("分叉")
                        }
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textTertiary)
                        .opacity(messageActions.isForkBusy ? 0.38 : 1)
                        .padding(.horizontal, 7)
                        .frame(minHeight: 30)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(CodegButtonStyle())
                    .accessibilityLabel("从此处分叉")
                }

                if let modelName = turn.model, !modelName.isEmpty {
                    Button {
                        showModelPopover = true
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "cpu")
                                .font(.system(size: 12.5, weight: .medium))
                            Text("模型")
                        }
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textTertiary)
                        .padding(.horizontal, 7)
                        .frame(minHeight: 30)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(CodegButtonStyle())
                    .accessibilityLabel("模型信息")
                    .popover(isPresented: $showModelPopover) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("生成模型")
                                .font(CodegTheme.micro)
                                .foregroundStyle(palette.textTertiary)
                            Text(modelName)
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                        }
                        .padding(12)
                        .presentationCompactAdaptation(.popover)
                    }
                }

                if let usage = turn.usage, usage.hasCounts {
                    Button {
                        showUsagePopover = true
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chart.bar")
                                .font(.system(size: 12.5, weight: .medium))
                            Text("用量")
                        }
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textTertiary)
                        .padding(.horizontal, 7)
                        .frame(minHeight: 30)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(CodegButtonStyle())
                    .accessibilityLabel("Token 用量")
                    .popover(isPresented: $showUsagePopover) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Token 用量")
                                .font(CodegTheme.micro.weight(.semibold))
                                .foregroundStyle(palette.textTertiary)
                            usageRow("输入", usage.inputTokens)
                            if usage.outputTokens > 0 {
                                usageRow("输出", usage.outputTokens)
                            }
                            if usage.cacheReadInputTokens > 0 {
                                usageRow("缓存读取", usage.cacheReadInputTokens)
                            }
                            if usage.cacheCreationInputTokens > 0 {
                                usageRow("缓存写入", usage.cacheCreationInputTokens)
                            }
                        }
                        .padding(12)
                        .frame(minWidth: 160)
                        .presentationCompactAdaptation(.popover)
                    }
                }

                if let prevId = previousUserTurnId, let onJump = messageActions.onJumpToTurn {
                    Button {
                        onJump(prevId)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.up.to.line")
                                .font(.system(size: 12.5, weight: .medium))
                            Text("上一条")
                        }
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textTertiary)
                        .padding(.horizontal, 7)
                        .frame(minHeight: 30)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(CodegButtonStyle())
                    .accessibilityLabel("跳转到上一条用户消息")
                }

                if showDurationInFooter, let dur = turn.durationMs, dur > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "timer")
                            .font(.system(size: 10.5))
                        Text(CodegDurationFormatter.format(ms: dur))
                            .font(CodegTheme.micro.monospacedDigit())
                    }
                    .foregroundStyle(palette.textTertiary)
                    .padding(.leading, 2)
                }

                if let ts = completedTimeLabel {
                    Text(ts)
                        .font(CodegTheme.micro.monospacedDigit())
                        .foregroundStyle(palette.textTertiary)
                        .padding(.leading, 4)
                }
            }
        }
    }

    private func usageRow(_ label: String, _ count: Int) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(CodegTheme.caption)
                .foregroundStyle(palette.textSecondary)
            Spacer()
            Text(CodegTokenFormatter.format(count))
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(palette.text)
        }
    }

    @ViewBuilder
    private func messageContextMenuItems(for content: String, turnId: String?) -> some View {
        if let onSelectText = messageActions.onSelectText {
            Button {
                onSelectText(content)
            } label: {
                Label("自由选择文字", systemImage: "text.cursor")
            }
        }
        if let onQuote = messageActions.onQuote {
            Button {
                onQuote(content)
            } label: {
                Label("引用到输入框", systemImage: "text.quote")
            }
        }
        if let onAsk = messageActions.onAsk {
            Button {
                onAsk(content)
            } label: {
                Label("针对消息旁问", systemImage: "questionmark.circle")
            }
        }
        if let onCheckMessage = messageActions.onCheckMessage {
            Button {
                onCheckMessage(checkTargetText, previousUserText, nil)
            } label: {
                Label("让助手核查", systemImage: "checkmark.shield")
            }
        }
        if let onForkTurn = messageActions.onForkTurn, !messageActions.isForkBusy {
            Button {
                onForkTurn(turn.actionTurnId)
            } label: {
                Label("从此处分叉", systemImage: "arrow.triangle.branch")
            }
        }
        if let onRewindTurn = messageActions.onRewindTurn {
            Button {
                onRewindTurn(turn.actionTurnId)
            } label: {
                Label("从此处回溯", systemImage: "arrow.uturn.backward")
            }
        }
        Divider()
        Button {
            UIPasteboard.general.string = content
            copied = true
        } label: {
            Label("复制全文", systemImage: "doc.on.doc")
        }
        if model.isTtsAvailable {
            Button {
                model.speak(content, turnId: turnId)
            } label: {
                Label("朗读内容", systemImage: "speaker.wave.2")
            }
        }
        Button {
            shareItem = ShareTextItem(text: content)
        } label: {
            Label("分享文本", systemImage: "square.and.arrow.up")
        }
    }

    @ViewBuilder
    private var systemBody: some View {
        let pieces = turnPieces(turn.blocks)
        if pieces.isEmpty {
            if !plain.isEmpty {
                systemNoticeBanner(text: plain, isError: false)
            } else {
                Text("系统消息")
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.textTertiary)
                    .frame(maxWidth: .infinity)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(pieces) { piece in
                    switch piece.body {
                    case .error(let message):
                        systemNoticeBanner(text: message.isEmpty ? "本轮执行失败" : message, isError: true)
                    case .text(let text):
                        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !cleaned.isEmpty {
                            let looksErr = cleaned.contains("失败") || cleaned.contains("error") || cleaned.contains("RESOURCE_EXHAUSTED")
                            systemNoticeBanner(text: cleaned, isError: looksErr)
                        }
                    default:
                        pieceView(piece)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func systemNoticeBanner(text: String, isError: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.circle" : "info.circle")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(isError ? palette.destructive : palette.textSecondary)
                .padding(.top, 1)
            Text(LocalizedStringKey(AssistantPaths.markdown(text)))
                .font(CodegTheme.caption)
                .foregroundStyle(isError ? palette.destructive : palette.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (isError ? palette.destructive.opacity(0.08) : palette.elevated),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isError ? palette.destructive.opacity(0.28) : palette.border, lineWidth: 0.6)
        )
    }

    @ViewBuilder
    private func pieceView(_ piece: TurnPiece) -> some View {
        switch piece.body {
        case .text(let text):
            MarkdownText(text, highlightQuery: highlightQuery)
        case .thinking(let text):
            ThinkingBlock(text: text)
        case .toolGroup(let tools):
            ActivityToolsSegmentView(tools: tools)
        case .image(let data, let mime, let uri):
            BlockImage(data: data, mimeType: mime, uri: uri)
        case .imageGroup(let items):
            PhotoStackView(items: items, alignment: .leading)
        case .error(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(CodegTheme.secondary)
                .foregroundStyle(palette.destructive)
                .fixedSize(horizontal: false, vertical: true)
        case .plan(let entries):
            PlanBlock(entries: entries)
        case .question(let card):
            AnsweredQuestionCard(card: card)
        case .note(let type):
            Text(type)
                .font(CodegTheme.caption)
                .foregroundStyle(palette.textSecondary)
        }
    }

    private var plain: String {
        if let prepared, prepared.blocks == turn.blocks { return prepared.plain }
        return assistantPlainText(turn.blocks)
    }

    private var checkTargetText: String {
        if let c = canonicalCheckText, !c.isEmpty { return c }
        return plain
    }

    private var joinedText: String? {
        let text = plain.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Splits a compaction section into chronological step-group segments.
    /// Questions stay at their tool position. Only errors and interrupted tools end a group.
    nonisolated static func splitTurnSegments(_ pieces: [TurnPiece]) -> [TurnStepSegment] {
        guard !pieces.isEmpty else { return [TurnStepSegment(steps: [], finalOutputs: [])] }

        var normalized: [TurnPiece] = []
        normalized.reserveCapacity(pieces.count)
        for piece in pieces {
            if case .toolGroup(let tools) = piece.body,
               tools.count > 1,
               tools.contains(where: \.isCancelled) {
                var bucket: [ToolPieceData] = []
                var partIdx = 0
                for tool in tools {
                    bucket.append(tool)
                    if tool.isCancelled {
                        normalized.append(TurnPiece(id: "\(piece.id)-seg\(partIdx)", body: .toolGroup(bucket)))
                        bucket.removeAll(keepingCapacity: true)
                        partIdx += 1
                    }
                }
                if !bucket.isEmpty {
                    normalized.append(TurnPiece(id: "\(piece.id)-seg\(partIdx)", body: .toolGroup(bucket)))
                }
            } else {
                normalized.append(piece)
            }
        }

        var segments: [TurnStepSegment] = []
        var current: [TurnPiece] = []

        func flushCurrent() {
            guard !current.isEmpty else { return }
            let split = splitTurnPieces(current)
            segments.append(TurnStepSegment(steps: split.steps, finalOutputs: split.finalOutputs))
            current.removeAll(keepingCapacity: true)
        }

        for (index, piece) in normalized.enumerated() {
            current.append(piece)
            switch piece.body {
            case .error:
                flushCurrent()
            case .toolGroup(let tools) where tools.last?.isCancelled == true:
                let nextIsError: Bool
                if index + 1 < normalized.count, case .error = normalized[index + 1].body {
                    nextIsError = true
                } else {
                    nextIsError = false
                }
                if !nextIsError {
                    flushCurrent()
                }
            default:
                break
            }
        }
        flushCurrent()
        return segments.isEmpty ? [TurnStepSegment(steps: [], finalOutputs: [])] : segments
    }

    nonisolated static func splitTurnPieces(_ pieces: [TurnPiece], isLive: Bool = false) -> (steps: [TurnPiece], finalOutputs: [TurnPiece]) {
        // 定位最后一个步骤块（思考、工具、计划、说明、问答）。
        var lastStepIdx = -1
        for (idx, piece) in pieces.enumerated() {
            switch piece.body {
            case .thinking, .toolGroup, .plan, .note, .question:
                lastStepIdx = idx
            default:
                break
            }
        }
        guard lastStepIdx >= 0 else {
            return ([], pieces)
        }
        // 回合进行中且已产生步骤时，将尾部中间文字保留在步骤折叠组内，避免先当正文输出再收起造成页面跳变。
        if isLive {
            var steps: [TurnPiece] = []
            var finalOutputs: [TurnPiece] = []
            for (idx, piece) in pieces.enumerated() {
                if idx > lastStepIdx, case .question = piece.body {
                    finalOutputs.append(piece)
                } else {
                    steps.append(piece)
                }
            }
            return (steps, finalOutputs)
        }
        return (Array(pieces.prefix(lastStepIdx + 1)), Array(pieces.dropFirst(lastStepIdx + 1)))
    }

    static func latestActionSummary(from steps: [TurnPiece], isLive: Bool) -> String {
        for piece in steps.reversed() {
            switch piece.body {
            case .toolGroup(let tools):
                if let last = tools.last {
                    let desc = ToolStepClassifier.describe(last)
                    return desc.compactSummary
                }
            case .thinking(let text):
                let cleaned = CodegPlainText.cleanSummary(text, maxChars: 60)
                if !cleaned.isEmpty {
                    return isLive ? "思考 · \(cleaned)" : "思考 · \(cleaned)"
                }
                return isLive ? "正在思考…" : "思考"
            case .plan(let entries):
                let done = entries.filter { $0.status == "completed" || $0.status == "done" }.count
                if let first = entries.first(where: { $0.status == "in_progress" }) ?? entries.last {
                    return "更新了计划 · \(first.content) (\(done)/\(entries.count))"
                }
                return "更新了计划 (\(done)/\(entries.count))"
            case .question(let card):
                return "提问 · " + CodegPlainText.cleanSummary(card.answer ?? card.prompt, maxChars: 60)
            case .text(let text):
                let cleaned = CodegPlainText.cleanSummary(text, maxChars: 60)
                if !cleaned.isEmpty { return cleaned }
            default:
                continue
            }
        }
        return ""
    }
}

enum CodegDurationFormatter {
    static func format(seconds totalSeconds: Int) -> String {
        let clamped = max(0, totalSeconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let seconds = clamped % 60
        if hours > 0 {
            return "\(hours)小时 \(minutes)分 \(seconds)秒"
        }
        if minutes > 0 {
            return "\(minutes)分 \(seconds)秒"
        }
        return "\(seconds)秒"
    }

    static func format(ms: Int) -> String {
        format(seconds: max(0, ms / 1000))
    }
}

/// Collapsible turn-steps summary matching Codeg Web/Desktop:
/// Collapsed by default into a compact pill ("进行中 N 步 >" / "已完成 N 步 · 42秒 >") with trailing-fade latest action preview.
struct TurnStepsExpandedPreferenceKey: PreferenceKey {
    static var defaultValue: Bool { false }
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

struct ChatScrollActions {
    var beginExpansion: (_ turnId: String, _ groupId: String, _ headerScrollId: String) -> Void = { _, _, _ in }
    var endExpansion: (_ turnId: String, _ groupId: String, _ headerScrollId: String, _ fromSideRail: Bool) -> Void = { _, _, _, _ in }
    var registerCapsule: (_ groupId: String, _ view: UIView) -> Void = { _, _ in }
    var registerTurnAnchor: (_ turnId: String, _ view: UIView) -> Void = { _, _ in }
}

private struct CapsuleViewReporter: UIViewRepresentable {
    let groupId: String
    let actions: ChatScrollActions
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        actions.registerCapsule(groupId, uiView)
    }
}

struct TurnAnchorReporter: UIViewRepresentable {
    let turnId: String
    let register: (_ turnId: String, _ view: UIView) -> Void
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        register(turnId, uiView)
    }
}

private struct ChatScrollActionsKey: EnvironmentKey {
    static let defaultValue = ChatScrollActions()
}

extension EnvironmentValues {
    var chatScrollActions: ChatScrollActions {
        get { self[ChatScrollActionsKey.self] }
        set { self[ChatScrollActionsKey.self] = newValue }
    }
}

/// Collapsible turn-steps summary matching Codeg Web/Desktop:
/// Collapsed by default into a compact pill ("进行中 N 步 >" / "已完成 N 步 · 42秒 >") with trailing-fade latest action preview.
struct TurnStepsCollapseGroup: View {
    @Environment(\.executionPreview) private var executionPreview
    static func headerScrollId(for groupId: String) -> String {
        "steps-header-\(groupId)"
    }

    @Environment(\.codegPalette) private var palette
    @Environment(\.chatScrollActions) private var scrollActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let steps: [TurnPiece]
    var turnId: String? = nil
    let groupId: String
    let isLive: Bool
    let latestActionText: String
    var durationMs: Int? = nil
    @Environment(\.liveDisclosures) private var disclosures
    @State private var localExpanded = false
    private var expanded: Bool {
        get { disclosures?.open.contains(groupId) ?? localExpanded }
        nonmutating set {
            if let disclosures { disclosures.set(groupId, expanded: newValue) }
            else { localExpanded = newValue }
        }
    }

    private var resolvedTurnId: String {
        turnId ?? groupId
    }

    private var headerScrollId: String {
        Self.headerScrollId(for: groupId)
    }

    private var stepCount: Int {
        steps.reduce(0) { acc, piece in
            switch piece.body {
            case .toolGroup(let tools): return acc + tools.count
            default: return acc + 1
            }
        }
    }

    private var hasInterruptedTail: Bool {
        guard !isLive else { return false }
        for piece in steps.reversed() {
            if case .toolGroup(let tools) = piece.body, let last = tools.last {
                return last.isCancelled
            }
        }
        return false
    }

    private var hasError: Bool {
        for piece in steps {
            if case .toolGroup(let tools) = piece.body, tools.contains(where: { $0.isError || $0.status == "failed" }) {
                return true
            }
        }
        return false
    }

    private var pillLabel: String {
        if isLive { return "进行中 \(stepCount) 步" }
        let base = hasInterruptedTail ? "已停止 \(stepCount) 步" : "已完成 \(stepCount) 步"
        if let dur = durationMs, dur >= 1000 {
            return "\(base) · \(CodegDurationFormatter.format(ms: dur))"
        }
        return base
    }

    var body: some View {
        if executionPreview {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(steps) { piece in
                    if case .toolGroup(let tools) = piece.body {
                        ForEach(tools) { tool in ActivityToolRow(tool: tool) }
                    } else { stepPieceView(piece) }
                }
            }
            .padding(.leading, 28)
            .background(alignment: .leading) { Rectangle().fill(palette.border).frame(width: 1).padding(.leading, 10) }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                collapsedRow
                    .id(headerScrollId)
                    .background(CapsuleViewReporter(groupId: groupId, actions: scrollActions))
                if expanded {
                    expandedSteps
                } else {
                    ForEach(steps.filter { if case .question = $0.body { return true }; return false }) { piece in
                        stepPieceView(piece)
                    }
                }
            }
            .animation(nil, value: expanded)
        }
    }

    private var collapsedRow: some View {
        Button {
            toggleExpanded()
        } label: {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    if isLive {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(palette.accent)
                            .frame(width: 12, height: 12)
                    } else if hasError {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.destructive)
                    } else if hasInterruptedTail {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textTertiary)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.success)
                    }

                    Text(pillLabel)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isLive ? palette.text : palette.textSecondary)
                        .fixedSize(horizontal: true, vertical: false)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: expanded)
                }
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(palette.elevated, in: Capsule())
                .overlay(Capsule().stroke(isLive ? palette.accent.opacity(0.35) : palette.border, lineWidth: 0.6))

                if !expanded && !latestActionText.isEmpty {
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: 18)
                        .overlay(alignment: .leading) {
                            Text(latestActionText)
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textTertiary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .clipped()
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .black, location: 0.0),
                                    .init(color: .black, location: 0.72),
                                    .init(color: .clear, location: 1.0),
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                } else {
                    Spacer(minLength: 0)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(expanded ? "已展开" : "已收起")
    }

    @ViewBuilder
    private var expandedSteps: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, piece in
                stepPieceView(piece, isLast: index == steps.count - 1)
            }
        }
        .padding(.leading, 30)
        .padding(.trailing, 4)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .overlay(alignment: .leading) {
            // Keep the tap target inside the 30 pt gutter and leave pans to the transcript.
            Capsule().fill(palette.border).frame(width: 2)
                .frame(width: 20)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { collapse(fromSideRail: true) }
                .accessibilityLabel("轻点竖线收起步骤")
                .accessibilityAddTraits(.isButton)
                .padding(.leading, 3)
        }
        Button { collapse(fromSideRail: true) } label: {
            Label("收起步骤", systemImage: "chevron.up").font(CodegTheme.caption)
                .foregroundStyle(palette.textSecondary).padding(.horizontal, 12)
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toggleExpanded() {
        if expanded {
            collapse(fromSideRail: false)
        } else {
            scrollActions.beginExpansion(resolvedTurnId, groupId, headerScrollId)
            expanded = true
        }
    }

    private func collapse(fromSideRail: Bool) {
        guard expanded else { return }
        expanded = false
        scrollActions.endExpansion(resolvedTurnId, groupId, headerScrollId, fromSideRail)
    }

    private func stepVerticalPadding(for piece: TurnPiece) -> CGFloat {
        switch piece.body {
        case .thinking, .plan, .toolGroup: return 0
        default: return 5
        }
    }

    @ViewBuilder
    private func stepPieceView(_ piece: TurnPiece, isLast: Bool = false) -> some View {
        stepPieceContent(piece, isStreamingStep: isLive && isLast)
            .padding(.vertical, stepVerticalPadding(for: piece))
    }

    @ViewBuilder
    private func stepPieceContent(_ piece: TurnPiece, isStreamingStep: Bool) -> some View {
        switch piece.body {
        case .text(let text):
            MarkdownText(text, isStreaming: isStreamingStep)
        case .thinking(let text):
            ThinkingBlock(text: text, isStreaming: isStreamingStep, disclosureID: "thinking-\(groupId)-\(piece.id)")
                .equatable()
        case .toolGroup(let tools):
            ActivityToolsSegmentView(tools: tools)
                .equatable()
        case .image(let data, let mime, let uri):
            BlockImage(data: data, mimeType: mime, uri: uri)
        case .imageGroup(let items):
            PhotoStackView(items: items, alignment: .leading)
        case .error(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(CodegTheme.secondary)
                .foregroundStyle(palette.destructive)
        case .plan(let entries):
            PlanBlock(entries: entries)
        case .question(let card):
            AnsweredQuestionCard(card: card)
        case .note(let type):
            Text(type)
                .font(CodegTheme.caption)
                .foregroundStyle(palette.textSecondary)
        }
    }
}

struct LiveTurnSegment: Identifiable {
    let id: String
    var blocks: [LiveBlock] = []
    var feedback: LiveFeedbackBubble?
    var compactionStatus: String?

    // Split before collapsing assistant steps so an interjection cannot move into a disclosure.
    static func split(_ blocks: [LiveBlock]) -> [Self] {
        var result: [Self] = []
        var current = Self(id: "start")
        for block in blocks {
            if case .toolCall(let tool) = block.kind, ContextCompaction.matches(tool.title) {
                current.compactionStatus = tool.isError ? "failed" : tool.status
                result.append(current)
                current = Self(id: "compact-" + block.id)
            } else if case .steering(let item) = block.kind {
                current.feedback = item
                result.append(current)
                current = Self(id: block.id)
            } else {
                current.blocks.append(block)
            }
        }
        if !current.blocks.isEmpty || result.last?.compactionStatus == nil { result.append(current) }
        return result
    }
}

// Keep user choices across lazy row eviction and regrouping within this live turn.
@Observable final class LiveDisclosures {
    private(set) var open = Set<String>()
    func set(_ id: String, expanded: Bool) {
        if expanded { open.insert(id) } else { open.remove(id) }
    }
}

extension EnvironmentValues {
    @Entry var liveDisclosures: LiveDisclosures? = nil
}

struct LiveTurnView: View {
    @State private var disclosures = LiveDisclosures()
    static let outerAnchorId = "chat-live-turn"

    @ObservedObject var live: LiveBlocksStore
    let isPrompting: Bool
    var press: TranscriptPress? = nil

    var body: some View {
        let displayed = press?.frozen ?? live.blocks
        VStack(alignment: .leading, spacing: 10) {
            ForEach(LiveTurnSegment.split(ToolPlanParser.projecting(displayed))) { segment in
                let active = segment.feedback == nil && segment.compactionStatus == nil
                if !segment.blocks.isEmpty || active {
                    LiveAssistantSegment(
                        blocks: segment.blocks,
                        isPrompting: isPrompting && active,
                        turnId: Self.outerAnchorId,
                        groupId: "live-\(segment.id)"
                    )
                    .equatable()
                    .id("live-segment-\(segment.id)")
                }
                if let item = segment.feedback { SteeringBubble(item: item).id("steering-\(item.id)") }
                if let status = segment.compactionStatus { CompactionDivider(status: status) }
            }
        }
        .environment(\.liveDisclosures, disclosures)
    }
}

private struct SteeringBubble: View {
    @Environment(\.codegPalette) private var palette
    let item: LiveFeedbackBubble

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Text(item.status == "pending" ? "等待智能体读取" : item.status == "queued" ? "插话已排队" : "已插话")
                .font(CodegTheme.micro.weight(.semibold))
                .foregroundStyle(palette.accent)
                .padding(.trailing, 4)
            if item.images.count > 1 {
                PhotoStackView(
                    items: item.images.map {
                        ImagePieceData(id: $0.id, data: nil, rawData: $0.data, mimeType: $0.mimeType, uri: nil)
                    },
                    alignment: .trailing
                )
            } else if let only = item.images.first {
                BlockImage(rawData: only.data, mimeType: only.mimeType)
            }
            if !item.text.isEmpty {
                UserBubble(text: item.text)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct LiveAssistantSegment: View, Equatable {
    @Environment(\.codegPalette) private var palette
    let blocks: [LiveBlock]
    let isPrompting: Bool
    let turnId: String
    let groupId: String

    var body: some View {
        let pieces = groupedLiveItems
        let split = TurnView.splitTurnPieces(pieces, isLive: isPrompting)
        return VStack(alignment: .leading, spacing: 10) {
            if !split.steps.isEmpty {
                TurnStepsCollapseGroup(
                    steps: split.steps,
                    turnId: turnId,
                    groupId: groupId,
                    isLive: isPrompting,
                    latestActionText: TurnView.latestActionSummary(from: split.steps, isLive: isPrompting)
                )
            }
            ForEach(split.finalOutputs) { item in
                switch item.body {
                case .question(let card):
                    AnsweredQuestionCard(card: card)
                case .text(let text):
                    MarkdownText(text, isStreaming: isPrompting)
                case .thinking(let text):
                    ThinkingBlock(text: text, isStreaming: isPrompting)
                case .toolGroup(let tools):
                    ActivityToolsSegmentView(tools: tools)
                case .plan(let entries):
                    PlanBlock(entries: entries)
                default:
                    EmptyView()
                }
            }
            if isPrompting && split.steps.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(palette.accent)
                    Text("正在生成…")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isPrompting == rhs.isPrompting && lhs.turnId == rhs.turnId && lhs.groupId == rhs.groupId && lhs.blocks == rhs.blocks
    }

    private var groupedLiveItems: [TurnPiece] {
        var result: [TurnPiece] = []
        var pending: [ToolPieceData] = []

        func flush() {
            guard !pending.isEmpty else { return }
            result.append(TurnPiece(id: "live-tools-\(pending[0].id)", body: .toolGroup(pending)))
            pending.removeAll()
        }

        for (index, block) in blocks.enumerated() {
            switch block.kind {
            case .steering:
                break
            case .toolCall(let info):
                if let card = QuestionPresentation.parse(name: info.title, input: info.rawInput, output: info.rawOutput, content: info.content) {
                    flush()
                    result.append(TurnPiece(id: "question-\(info.id)", body: .question(card)))
                } else {
                    pending.append(ToolPieceData(
                        id: info.id,
                        name: info.title.isEmpty ? "工具" : info.title,
                        kind: info.kind.isEmpty ? nil : info.kind,
                        status: info.status.isEmpty ? "in_progress" : info.status,
                        input: info.rawInput,
                        output: info.rawOutput ?? info.content,
                        isError: info.isError,
                        toolCallId: info.id,
                        childSessionId: info.childSessionId
                    ))
                }
            case .text(let text):
                flush()
                result.append(TurnPiece(id: block.id, body: .text(text)))
            case .thinking(let text):
                flush()
                result.append(TurnPiece(id: "live-thinking-\(index)", body: .thinking(text)))
            case .plan(let entries):
                flush()
                result.append(TurnPiece(id: block.id, body: .plan(entries)))
            }
        }
        flush()
        return result
    }
}

struct UserBubbleCollapseLayout: Equatable {
    static func preview(_ text: String) -> String? {
        let prefix = text.prefix(1024)
        return prefix.endIndex < text.endIndex ? String(prefix) : nil
    }

    static let defaultCollapsedMaxHeight: CGFloat = 176
    static let overflowTolerance: CGFloat = 12
    static let fadeHeight: CGFloat = 46

    let fullContentHeight: CGFloat
    let collapsedMaxHeight: CGFloat

    init(fullContentHeight: CGFloat, collapsedMaxHeight: CGFloat = Self.defaultCollapsedMaxHeight) {
        self.fullContentHeight = max(0, fullContentHeight)
        self.collapsedMaxHeight = max(44, collapsedMaxHeight)
    }

    var shouldCollapse: Bool {
        fullContentHeight > collapsedMaxHeight + Self.overflowTolerance
    }

    func visibleContentHeight(expanded: Bool) -> CGFloat {
        guard shouldCollapse && !expanded else { return fullContentHeight }
        return collapsedMaxHeight
    }
}

struct UserBubble: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.messageActions) private var messageActions
    @Environment(\.openURL) private var parentOpenURL
    let text: String
    var rewriteSpans: [KsRewriteSpan] = []
    var isCollapsible: Bool = true
    var highlightQuery: String? = nil
    private let externalExpanded: Binding<Bool>?
    /// 超过该字符上限的用户长消息在独立阅读弹窗中展示，避免主列表展开超大文本导致界面卡顿。
    private static let inlineExpandCharacterLimit = 3500

    @State private var internalExpanded = false
    @State private var showingFullTextSheet = false
    @State private var measuredTextHeight: CGFloat = 0
    @State private var shareItem: ShareTextItem?
    @State private var inspectedKsSpan: KsRewriteSpan?

    init(
        text: String,
        rewriteSpans: [KsRewriteSpan] = [],
        isCollapsible: Bool = true,
        expanded: Binding<Bool>? = nil,
        highlightQuery: String? = nil
    ) {
        self.text = text
        self.rewriteSpans = rewriteSpans
        self.isCollapsible = isCollapsible
        self.externalExpanded = expanded
        self.highlightQuery = highlightQuery
    }

    private var requiresReaderSheet: Bool {
        text.count > Self.inlineExpandCharacterLimit
    }

    private var isExpanded: Bool {
        guard !requiresReaderSheet else { return false }
        return externalExpanded?.wrappedValue ?? internalExpanded
    }

    private func setExpanded(_ next: Bool) {
        if let externalExpanded {
            externalExpanded.wrappedValue = next
        } else {
            internalExpanded = next
        }
    }

    private var collapseLayout: UserBubbleCollapseLayout {
        UserBubbleCollapseLayout(fullContentHeight: measuredTextHeight)
    }

    private var isOverflowing: Bool {
        isCollapsible && (collapseLayout.shouldCollapse || UserBubbleCollapseLayout.preview(text) != nil)
    }

    private var isCollapsed: Bool {
        // 搜索跳转高亮命中时保持展开（在字符上限内），确保命中关键词立即可见。
        if let q = highlightQuery, !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !requiresReaderSheet {
            return false
        }
        return isOverflowing && !isExpanded
    }

    private func updateMeasuredHeight(_ next: CGFloat) {
        guard next.isFinite, next > 0 else { return }
        if abs(measuredTextHeight - next) > 0.5 {
            measuredTextHeight = next
        }
    }

    var body: some View {
        let bubbleShape = UnevenRoundedRectangle(
            topLeadingRadius: 20,
            bottomLeadingRadius: 20,
            bottomTrailingRadius: 6,
            topTrailingRadius: 20,
            style: .continuous
        )

        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .leading, spacing: 0) {
                MentionInlineText(
                    text: isCollapsed ? (UserBubbleCollapseLayout.preview(text) ?? text) : text,
                    fontSize: 15.5,
                    textColor: palette.userBubbleText,
                    isDark: palette.appearance != .paper,
                    rewriteSpans: rewriteSpans,
                    highlightQuery: highlightQuery
                )
                .environment(\.openURL, OpenURLAction { url in
                    if let idx = MentionInlineText.parseKeysmithSpanIndex(from: url),
                       rewriteSpans.indices.contains(idx) {
                        inspectedKsSpan = rewriteSpans[idx]
                        return .handled
                    }
                    parentOpenURL(url)
                    return .handled
                })
                .popover(item: $inspectedKsSpan) { span in
                    KeysmithSpanPopoverView(
                        span: span,
                        triggerText: sliceText(for: span)
                    )
                    .presentationCompactAdaptation(.popover)
                }
                .font(CodegTheme.body)
                .foregroundStyle(palette.userBubbleText)
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { updateMeasuredHeight(geo.size.height) }
                            .onChange(of: geo.size.height) { _, next in
                                updateMeasuredHeight(next)
                            }
                    }
                )
                .frame(
                    height: isCollapsed ? collapseLayout.collapsedMaxHeight : nil,
                    alignment: .top
                )
                .clipped()
                .overlay(alignment: .bottom) {
                    if isCollapsed {
                        LinearGradient(
                            colors: [
                                palette.userBubble.opacity(0),
                                palette.userBubble.opacity(0.86),
                                palette.userBubble,
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: UserBubbleCollapseLayout.fadeHeight)
                        .allowsHitTesting(false)
                    }
                }

                if isOverflowing {
                    Button {
                        if requiresReaderSheet {
                            showingFullTextSheet = true
                        } else {
                            withAnimation(.easeInOut(duration: 0.22)) {
                                setExpanded(!isExpanded)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: requiresReaderSheet ? "arrow.up.left.and.arrow.down.right" : (isExpanded ? "chevron.up" : "chevron.down"))
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(requiresReaderSheet ? "查看全文（\(text.count) 字）" : (isExpanded ? "收起" : "展开"))
                                .font(CodegTheme.micro.weight(.semibold))
                        }
                        .foregroundStyle(palette.userBubbleText.opacity(0.84))
                        .frame(maxWidth: .infinity)
                        .padding(.top, isCollapsed ? 4 : 8)
                        .padding(.bottom, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(requiresReaderSheet ? "查看完整长消息" : (isExpanded ? "收起长消息" : "展开长消息"))
                }
            }
            .padding(.horizontal, 15)
            .padding(.top, 10)
            .padding(.bottom, isOverflowing ? 8 : 10)
            .background(palette.userBubble, in: bubbleShape)
            .overlay(bubbleShape.stroke(palette.border, lineWidth: 0.5))
            .contextMenu {
                if let onSelectText = messageActions.onSelectText {
                    Button {
                        onSelectText(text)
                    } label: {
                        Label("自由选择文字", systemImage: "text.cursor")
                    }
                }
                if let onQuote = messageActions.onQuote {
                    Button {
                        onQuote(text)
                    } label: {
                        Label("引用到输入框", systemImage: "text.quote")
                    }
                }
                if let onAsk = messageActions.onAsk {
                    Button {
                        onAsk(text)
                    } label: {
                        Label("针对消息旁问", systemImage: "questionmark.circle")
                    }
                }
                Divider()
                Button {
                    UIPasteboard.general.string = text
                } label: {
                    Label("复制全文", systemImage: "doc.on.doc")
                }
                if model.isTtsAvailable {
                    Button {
                        model.speak(text, turnId: nil)
                    } label: {
                        Label("朗读内容", systemImage: "speaker.wave.2")
                    }
                }
                Button {
                    shareItem = ShareTextItem(text: text)
                } label: {
                    Label("分享文本", systemImage: "square.and.arrow.up")
                }
            }
            .sheet(item: $shareItem) { item in
                ShareActivitySheet(text: item.text)
            }
            .sheet(isPresented: $showingFullTextSheet) {
                LongUserMessageReaderSheet(text: text)
            }
        }
    }

    private func sliceText(for span: KsRewriteSpan) -> String? {
        let ns = text as NSString
        guard span.start >= 0, span.end <= ns.length, span.start < span.end else { return nil }
        return ns.substring(with: NSRange(location: span.start, length: span.end - span.start))
    }
}

/// 跨智能体切换居中细分隔线（与网页端 `SegmentBoundaryPart` 对齐）。
struct SegmentBoundaryDivider: View {
    @Environment(\.codegPalette) private var palette
    let toAgentName: String?
    let carriedLabel: String?
    let modelLabel: String?

    var body: some View {
        HStack(spacing: 10) {
            Rectangle()
                .fill(palette.border)
                .frame(height: 0.6)
                .frame(maxWidth: .infinity)

            HStack(spacing: 0) {
                if let toAgentName, !toAgentName.isEmpty {
                    Text("已换到 ")
                        .foregroundStyle(palette.textTertiary)
                    Text(toAgentName)
                        .foregroundStyle(palette.textSecondary)
                        .underline(true, color: palette.textTertiary.opacity(0.65))
                } else {
                    Text("已续接会话上下文")
                        .foregroundStyle(palette.textTertiary)
                }
                if let carriedLabel, !carriedLabel.isEmpty {
                    Text(" · \(carriedLabel)")
                        .foregroundStyle(palette.textTertiary)
                }
                if let modelLabel, !modelLabel.isEmpty {
                    Text(" · \(modelLabel)")
                        .foregroundStyle(palette.textTertiary)
                }
            }
            .font(CodegTheme.caption)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)

            Rectangle()
                .fill(palette.border)
                .frame(height: 0.6)
                .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
    }
}

/// 超长用户消息独立阅读弹窗：按段落分块懒渲染，防止几万字内容在对话列表中直接展开造成卡顿。
private struct LongUserMessageReaderSheet: View {
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    let text: String
    @State private var copied = false

    private var chunks: [String] {
        var result: [String] = []
        var buffer = ""
        for line in text.components(separatedBy: .newlines) {
            if buffer.count + line.count > 1200 && !buffer.isEmpty {
                result.append(buffer)
                buffer = line
            } else {
                buffer = buffer.isEmpty ? line : buffer + "\n" + line
            }
        }
        if !buffer.isEmpty { result.append(buffer) }
        return result
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(chunks.enumerated()), id: \.offset) { _, chunk in
                        Text(chunk)
                            .font(.system(size: 14.5))
                            .foregroundStyle(palette.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(16)
            }
            .background(palette.background.ignoresSafeArea())
            .navigationTitle("完整消息（\(text.count) 字）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copied ? "已复制" : "复制") {
                        UIPasteboard.general.string = text
                        copied = true
                    }
                    .foregroundStyle(palette.accent)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// Isolated leaf button observing `VoiceUIState` directly so TTS state toggles never re-render TurnView.
struct TurnSpeakButton: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    let turnId: String
    let text: String
    @ObservedObject var voiceUI: VoiceUIState

    var body: some View {
        let isThisTurnSpeaking = voiceUI.isSpeaking && voiceUI.speakingTurnId == turnId
        if model.isTtsAvailable || isThisTurnSpeaking {
            Button {
                if isThisTurnSpeaking {
                    model.stopSpeaking()
                } else {
                    model.speak(text, turnId: turnId)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isThisTurnSpeaking ? "stop.circle" : "speaker.wave.2")
                    Text(isThisTurnSpeaking ? "停止朗读" : "朗读")
                }
                .font(CodegTheme.caption)
                .foregroundStyle(isThisTurnSpeaking ? palette.accent : palette.textTertiary)
                .padding(.horizontal, 8)
                .frame(minHeight: 32)
                .background(isThisTurnSpeaking ? palette.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())
        }
    }
}

struct ThinkingBlock: View, Equatable {
    @Environment(\.codegPalette) private var palette
    let text: String
    var isStreaming: Bool = false
    var disclosureID: String? = nil
    @Environment(\.liveDisclosures) private var disclosures
    @State private var localExpanded = false
    private var expanded: Bool {
        get {
            guard let disclosures, let disclosureID else { return localExpanded }
            return disclosures.open.contains(disclosureID)
        }
        nonmutating set {
            if let disclosures, let disclosureID { disclosures.set(disclosureID, expanded: newValue) }
            else { localExpanded = newValue }
        }
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.isStreaming == rhs.isStreaming && lhs.disclosureID == rhs.disclosureID
    }

    private var previewLine: String {
        CodegPlainText.cleanSummary(text, maxChars: 72)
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
                        iconName: "lightbulb",
                        isRunning: isStreaming
                    )
                    Text(isStreaming ? "正在思考" : "思考")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.text)
                        .fixedSize(horizontal: true, vertical: false)
                    if !previewLine.isEmpty && !expanded {
                        Text(previewLine)
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Spacer(minLength: 4)
                    if expanded {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.textTertiary)
                    }
                }
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Text(text)
                    .font(CodegTheme.secondary)
                    .foregroundStyle(palette.textSecondary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(10)
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                    .padding(.leading, 30)
                    .padding(.top, 2)
                    .padding(.bottom, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Web-parity activity timeline segment: mirrors `groupActivitySteps` (`src/lib/activity/group.ts`).
/// Consecutive explore calls (≥ 2) fold into `查看 N 个文件`; consecutive commands (≥ 2) fold into `运行了 N 条命令`;
/// every edit, write, single read/search/command, and MCP/other tool stands on its own detailed row.
struct ActivityToolsSegmentView: View, Equatable {
    let tools: [ToolPieceData]

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tools == rhs.tools
    }

    private enum Segment: Identifiable {
        case single(ToolPieceData, ToolStepDescriptor)
        case exploreGroup(id: String, tools: [ToolPieceData])
        case commandGroup(id: String, tools: [ToolPieceData])

        var id: String {
            switch self {
            case .single(let t, _): return t.id
            case .exploreGroup(let id, _): return id
            case .commandGroup(let id, _): return id
            }
        }
    }

    private var segments: [Segment] {
        var out: [Segment] = []
        enum RunKind { case explore, command }
        var currentKind: RunKind?
        var run: [(ToolPieceData, ToolStepDescriptor)] = []

        func flush() {
            guard let rk = currentKind, !run.isEmpty else { return }
            if run.count >= 2 {
                let items = run.map(\.0)
                switch rk {
                case .explore:
                    out.append(.exploreGroup(id: "explore-\(items[0].id)", tools: items))
                case .command:
                    out.append(.commandGroup(id: "cmd-\(items[0].id)", tools: items))
                }
            } else {
                for (item, desc) in run { out.append(.single(item, desc)) }
            }
            currentKind = nil
            run.removeAll()
        }

        for tool in tools {
            let desc = ToolStepClassifier.describe(tool)
            let family: RunKind? = desc.kind.isExplore ? .explore : (desc.kind.isCommand ? .command : nil)
            if let family {
                if currentKind == family {
                    run.append((tool, desc))
                } else {
                    flush()
                    currentKind = family
                    run = [(tool, desc)]
                }
            } else {
                flush()
                out.append(.single(tool, desc))
            }
        }
        flush()
        return out
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(segments) { seg in
                switch seg {
                case .single(let tool, let desc):
                    ActivityToolRow(tool: tool, precomputedDescriptor: desc)
                        .equatable()
                case .exploreGroup(_, let items):
                    ActivityToolGroupRow(groupKind: .explore, tools: items)
                        .equatable()
                case .commandGroup(_, let items):
                    ActivityToolGroupRow(groupKind: .command, tools: items)
                        .equatable()
                }
            }
        }
    }
}

/// Signature Detail: Compact collapsible tool execution timeline card.
struct ToolGroupCard: View {
    @Environment(\.codegPalette) private var palette
    let tools: [ToolPieceData]
    @State private var expanded = false
    @State private var expandedToolIds: Set<String> = []

    private var hasRunning: Bool {
        tools.contains { !$0.isFinished }
    }

    private var hasError: Bool {
        tools.contains { $0.isError || $0.status == "failed" }
    }

    private var allCancelled: Bool {
        !tools.isEmpty && tools.allSatisfy(\.isCancelled)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    statusBadge
                    Text(headline)
                        .font(CodegTheme.secondary.weight(.medium))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                    if !breakdownText.isEmpty {
                        Text(breakdownText)
                            .font(CodegTheme.caption)
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())

            if expanded {
                Divider().overlay(palette.border)
                VStack(spacing: 0) {
                    ForEach(Array(tools.enumerated()), id: \.element.id) { idx, tool in
                        toolRow(tool)
                        if idx < tools.count - 1 {
                            Divider().overlay(palette.border)
                        }
                    }
                }
            }
        }
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(palette.border, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private var statusBadge: some View {
        if hasRunning {
            ProgressView()
                .controlSize(.mini)
                .tint(palette.accent)
                .frame(width: 18, height: 18)
        } else if hasError {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(palette.destructive)
                .frame(width: 18, height: 18)
                .background(palette.destructive.opacity(0.14), in: Circle())
        } else if allCancelled {
            Image(systemName: "stop.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(palette.textTertiary)
                .frame(width: 18, height: 18)
        } else {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(palette.success)
                .frame(width: 18, height: 18)
                .background(palette.success.opacity(0.14), in: Circle())
        }
    }

    private var headline: String {
        if tools.count == 1, let only = tools.first {
            let preview = only.summaryLine
            if !preview.isEmpty {
                return "\(only.name) · \(preview)"
            }
            return only.name
        }
        if hasRunning {
            let running = tools.last(where: { !$0.isFinished })?.name ?? "工具"
            return "正在执行 · \(running) (\(tools.count))"
        }
        if allCancelled {
            return "已停止 \(tools.count) 项操作"
        }
        return "已完成 \(tools.count) 项操作"
    }

    private var breakdownText: String {
        guard tools.count > 1 else { return "" }
        var counts: [String: Int] = [:]
        for tool in tools {
            let lower = tool.name.lowercased()
            if lower.contains("command") || lower.contains("bash") || lower.contains("exec") || lower.contains("shell") {
                counts["终端", default: 0] += 1
            } else if lower.contains("read") || lower.contains("view") || lower.contains("list") || lower.contains("find") || lower.contains("grep") {
                counts["读取", default: 0] += 1
            } else if lower.contains("edit") || lower.contains("write") || lower.contains("replace") {
                counts["修改", default: 0] += 1
            } else {
                counts["其他", default: 0] += 1
            }
        }
        let ordered = ["终端", "读取", "修改", "其他"].compactMap { key -> String? in
            guard let n = counts[key], n > 0 else { return nil }
            return "\(n) 次\(key)"
        }
        return ordered.isEmpty ? "" : "· " + ordered.joined(separator: " · ")
    }

    private func toolRow(_ tool: ToolPieceData) -> some View {
        let isOpen = expandedToolIds.contains(tool.id)
        let parsedDiff = ToolDiffParser.parse(toolName: tool.name, input: tool.input, output: tool.output)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if isOpen {
                    expandedToolIds.remove(tool.id)
                } else {
                    expandedToolIds.insert(tool.id)
                }
            } label: {
                HStack(spacing: 8) {
                    if tool.isError || tool.status == "failed" {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.destructive)
                    } else if tool.isCancelled {
                        Image(systemName: "stop.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textTertiary)
                    } else if !tool.isFinished {
                        ProgressView().controlSize(.mini).tint(palette.accent)
                    } else {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(palette.success)
                    }

                    Text(parsedDiff != nil ? "编辑" : tool.name)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(palette.inlineCodeBackground, in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                    let rowSummary = parsedDiff?.shortPath ?? tool.summaryLine
                    if !rowSummary.isEmpty {
                        Text(rowSummary)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    if let diff = parsedDiff, (diff.additions > 0 || diff.deletions > 0) {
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
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                    }
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10))
                        .foregroundStyle(palette.textTertiary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())

            if isOpen {
                if let diff = parsedDiff, !diff.lines.isEmpty {
                    InlineDiffCodeView(lines: diff.lines)
                        .frame(maxHeight: 280)
                        .background(palette.codeBackground)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if let input = tool.input, !input.isEmpty {
                                Text("输入")
                                    .font(CodegTheme.micro.weight(.semibold))
                                    .foregroundStyle(palette.textTertiary)
                                BoundedToolText(source: input)
                                    .font(CodegTheme.code)
                                    .foregroundStyle(palette.textSecondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if let output = tool.output, !output.isEmpty {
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
                    }
                    .frame(maxHeight: 240)
                    .background(palette.codeBackground)
                }
            }
        }
    }
}

struct PlanBlock: View {
    @Environment(\.codegPalette) private var palette
    let entries: [PlanEntry]
    @State private var expanded = true

    private var completedCount: Int {
        entries.filter { $0.status == "completed" || $0.status == "done" }.count
    }

    private var activeSummary: String {
        if let active = entries.first(where: { $0.status == "in_progress" }) {
            return active.content
        }
        return entries.last?.content ?? ""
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
                        iconName: "checklist",
                        isRunning: entries.contains { $0.status == "in_progress" }
                    )
                    Text("更新了计划")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.text)
                        .fixedSize(horizontal: true, vertical: false)
                    if !activeSummary.isEmpty {
                        Text(activeSummary)
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                        .rotationEffect(.degrees(expanded ? 0 : -90))
                    Spacer(minLength: 4)
                    Text("\(completedCount)/\(entries.count)")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.textTertiary)
                }
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                        let isDone = entry.status == "completed" || entry.status == "done"
                        let isRunning = entry.status == "in_progress"
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: symbol(entry.status))
                                .font(.system(size: 13, weight: isRunning ? .semibold : .regular))
                                .foregroundStyle(iconColor(entry.status))
                                .padding(.top, 1.5)
                            Text(entry.content)
                                .font(.system(size: 13.5, weight: isRunning ? .semibold : .regular))
                                .foregroundStyle(isDone ? palette.textSecondary : palette.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.leading, 30)
                .padding(.top, 4)
                .padding(.bottom, 6)
            }
        }
    }

    private func symbol(_ status: String?) -> String {
        switch status {
        case "completed", "done": return "checkmark.circle"
        case "in_progress": return "record.circle"
        case "failed": return "xmark.circle"
        case "skipped", "cancelled": return "minus.circle"
        default: return "circle.dashed"
        }
    }

    private func iconColor(_ status: String?) -> Color {
        switch status {
        case "completed", "done": return palette.success
        case "in_progress": return palette.accent
        case "failed": return palette.destructive
        default: return palette.textTertiary
        }
    }
}

extension View {
    func chatPhotoCover(_ gallery: Binding<ImageGalleryPayload?>) -> some View {
        photoOverlay(item: gallery) { payload in
            Group {
                if payload.images.count == 1, let only = payload.images.first {
                    ImageAttachmentLightbox(image: only, title: payload.titles.first ?? "图片",
                                            onClose: { gallery.wrappedValue = nil })
                } else {
                    ImageGalleryLightbox(images: payload.images, titles: payload.titles, initialIndex: payload.initialIndex,
                                         onClose: { gallery.wrappedValue = nil })
                }
            }
            .environment(\.photoOrigin, payload.origin)
        }
    }
}

struct GalleryButton<Label: View>: View {
    @Environment(\.messageActions) private var actions
    let items: [ImagePieceData]
    var fittedSize: CGSize?
    @State private var origin = PhotoOrigin()
    @ViewBuilder let label: () -> Label
    @State private var loading = false
    @State private var gallery: ImageGalleryPayload?

    var body: some View {
        Button { loading = true } label: {
            label().contentShape(RoundedRectangle(cornerRadius: items.count > 1 ? 16 : 14))
        }
            .photoSource(origin, radius: items.count > 1 ? 16 : 14, fit: fittedSize, stack: items.count > 1)
            .buttonStyle(.plain)
            .disabled(loading)
            .overlay { if loading { ProgressView() } }
            .task(id: loading) {
                guard loading else { return }
                let payload = await ChatImages.shared.originals(items)
                guard !Task.isCancelled else { return }
                loading = false
                guard var payload else { return }
                payload.origin = origin.capture()
                PhotoOrigin.present {
                    if let open = actions.onOpenImages { open(payload) }
                    else { gallery = payload }
                }
            }
            .onDisappear { loading = false }
            .chatPhotoCover($gallery)
    }
}

struct BlockImage: View {
    @Environment(\.codegPalette) private var palette
    private let item: ImagePieceData
    @State private var preview: UIImage?

    init(data: String? = nil, rawData: Data? = nil, mimeType: String?, uri: String? = nil) {
        item = ImagePieceData(id: "single", data: data, rawData: rawData, mimeType: mimeType, uri: uri)
    }

    var body: some View {
        Group {
            if let preview {
                GalleryButton(items: [item], fittedSize: preview.size) {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 260, maxHeight: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(palette.borderStrong, lineWidth: 0.5))
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            } else {
                Label(item.caption, systemImage: "photo")
                    .font(CodegTheme.secondary)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(2)
            }
        }
        .task(id: item) {
            let result = await ChatImages.shared.thumbnail(item)
            if !Task.isCancelled { preview = result }
        }
    }
}

/// Pure geometry model for unidirectional right-peeking photo stacks:
/// cover sits upright at index 0, rear cards fan progressively to the right with
/// gentle same-direction clockwise rotation (never alternating left/right).
struct PhotoStackCardMetrics: Equatable {
    static let cardWidth: CGFloat = 196
    static let cardHeight: CGFloat = 160
    static let maxVisibleCards: Int = 3

    let index: Int
    let angleDegrees: Double
    let xOffset: CGFloat
    let yOffset: CGFloat
    let scale: CGFloat
    let opacity: Double

    static func metrics(for index: Int) -> PhotoStackCardMetrics {
        switch index {
        case 0:
            return PhotoStackCardMetrics(
                index: 0,
                angleDegrees: 0,
                xOffset: 0,
                yOffset: 0,
                scale: 1.0,
                opacity: 1.0
            )
        case 1:
            return PhotoStackCardMetrics(
                index: 1,
                angleDegrees: 3.5,
                xOffset: 20,
                yOffset: 2,
                scale: 0.95,
                opacity: 0.96
            )
        default:
            return PhotoStackCardMetrics(
                index: index,
                angleDegrees: 7.0,
                xOffset: 38,
                yOffset: 4,
                scale: 0.90,
                opacity: 0.90
            )
        }
    }

    static func containerSize(visibleCount: Int) -> CGSize {
        let clamped = max(1, min(visibleCount, maxVisibleCards))
        let maxOffset = metrics(for: clamped - 1).xOffset
        let trailingSafety: CGFloat = clamped > 1 ? 18 : 0
        let verticalSafety: CGFloat = clamped > 1 ? 24 : 8
        return CGSize(
            width: cardWidth + maxOffset + trailingSafety,
            height: cardHeight + verticalSafety
        )
    }
}

/// Physical stacked photo deck for turns with 2+ images; tapping opens a full-screen
/// swipeable gallery where each photo supports pinch-to-zoom and direct thumbnail selection.
struct PhotoStackView: View {
    @Environment(\.codegPalette) private var palette
    let items: [ImagePieceData]
    var alignment: HorizontalAlignment = .trailing
    @State private var previews: [UIImage] = []

    var body: some View {
        let deckSize = PhotoStackCardMetrics.containerSize(visibleCount: items.count)
        GalleryButton(items: items) {
            if previews.isEmpty {
                Label("\(items.count) 张图片", systemImage: "photo.on.rectangle.angled")
                    .font(CodegTheme.secondary)
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: deckSize.width, height: deckSize.height)
            } else {
                ZStack(alignment: .leading) {
                    ForEach(Array(previews.enumerated().reversed()), id: \.offset) { idx, entry in
                        let card = PhotoStackCardMetrics.metrics(for: idx)

                        Image(uiImage: entry)
                            .resizable()
                            .scaledToFill()
                            .frame(width: PhotoStackCardMetrics.cardWidth, height: PhotoStackCardMetrics.cardHeight)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(idx == 0 ? palette.borderStrong : palette.border, lineWidth: idx == 0 ? 1.0 : 0.7)
                            )
                            .shadow(color: .black.opacity(idx == 0 ? 0.28 : 0.16), radius: idx == 0 ? 8 : 4, y: idx == 0 ? 4 : 2)
                            .opacity(card.opacity)
                            .scaleEffect(card.scale)
                            .rotationEffect(.degrees(card.angleDegrees))
                            .offset(x: card.xOffset, y: card.yOffset)
                    }

                    // Count badge pinned to bottom-right of the upright cover card
                    HStack(spacing: 4) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 11, weight: .semibold))
                        Text("\(items.count) 张")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.68), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.22), lineWidth: 0.5))
                    .padding(10)
                    .frame(
                        width: PhotoStackCardMetrics.cardWidth,
                        height: PhotoStackCardMetrics.cardHeight,
                        alignment: .bottomTrailing
                    )
                }
                .frame(width: deckSize.width, height: deckSize.height, alignment: .leading)
                .contentShape(Rectangle())
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment == .trailing ? .trailing : .leading)
        .task(id: items) {
            var images: [UIImage] = []
            for item in ChatImages.previewItems(items) {
                if let image = await ChatImages.shared.thumbnail(item) { images.append(image) }
                guard !Task.isCancelled else { return }
            }
            previews = images
        }
    }
}

/// Full-screen paged photo gallery with per-photo multi-finger pinch zoom, optional per-image annotation editing, and bottom thumbnail strip.
struct ImageGalleryLightbox: View {
    let images: [UIImage]
    let titles: [String]
    let initialIndex: Int
    var onPage: ((Int) -> Void)?
    var onEditImageAt: ((_ index: Int, _ editedImage: UIImage) -> Void)?
    var onDeleteImageAt: ((Int) -> Void)?
    var onClose: () -> Void

    @State private var currentIndex: Int
    @State private var activeImages: [UIImage]
    @State private var showEditor = false

    init(
        images: [UIImage],
        titles: [String],
        initialIndex: Int = 0,
        onPage: ((Int) -> Void)? = nil,
        onEditImageAt: ((_ index: Int, _ editedImage: UIImage) -> Void)? = nil,
        onDeleteImageAt: ((Int) -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.images = images
        self.titles = titles
        let clamped = images.isEmpty ? 0 : max(0, min(initialIndex, images.count - 1))
        self.initialIndex = clamped
        self.onPage = onPage
        self.onEditImageAt = onEditImageAt
        self.onDeleteImageAt = onDeleteImageAt
        self.onClose = onClose
        self._currentIndex = State(initialValue: clamped)
        self._activeImages = State(initialValue: images)
    }

    var body: some View {
        if activeImages.indices.contains(currentIndex) {
            PhotoBrowserView(images: activeImages, currentIndex: $currentIndex, onClose: onClose) { close in
                galleryTopBar(close: close)
            } bottomChrome: { _ in
                galleryBottomStrip
            }
            .ignoresSafeArea()
            .onChange(of: currentIndex) { _, index in onPage?(index) }
            .fullScreenCover(isPresented: $showEditor) {
                if activeImages.indices.contains(currentIndex) {
                    let targetIdx = currentIndex
                    ImageAnnotationEditorSheet(
                        sourceImage: activeImages[targetIdx],
                        onSave: { edited in
                            if activeImages.indices.contains(targetIdx) {
                                activeImages[targetIdx] = edited
                            }
                            showEditor = false
                            onEditImageAt?(targetIdx, edited)
                        },
                        onCancel: {
                            showEditor = false
                        }
                    )
                }
            }
        }
    }

    private func galleryTopBar(close: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(.white.opacity(0.16), in: Circle())
            }

            Spacer()

            if activeImages.count > 1 {
                Text("\(min(currentIndex + 1, activeImages.count)) / \(activeImages.count)")
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.white.opacity(0.14), in: Capsule())
            } else if let title = titles.first, !title.isEmpty {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
            }

            Spacer()

            if let onDeleteImageAt, activeImages.indices.contains(currentIndex) {
                Button { onDeleteImageAt(currentIndex) } label: {
                    Image(systemName: "trash").font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white).frame(width: 40, height: 40)
                        .background(.white.opacity(0.16), in: Circle())
                }
                .accessibilityLabel("移除当前图片")
                .accessibilityIdentifier("draft.deletePhoto")
            }
            if onEditImageAt != nil, activeImages.indices.contains(currentIndex) {
                Button {
                    showEditor = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "pencil.tip.crop.circle")
                            .font(.system(size: 14, weight: .semibold))
                        Text("编辑")
                            .font(.system(size: 13.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(.white.opacity(0.18), in: Capsule())
                }
            } else {
                Color.clear.frame(width: 38, height: 38)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var galleryBottomStrip: some View {
        if activeImages.count > 1 {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(activeImages.enumerated()), id: \.offset) { idx, img in
                            Button {
                                currentIndex = idx
                            } label: {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 48, height: 48)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(idx == currentIndex ? Color.white : Color.white.opacity(0.25), lineWidth: idx == currentIndex ? 2 : 0.7)
                                    )
                                    .opacity(idx == currentIndex ? 1.0 : 0.58)
                            }
                            .id(idx)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                .background(.black.opacity(0.52))
                .onChange(of: currentIndex) { _, next in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(next, anchor: .center)
                    }
                }
            }
        }
    }

}
