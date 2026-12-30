import Foundation

/// A single row rendered in the chat transcript.
/// Consecutive assistant sub-turns belonging to the same round are collapsed into one `DisplayTurn`
/// while preserving raw `memberIds` for navigation, checks, and fork/rewind targeting.
struct DisplayTurn: Identifiable, Equatable {
    let turn: MessageTurn
    let memberIds: [String]
    /// Trailing member's plain text when multiple sub-turns were merged, used as a fallback
    /// for legacy message-check fingerprints created against an unmerged sub-turn.
    let lastMemberPlainText: String?

    var id: String { turn.id }
}

enum TurnDisplayGrouper {
    static func group(_ turns: [MessageTurn]) -> [DisplayTurn] {
        group(turns[...])
    }

    static func group(_ turns: ArraySlice<MessageTurn>) -> [DisplayTurn] {
        guard !turns.isEmpty else { return [] }
        var result: [DisplayTurn] = []
        result.reserveCapacity(turns.count)

        var pendingAssistant: [MessageTurn] = []

        func flushAssistant() {
            guard !pendingAssistant.isEmpty else { return }
            if pendingAssistant.count == 1, let only = pendingAssistant.first {
                result.append(DisplayTurn(turn: only, memberIds: [only.id], lastMemberPlainText: nil))
            } else {
                result.append(mergeAssistantRun(pendingAssistant))
            }
            pendingAssistant.removeAll(keepingCapacity: true)
        }

        for turn in turns {
            if turn.role == "assistant" {
                pendingAssistant.append(turn)
            } else {
                flushAssistant()
                result.append(DisplayTurn(turn: turn, memberIds: [turn.id], lastMemberPlainText: nil))
            }
        }
        flushAssistant()
        return result
    }

    private static func mergeAssistantRun(_ run: [MessageTurn]) -> DisplayTurn {
        let first = run[0]
        let last = run[run.count - 1]

        var mergedBlocks: [ContentBlock] = []
        mergedBlocks.reserveCapacity(run.reduce(0) { $0 + $1.blocks.count })

        var totalDuration = 0
        var hasDuration = false
        var mergedUsage: TurnUsage?
        var latestModel: String?
        var latestCompletedAt: String?
        var memberIds: [String] = []
        memberIds.reserveCapacity(run.count)

        for item in run {
            memberIds.append(item.id)
            mergedBlocks.append(contentsOf: item.blocks)
            if let dur = item.durationMs, dur > 0 {
                totalDuration += dur
                hasDuration = true
            }
            if let usage = item.usage, usage.hasCounts {
                mergedUsage = mergedUsage?.adding(usage) ?? usage
            }
            if let model = item.model, !model.isEmpty {
                latestModel = model
            }
            if let stamp = item.completedAt ?? item.timestamp, !stamp.isEmpty {
                latestCompletedAt = stamp
            }
        }

        let lastText = extractPlainText(last.blocks)
        let merged = MessageTurn(
            id: first.id,
            role: "assistant",
            blocks: mergedBlocks,
            timestamp: first.timestamp,
            model: latestModel,
            durationMs: hasDuration ? totalDuration : nil,
            completedAt: latestCompletedAt ?? first.completedAt ?? first.timestamp,
            sourceTurnId: last.actionTurnId,
            usage: mergedUsage,
            keysmithSpans: nil
        )
        return DisplayTurn(
            turn: merged,
            memberIds: memberIds,
            lastMemberPlainText: lastText.isEmpty ? nil : lastText
        )
    }

    private static func extractPlainText(_ blocks: [ContentBlock]) -> String {
        blocks.compactMap { block in
            if case .text(let text) = block, !text.isEmpty { return text }
            return nil
        }.joined(separator: "\n")
    }
}