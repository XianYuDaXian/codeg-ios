import Foundation

/// Workspace broadcasts are independent of the attached chat's subscription and sequence.
enum ConversationChange: Equatable {
    case upsert(DbConversationSummary)
    case status(Int, String)
    case activity(Int, String)
    case deleted(Int)
    case sourceChanged(ConversationSource)
    case sourcesChanged
    case reload

    init?(frame: [String: Any]) {
        let channel = frame["channel"] as? String
        if channel == "folder://changed" || channel == "conversations://bulk-changed" {
            self = .reload
            return
        }
        if channel == "sources-changed" {
            self = .sourcesChanged
            return
        }
        if channel == "conversation-source-changed", let payload = frame["payload"] as? [String: Any] {
            guard JSONSerialization.isValidJSONObject(payload),
                  let data = try? JSONSerialization.data(withJSONObject: payload),
                  let source = try? CodegJSON.plainDecoder.decode(ConversationSource.self, from: data) else {
                return nil
            }
            self = .sourceChanged(source)
            return
        }
        if channel == "conversation://activity", let payload = frame["payload"] as? [String: Any] {
            guard let id = payload["id"] as? Int,
                  let lastUsedAt = payload["last_used_at"] as? String, !lastUsedAt.isEmpty else { return nil }
            self = .activity(id, lastUsedAt)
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
    func apply(to rows: inout [DbConversationSummary], now: Date = Date()) -> Bool {
        switch self {
        case .upsert(let row):
            if let index = rows.firstIndex(where: { $0.id == row.id }) { rows[index] = row }
            else { rows.insert(row, at: 0) }
        case .status(let id, let status):
            guard let index = rows.firstIndex(where: { $0.id == id }) else { return false }
            rows[index].status = status
            let stamp = ChineseTime.formatISO8601(now)
            if let existing = ChineseTime.parseDate(rows[index].updatedAt) {
                if now >= existing { rows[index].updatedAt = stamp }
            } else {
                rows[index].updatedAt = stamp
            }
        case .activity(let id, let lastUsedAt):
            guard let index = rows.firstIndex(where: { $0.id == id }) else { return true }
            if let incoming = ChineseTime.parseDate(lastUsedAt),
               let existing = ChineseTime.parseDate(rows[index].updatedAt) {
                if incoming > existing { rows[index].updatedAt = lastUsedAt }
            } else {
                rows[index].updatedAt = lastUsedAt
            }
        case .deleted(let id): rows.removeAll { $0.id == id }
        case .sourceChanged, .sourcesChanged: return true
        case .reload: return false
        }
        return true
    }
}

/// Protects fresh local turn start/end transitions from being overwritten by a
/// slightly stale HTTP conversation list snapshot while backend persistence settles.
struct WorkspaceStatusGrace {
    struct Entry: Equatable {
        let status: String
        let until: Date
    }

    private var entries: [Int: Entry] = [:]

    mutating func record(id: Int, status: String, now: Date = Date(), duration: TimeInterval = 2.5) {
        entries[id] = Entry(status: status, until: now.addingTimeInterval(duration))
    }

    mutating func clear(id: Int) {
        entries.removeValue(forKey: id)
    }

    mutating func removeAll() {
        entries.removeAll()
    }

    /// Reconciles an incoming HTTP snapshot against unexpired local transitions.
    /// Returns true if any row was held against a stale snapshot and needs a follow-up check.
    mutating func reconcile(
        _ rows: inout [DbConversationSummary],
        now: Date = Date(),
        isLocallyPrompting: (Int) -> Bool?
    ) -> Bool {
        entries = entries.filter { $0.value.until > now }
        guard !entries.isEmpty else { return false }
        var needsFollowup = false
        for index in rows.indices {
            let id = rows[index].id
            guard let entry = entries[id] else { continue }
            let serverStatus = rows[index].status
            if serverStatus == entry.status {
                entries.removeValue(forKey: id)
                continue
            }
            if entry.status == "in_progress" {
                if isLocallyPrompting(id) == true {
                    rows[index].status = entry.status
                    needsFollowup = true
                } else {
                    entries.removeValue(forKey: id)
                }
            } else if serverStatus == "in_progress" {
                if isLocallyPrompting(id) != true {
                    rows[index].status = entry.status
                    needsFollowup = true
                } else {
                    entries.removeValue(forKey: id)
                }
            } else {
                entries.removeValue(forKey: id)
            }
        }
        return needsFollowup
    }
}
