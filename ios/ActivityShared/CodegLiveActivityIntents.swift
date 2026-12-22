import AppIntents
import Foundation

/// Host-app dispatcher invoked by `LiveActivityIntent` actions executed inside the main app process.
@MainActor
enum CodegLiveActivityActionBridge {
    static var onIslandAction: ((String, String, String, String, String) async -> Void)?
    static var onRespondPermission: ((_ serverId: String, _ connectionId: String, _ requestId: String, _ optionId: String) async -> Void)?
}

@available(iOS 17.0, *)
struct CodegQuickPermissionIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "回复权限确认"
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Server ID")
    var serverId: String

    @Parameter(title: "Connection ID")
    var connectionId: String

    @Parameter(title: "Request ID")
    var requestId: String

    @Parameter(title: "Option ID")
    var optionId: String

    init() {
        self.serverId = ""
        self.connectionId = ""
        self.requestId = ""
        self.optionId = ""
    }

    init(serverId: String, connectionId: String, requestId: String, optionId: String) {
        self.serverId = serverId
        self.connectionId = connectionId
        self.requestId = requestId
        self.optionId = optionId
    }

    func perform() async throws -> some IntentResult {
        guard !serverId.isEmpty, !connectionId.isEmpty, !requestId.isEmpty, !optionId.isEmpty else {
            return .result()
        }
        let handler = await MainActor.run { CodegLiveActivityActionBridge.onRespondPermission }
        await handler?(serverId, connectionId, requestId, optionId)
        return .result()
    }
}

struct IslandActionIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "回答选择题"
    static var openAppWhenRun = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "服务器") var server: String
    @Parameter(title: "会话") var session: String
    @Parameter(title: "连接") var connection: String
    @Parameter(title: "操作") var action: String
    @Parameter(title: "请求") var request: String

    init() { server = ""; session = ""; connection = ""; action = ""; request = "" }
    init(_ attrs: CodegActivityAttributes, _ connection: String, _ action: String, _ request: String) {
        server = attrs.serverId
        session = attrs.sessionId
        self.connection = connection
        self.action = action
        self.request = request
    }
    func perform() async throws -> some IntentResult {
        let handler = await MainActor.run { CodegLiveActivityActionBridge.onIslandAction }
        await handler?(server, session, connection, action, request)
        return .result()
    }
}
