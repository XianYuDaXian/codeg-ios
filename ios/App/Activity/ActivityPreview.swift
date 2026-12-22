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

    func accepts(_ candidate: String) -> Bool { !selected || key == candidate }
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

enum ActivityPreview {
    static func shouldExpand(state: String, newTurn: Bool, newCommand: Bool, elapsed: TimeInterval) -> Bool {
        guard state == CodegActivityState.running else { return false }
        return newTurn || (newCommand && elapsed >= 12) || elapsed >= 30
    }
    static func command(in blocks: [LiveBlock]) -> String? {
        for block in blocks.reversed() {
            guard case .toolCall(let tool) = block.kind,
                  !["completed", "failed", "cancelled", "canceled", "done", "success", "stopped"].contains(tool.status),
                  let input = tool.rawInput, let description = description(in: input) else { continue }
            return description
        }
        return nil
    }

    /// Only expose the human-readable description on the lock screen, never the shell payload.
    private static func description(in input: String) -> String? {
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
        for line in tail.split(whereSeparator: \.isNewline).reversed() {
            let text = CodegPlainText.cleanSummary(String(line), maxChars: 512)
            if !text.isEmpty { return String(text.suffix(limit)) }
        }
        return ""
    }
}
