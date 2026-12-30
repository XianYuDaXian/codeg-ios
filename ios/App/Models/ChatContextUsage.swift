import Combine
import Foundation

/// Isolated observable store so live `usage_update` frames only redraw `ChatContextUsageBar`
/// without invalidating `ChatContent`, `ScrollView`, or live step controls.
final class ChatContextUsageStore: ObservableObject {
    @Published var value = ChatContextUsage()
}

// Decode the same response once; the tail of the transcript isn't a session total.
struct ChatHistoryWithUsage: Decodable {
    let detail: DbConversationDetail
    let stats: ChatUsageStats?

    private enum CodingKeys: String, CodingKey { case sessionStats }

    init(from decoder: Decoder) throws {
        detail = try DbConversationDetail(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        stats = try? container.decode(ChatUsageStats.self, forKey: .sessionStats)
    }
}

struct ChatUsageStats: Decodable, Equatable {
    let contextWindowUsedTokens: Int?
    let contextWindowMaxTokens: Int?
    let contextWindowUsagePercent: Double?
    let totalUsage: TurnUsage?
    let totalTokens: Int?
}

struct ChatLiveUsage: Equatable {
    let used: Int
    let size: Int

    init?(_ payload: [String: Any]?) {
        guard let used = payload?["used"] as? Int, used >= 0,
              let size = payload?["size"] as? Int, size >= 0 else { return nil }
        self.used = used
        self.size = size
    }
}

struct ChatContextUsage: Equatable {
    var stats: ChatUsageStats?
    var live: ChatLiveUsage?
    /// Codeg 模型提供方为该模型配置的上下文窗口，用于修正服务端上报的旧默认值。
    var configuredCapacity: Int?

    func updating(_ envelope: [String: Any]) -> Self {
        guard envelope["type"] as? String == "usage_update",
              let next = ChatLiveUsage(envelope) else { return self }
        // Synthetic local commands can report zero without changing occupancy.
        if next.used == 0, let live, live.used > 0 { return self }
        return Self(stats: stats, live: next, configuredCapacity: configuredCapacity)
    }

    var used: Int? {
        if let live, live.used > 0 { return live.used }
        return stats?.contextWindowUsedTokens
    }

    var capacity: Int? {
        if let configuredCapacity, configuredCapacity > 0 { return configuredCapacity }
        if let live, live.size > 0 { return live.size }
        return stats?.contextWindowMaxTokens
    }

    var percent: Double? {
        if let configuredCapacity, configuredCapacity > 0, let used {
            return min(100, max(0, Double(used) / Double(configuredCapacity) * 100))
        }
        if let live, live.used > 0, live.size > 0 {
            return min(100, Double(live.used) / Double(live.size) * 100)
        }
        if let reported = stats?.contextWindowUsagePercent {
            return min(100, max(0, reported))
        }
        guard let used, let capacity, capacity > 0 else { return nil }
        return min(100, max(0, Double(used) / Double(capacity) * 100))
    }

    var breakdown: TurnUsage? {
        guard let counts = stats?.totalUsage, counts.hasCounts else { return nil }
        return counts
    }

    var total: Int? {
        if let reported = stats?.totalTokens, reported > 0 { return reported }
        guard let counts = breakdown else { return nil }
        return counts.inputTokens + counts.outputTokens + counts.cacheReadInputTokens + counts.cacheCreationInputTokens
    }

    var cachePercent: Double? {
        guard let counts = breakdown else { return nil }
        let cached = counts.cacheReadInputTokens + counts.cacheCreationInputTokens
        guard cached > 0 else { return nil }
        return Double(counts.cacheReadInputTokens) / Double(counts.inputTokens + cached) * 100
    }
}
