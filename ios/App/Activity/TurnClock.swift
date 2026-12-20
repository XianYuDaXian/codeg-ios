import Foundation

/// A reattach, permission request or new connection can change IDs mid-turn.
/// Only a confirmed new prompt may move an active clock forward.
enum TurnClock {
    static func resolve(previous: Int64?, incoming: Int64?, now: Int64, newTurn: Bool = false) -> Int64 {
        let current = incoming.flatMap { $0 > 0 ? min($0, now) : nil } ?? now
        guard !newTurn, let previous, previous > 0 else { return current }
        return min(previous, current)
    }
}
