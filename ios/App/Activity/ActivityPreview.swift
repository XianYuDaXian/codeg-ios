import Foundation

/// A blank draft has an explicit empty selection; it must not adopt another session's island.
struct ActivityFocus {
    private var selected = false
    private var key: String?

    mutating func select(_ next: String?) -> Bool {
        guard !selected || next != key else { return false }
        selected = true
        key = next
        return true
    }

    private var retained: Set<String> = []
    mutating func retain(_ key: String) { retained.insert(key) }
    mutating func release(_ key: String) { retained.remove(key) }
    func accepts(_ candidate: String) -> Bool { !selected || key == candidate || retained.contains(candidate) }
}

struct ActivityRefreshPhase: Equatable {
    let state: String
    let label: String
    let command: String?

    func delay(after previous: Self?, elapsed: TimeInterval, newTurn: Bool) -> TimeInterval {
        guard state == CodegActivityState.running, !newTurn, previous == self else { return 0 }
        return max(0, 1 - max(0, elapsed))
    }
}

/// Monotonically ranks concurrent Live Activities so newly started activities,
/// user-interaction requests, and newly arrived replies float to the top of the
/// Lock Screen stack and primary Dynamic Island instead of freezing in creation order.
struct ActivityRelevanceRanker {
    private struct Entry {
        var score: Double
        var turnId: String
        var state: String
        var pendingRequestId: String?
        var replyStepId: Int?
        var isReplying: Bool
        var hasFinalSummary: Bool
    }

    private var nextRank: Double = 10
    private var entries: [String: Entry] = [:]

    mutating func score(
        for key: String,
        state: CodegActivityAttributes.ContentState,
        newTurn: Bool = false
    ) -> Double {
        let normalizedReq = state.pendingRequestId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastReplyStepId: Int? = {
            guard state.activityState == CodegActivityState.running,
                  let last = state.detail?.steps?.last,
                  last.label == "回复" else { return nil }
            return last.id
        }()
        let isReplying: Bool = {
            guard state.activityState == CodegActivityState.running else { return false }
            if let steps = state.detail?.steps, !steps.isEmpty {
                return steps.last?.label == "回复"
            }
            return state.compactPhase == "回复" || state.phaseLabel.contains("回复")
        }()
        let hasFinalSummary = state.activityState == CodegActivityState.completed
            && !state.summaryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        guard var existing = entries[key] else {
            let promoted = allocateRank()
            entries[key] = Entry(
                score: promoted,
                turnId: state.turnId,
                state: state.activityState,
                pendingRequestId: normalizedReq,
                replyStepId: lastReplyStepId,
                isReplying: isReplying,
                hasFinalSummary: hasFinalSummary
            )
            return promoted
        }

        let resumedFromTerminal = CodegActivityState.isTerminal(existing.state)
            && !CodegActivityState.isTerminal(state.activityState)
        let startedNewTurn = newTurn || resumedFromTerminal
            || (!CodegActivityState.isTerminal(state.activityState) && existing.turnId != state.turnId)
        let needsInteraction = state.activityState == CodegActivityState.waiting
            && (existing.state != CodegActivityState.waiting || existing.pendingRequestId != normalizedReq)
        let enteredNewReplyStream = isReplying
            && (!existing.isReplying || (lastReplyStepId != nil && lastReplyStepId != existing.replyStepId))
        let completedWithReply = state.activityState == CodegActivityState.completed
            && (existing.state != CodegActivityState.completed || (!existing.hasFinalSummary && hasFinalSummary))
        let newlyFailed = state.activityState == CodegActivityState.failed
            && existing.state != CodegActivityState.failed

        if startedNewTurn || needsInteraction || enteredNewReplyStream || completedWithReply || newlyFailed {
            existing.score = allocateRank()
        }
        let keepFinalSummary = existing.hasFinalSummary && existing.state == state.activityState && !startedNewTurn
        existing.turnId = state.turnId
        existing.state = state.activityState
        existing.pendingRequestId = normalizedReq
        existing.replyStepId = lastReplyStepId
        existing.isReplying = isReplying
        existing.hasFinalSummary = keepFinalSummary || hasFinalSummary
        entries[key] = existing
        return existing.score
    }

    func currentScore(for key: String) -> Double? {
        entries[key]?.score
    }

    mutating func remove(_ key: String) {
        entries[key] = nil
    }

