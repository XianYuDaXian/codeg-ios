import ActivityKit
import Foundation

/// Live Activity content shared by the app and the widget extension.
///
/// `activityState` is `running`, `waiting`, `completed`, `failed`, or
/// `cancelled`. `updatedAt` is Unix milliseconds. No prompt or reply text:
/// the island only shows the phase.
struct CodegActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var turnId: String
        var activityState: String
        var updatedAt: Double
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
        case waiting: return "Waiting for you"
        case completed: return "Session finished"
        case failed: return "Session failed"
        case cancelled: return "Session cancelled"
        default: return "Session is running"
        }
    }

    static func compact(for state: String) -> String {
        switch state {
        case waiting: return "Wait"
        case completed: return "Done"
        case failed: return "Fail"
        case cancelled: return "Stop"
        default: return "Run"
        }
    }

    static func symbol(for state: String) -> String {
        switch state {
        case waiting: return "questionmark.bubble"
        case completed: return "checkmark"
        case failed: return "exclamationmark"
        case cancelled: return "stop.fill"
        default: return "ellipsis"
        }
    }
}

struct CodegActivityTarget: Equatable {
    var sessionId: String
    var serverId: String
    var turnId: String?
}

/// `codeg://session/<sessionId>?serverId=<uuid>&turnId=...`
///
/// The link carries no token and no permission to run anything.
enum CodegActivityLink {
    static func url(sessionId: String, serverId: String, turnId: String?) -> URL? {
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
        return CodegActivityTarget(sessionId: sessionId, serverId: serverId, turnId: turn)
    }

    static func isSessionToken(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 256, !value.contains("/") else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            scalar.value > 32 && scalar.value != 0x7f && scalar != "?" && scalar != "#"
        }
    }
}
