import ActivityKit
import Foundation

/// Live Activity content shared by the host app and the widget extension.
struct CodegActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var turnId: String
        var activityState: String
        var updatedAt: Double
        var sessionTitle: String
        var agentName: String
        var phaseLabel: String
        var summaryText: String
        var pendingActionTitle: String?
        var pendingRequestId: String?
        var pendingAllowOptionId: String?
        var pendingDenyOptionId: String?
        var connectionId: String?

        init(
            turnId: String,
            activityState: String,
            updatedAt: Double,
            sessionTitle: String = "Codeg",
            agentName: String = "",
            phaseLabel: String = "",
            summaryText: String = "",
            pendingActionTitle: String? = nil,
            pendingRequestId: String? = nil,
            pendingAllowOptionId: String? = nil,
            pendingDenyOptionId: String? = nil,
            connectionId: String? = nil
        ) {
            self.turnId = turnId
            self.activityState = activityState
            self.updatedAt = updatedAt
            self.sessionTitle = sessionTitle
            self.agentName = agentName
            self.phaseLabel = phaseLabel
            self.summaryText = summaryText
            self.pendingActionTitle = pendingActionTitle
            self.pendingRequestId = pendingRequestId
            self.pendingAllowOptionId = pendingAllowOptionId
            self.pendingDenyOptionId = pendingDenyOptionId
            self.connectionId = connectionId
        }
    }

    var sessionId: String
    var serverId: String
}

enum CodegActivityState {
    static let running = "running"
    static let waiting = "waiting"
    static let completed = "completed"
    static let failed = "failed"
    static let cancelled = "cancelled"

    static let all: Set<String> = [
        running, waiting, completed, failed, cancelled,
    ]

    static func isTerminal(_ state: String) -> Bool {
        state == completed || state == failed || state == cancelled
    }

    static func title(for state: String) -> String {
        switch state {
        case waiting: return "等待你的确认"
        case completed: return "回复已完成"
        case failed: return "任务执行失败"
        case cancelled: return "任务已取消"
        default: return "正在处理中"
        }
    }

    static func compact(for state: String) -> String {
        switch state {
        case waiting: return "待确认"
        case completed: return "已完成"
        case failed: return "失败"
        case cancelled: return "已停"
        default: return "运行中"
        }
    }

    static func symbol(for state: String) -> String {
        switch state {
        case waiting: return "exclamationmark.bubble.fill"
        case completed: return "checkmark.circle.fill"
        case failed: return "xmark.octagon.fill"
        case cancelled: return "stop.circle.fill"
        default: return "sparkles"
        }
    }
}

struct CodegActivityTarget: Equatable {
    var sessionId: String
    var serverId: String
    var turnId: String?
    var action: String?
}

/// `codeg://session/<sessionId>?serverId=<uuid>&turnId=...&action=compose|voice`
enum CodegActivityLink {
    static func url(
        sessionId: String,
        serverId: String,
        turnId: String?,
        action: String? = nil
    ) -> URL? {
        guard isSessionToken(sessionId), UUID(uuidString: serverId) != nil else {
            return nil
        }
        var components = URLComponents()
        components.scheme = "codeg"
        components.host = "session"
        components.path = "/" + sessionId
        var items = [URLQueryItem(name: "serverId", value: serverId)]
        if let turnId, isSessionToken(turnId) {
            items.append(URLQueryItem(name: "turnId", value: turnId))
        }
        if let action, !action.isEmpty {
            items.append(URLQueryItem(name: "action", value: action))
        }
        components.queryItems = items
        return components.url
    }

    static func parse(_ url: URL) -> CodegActivityTarget? {
        guard url.scheme?.lowercased() == "codeg" else { return nil }
        guard url.host?.lowercased() == "session" else { return nil }
        let sessionId = String(url.path.drop(while: { $0 == "/" }))
        guard isSessionToken(sessionId), !sessionId.contains("/") else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let serverId = components.queryItems?.first(where: { $0.name == "serverId" })?.value
        guard let serverId, UUID(uuidString: serverId) != nil else { return nil }
        let turnId = components.queryItems?.first(where: { $0.name == "turnId" })?.value
        let turn = turnId.flatMap { isSessionToken($0) ? $0 : nil }
        let action = components.queryItems?.first(where: { $0.name == "action" })?.value
        return CodegActivityTarget(sessionId: sessionId, serverId: serverId, turnId: turn, action: action)
    }

    static func isSessionToken(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 256, !value.contains("/") else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            scalar.value > 32 && scalar.value != 0x7f && scalar != "?" && scalar != "#"
        }
    }
}