    mutating func clearEntries() {
        entries.removeAll()
    }

    mutating func reset() {
        nextRank = 10
        entries.removeAll()
    }

    private mutating func allocateRank() -> Double {
        nextRank += 1
        return nextRank
    }
}

enum ActivityPreview {
    static func finalReply(_ blocks: [LiveBlock]) -> String {
        for block in blocks.reversed() {
            switch block.kind {
            case .text(let text):
                let summary = replyExcerpt(text)
                if !summary.isEmpty { return summary }
            case .toolCall, .steering: return ""
            default: continue
            }
        }
        return ""
    }

    static func persistedReply(_ blocks: [ContentBlock]) -> String {
        for block in blocks.reversed() {
            switch block {
            case .text(let text):
                let summary = replyExcerpt(text)
                if !summary.isEmpty { return summary }
            case .toolUse, .toolResult: return ""
            default: continue
            }
        }
        return ""
    }

    static func replyExcerpt(_ text: String) -> String {
        CodegPlainText.cleanSummary(String(text.prefix(600)), maxChars: 150)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func detail(for blocks: [LiveBlock]) -> IslandDetail? {
        guard let last = blocks.last, case .toolCall(let info) = last.kind else { return nil }
        if !info.isError, ToolPlanParser.mayBePlanTool(toolName: info.title, input: info.rawInput),
           case .plan(let entries)? = ToolPlanParser.projecting(blocks).last?.kind {
            return IslandDetail(phase: "计划", tool: ToolPlanParser.summary(entries))
        }
        if ContextCompaction.matches(info.title) {
            return IslandDetail(
                phase: "压缩",
                tool: ContextCompaction.statusText(status: info.status, isError: info.isError)
            )
        }
        let tool = ToolPieceData(id: info.id, name: info.title, kind: info.kind, status: info.status,
                                 input: info.rawInput, output: info.rawOutput ?? info.content, isError: info.isError)
        let desc = ToolStepClassifier.describe(tool)
        let phase: String
        switch desc.kind {
        case .edit, .write: phase = "编辑"
        case .read, .list: phase = "读取"
        case .search, .glob, .webSearch: phase = "搜索"
        default: return nil
        }
        let name = desc.target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("\n"), !name.contains("{") else { return nil }
        return IslandDetail(phase: phase, tool: String(name.suffix(96)),
                            additions: desc.diff?.additions, deletions: desc.diff?.deletions)
    }

    static func shouldAlertInteraction(state: String, request: String?,
                                       current: CodegActivityAttributes.ContentState?) -> Bool {
        guard state == CodegActivityState.waiting else { return false }
        return current?.activityState != state || current?.pendingRequestId != request
    }

    static func shouldAlertFinal(_ frame: CodegActivityAttributes.ContentState,
                                 current: CodegActivityAttributes.ContentState?) -> Bool {
        guard frame.activityState == CodegActivityState.completed,
              !frame.summaryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard let current, current.activityState == frame.activityState, current.turnId == frame.turnId else { return true }
        return current.summaryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func command(in blocks: [LiveBlock]) -> String? {
        for block in blocks.reversed() {
            guard case .toolCall(let tool) = block.kind,
                  !ContextCompaction.matches(tool.title),
                  !["completed", "failed", "cancelled", "canceled", "done", "success", "stopped"].contains(tool.status),
                  let input = tool.rawInput, let description = description(in: input) else { continue }
            return description
        }
        return nil
    }

    /// Only expose the human-readable description on the lock screen, never the shell payload.
    static func description(in input: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any] else { return nil }
        for source in [object, object["arguments"] as? [String: Any], object["input"] as? [String: Any]] {
            if let raw = source?["description"] as? String {
                let description = CodegPlainText.cleanSummary(raw, maxChars: 96).trimmingCharacters(in: .whitespacesAndNewlines)
                if !description.isEmpty { return description }
            }
        }
        return nil
    }

    static func latestLine(_ raw: String, limit: Int) -> String {
        // Trim the stream before cleaning it so a long line keeps advancing with each chunk.
        let tail = String(raw.suffix(512))
        let lines = tail.split(whereSeparator: \.isNewline).suffix(4).joined(separator: " ")
        return String(CodegPlainText.cleanSummary(lines, maxChars: 512).suffix(limit))
    }
}
