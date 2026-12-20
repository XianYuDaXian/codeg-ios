import Foundation

/// Workspace broadcasts are independent of the attached chat's subscription and sequence.
enum ConversationChange: Equatable {
    case upsert(DbConversationSummary)
    case status(Int, String)
    case deleted(Int)
    case reload

    init?(frame: [String: Any]) {
        let channel = frame["channel"] as? String
        if channel == "folder://changed" || channel == "conversations://bulk-changed" {
            self = .reload
            return
        }
        guard channel == "conversation://changed", let payload = frame["payload"] as? [String: Any] else { return nil }
        switch payload["kind"] as? String {
        case "upsert":
            guard let raw = payload["summary"] as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: raw),
                  let row = try? CodegJSON.decode(DbConversationSummary.self, from: data) else {
                self = .reload
                return
            }
            self = .upsert(row)
        case "status":
            guard let id = payload["id"] as? Int, let status = payload["status"] as? String else { return nil }
            self = .status(id, status)
        case "deleted":
            guard let id = payload["id"] as? Int else { return nil }
            self = .deleted(id)
        default: return nil
        }
    }

    /// Return false if the event needs a fresh listing to resolve.
    func apply(to rows: inout [DbConversationSummary]) -> Bool {
        switch self {
        case .upsert(let row):
            if let index = rows.firstIndex(where: { $0.id == row.id }) { rows[index] = row }
            else { rows.insert(row, at: 0) }
        case .status(let id, let status):
            guard let index = rows.firstIndex(where: { $0.id == id }) else { return false }
            rows[index].status = status
        case .deleted(let id): rows.removeAll { $0.id == id }
        case .reload: return false
        }
        return true
    }
}
