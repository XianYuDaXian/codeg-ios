import Foundation

struct OlderTurnsPage: Decodable {
    let turns: [MessageTurn]
    let turnsOffset: Int
    let prefixHash: String
    let prefixHashBeforeIndex: String
}

// A cache belongs to one authenticated CodegClient. Keep only confirmed HTTP
// history; optimistic messages, live overlays and connection state are separate.
final class HistoryWindow {
    static func key(server: UUID, conversation: Int) -> NSString { "\(server):\(conversation)" as NSString }
    static let coldStart = 2
    static let initial = 6
    let turns: [MessageTurn]
    /// 与 `turns` 对齐的智能体标识列表（单智能体会话为空）。
    let turnAgents: [String]
    let offset: Int
    /// 整个会话的历史总消息数（允许当前窗口位于会话中部，后方仍有较新历史）。
    let turnsTotal: Int
    let hash: String?
    var outline: [MessageTurn] = []
    let externalId: String?
    let validatedAt: Date
    let bytes: Int
    /// 当前窗口右边界（不含）。
    var endOffset: Int { offset + turns.count }
    /// 窗口之后是否还有尚未加载的较新消息。
    var hasNewer: Bool { endOffset < turnsTotal }
    var total: Int { turnsTotal }
    var refreshIndex: Int? {
        guard !hasNewer, hash != nil, turns.count > 4, turns.count < 80,
              Date().timeIntervalSince(validatedAt) < 120 else { return nil }
        return endOffset - 4
    }

    init(detail: DbConversationDetail, bytes: Int, base: HistoryWindow? = nil) {
        let start = detail.turnsOffset ?? 0
        offset = base?.offset ?? start
        hash = base?.hash ?? detail.prefixHash
        externalId = detail.summary.externalId
        validatedAt = base?.validatedAt ?? Date()
        if let base {
            let keepCount = max(0, start - base.offset)
            turns = Array(base.turns.prefix(keepCount)) + detail.turns
            if base.turnAgents.count == base.turns.count && detail.turnAgents.count == detail.turns.count {
                turnAgents = Array(base.turnAgents.prefix(keepCount)) + detail.turnAgents
            } else if detail.turnAgents.count == detail.turns.count {
                turnAgents = Array(repeating: detail.summary.agentType, count: keepCount) + detail.turnAgents
            } else {
                turnAgents = []
            }
            self.bytes = base.bytes + bytes
        } else {
            turns = detail.turns
            turnAgents = detail.turnAgents.count == detail.turns.count ? detail.turnAgents : []
            self.bytes = bytes
        }
        turnsTotal = max(detail.turnsTotal ?? (start + detail.turns.count), offset + turns.count)
    }

    func accepts(_ detail: DbConversationDetail, at index: Int) -> Bool {
        guard !hasNewer, detail.turnsOffset == index, index >= offset, index <= endOffset,
              detail.turnsTotal == index + detail.turns.count,
              index + detail.turns.count >= endOffset, externalId == detail.summary.externalId,
              let hash, let seam = detail.prefixHash else { return false }
        return Self.extend(hash, with: turns.prefix(index - offset)) == seam
    }

    // Mirrors turn_window::prefix_fingerprint (role tag and little-endian milliseconds).
    static func extend(_ seed: String, with turns: ArraySlice<MessageTurn>) -> String? {
        guard var hash = UInt64(seed, radix: 16) else { return nil }
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let whole = ISO8601DateFormatter()
        for turn in turns {
            guard let stamp = turn.timestamp, let date = precise.date(from: stamp) ?? whole.date(from: stamp) else { return nil }
            let role: UInt64
            switch turn.role {
            case "user": role = 0
            case "assistant": role = 1
            case "system": role = 2
            default: return nil
            }
            hash = (hash ^ role) &* 0x100000001b3
            let millis = Int64((date.timeIntervalSince1970 * 1000).rounded()).littleEndian
            withUnsafeBytes(of: millis) { bytes in
                for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
            }
        }
        return String(format: "%016llx", hash)
    }
}

// Only automatic opens consult this marker. A manual retry gets its own ticket.
struct ChatOpenMarker {
    private let key: String
    private let defaults: UserDefaults

    init(server: UUID, defaults: UserDefaults = .standard) {
        key = "codeg.ios.opening.\(server.uuidString)"
        self.defaults = defaults
    }

    func interrupted(_ id: Int) -> Bool {
        defaults.string(forKey: key)?.hasPrefix("\(id):") == true
    }

    func begin(_ id: Int) -> String {
        let ticket = "\(id):\(UUID().uuidString)"
        defaults.set(ticket, forKey: key)
        return ticket
    }

    func finish(_ ticket: String) {
        if defaults.string(forKey: key) == ticket { defaults.removeObject(forKey: key) }
    }
}
