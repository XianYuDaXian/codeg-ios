import AppIntents
import Foundation

/// Host-app dispatcher invoked by `LiveActivityIntent` actions executed inside the main app process.
@MainActor
enum CodegLiveActivityActionBridge {
    static var onIslandAction: ((String, String, String, String, String) async -> Void)?
    static var onLabAction: ((Bool) -> Void)?
    static var onRespondPermission: ((_ serverId: String, _ connectionId: String, _ requestId: String, _ optionId: String) async -> Void)?
    static var onCancel: ((_ serverId: String, _ connectionId: String) async -> Void)?
    static var onQuickPrompt: ((_ serverId: String, _ sessionId: String, _ connectionId: String, _ text: String) async -> Void)?
    static var onToggleVoice: ((_ serverId: String, _ sessionId: String, _ connectionId: String) async -> Void)?
}

struct IslandLabIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "灵动岛测试"
    @Parameter(title: "停止测试") var stop: Bool

    init() { stop = false }
    init(stop: Bool) { self.stop = stop }

    func perform() async throws -> some IntentResult {
        let shouldStop = stop
        await MainActor.run { CodegLiveActivityActionBridge.onLabAction?(shouldStop) }
        return .result()
    }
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

@available(iOS 17.0, *)
struct CodegQuickCancelIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "停止生成"

    @Parameter(title: "Server ID")
    var serverId: String

    @Parameter(title: "Connection ID")
    var connectionId: String

    init() {
        self.serverId = ""
        self.connectionId = ""
    }

    init(serverId: String, connectionId: String) {
        self.serverId = serverId
        self.connectionId = connectionId
    }

    func perform() async throws -> some IntentResult {
        guard !serverId.isEmpty, !connectionId.isEmpty else {
            return .result()
        }
        let handler = await MainActor.run { CodegLiveActivityActionBridge.onCancel }
        await handler?(serverId, connectionId)
        return .result()
    }
}

@available(iOS 17.0, *)
struct CodegQuickContinueIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "发送快捷指令"

    @Parameter(title: "Server ID")
    var serverId: String

    @Parameter(title: "Session ID")
    var sessionId: String

    @Parameter(title: "Connection ID")
    var connectionId: String

    @Parameter(title: "Prompt Text")
    var promptText: String

    init() {
        self.serverId = ""
        self.sessionId = ""
        self.connectionId = ""
        self.promptText = "继续"
    }

    init(serverId: String, sessionId: String, connectionId: String, promptText: String = "继续") {
        self.serverId = serverId
        self.sessionId = sessionId
        self.connectionId = connectionId
        self.promptText = promptText
    }

    func perform() async throws -> some IntentResult {
        guard !serverId.isEmpty, !connectionId.isEmpty, !promptText.isEmpty else {
            return .result()
        }
        let handler = await MainActor.run { CodegLiveActivityActionBridge.onQuickPrompt }
        await handler?(serverId, sessionId, connectionId, promptText)
        return .result()
    }
}

@available(iOS 17.0, *)
struct CodegQuickVoiceToggleIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "灵动岛语音输入"
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Server ID")
    var serverId: String

    @Parameter(title: "Session ID")
    var sessionId: String

    @Parameter(title: "Connection ID")
    var connectionId: String

    init() {
        self.serverId = ""
        self.sessionId = ""
        self.connectionId = ""
    }

    init(serverId: String, sessionId: String, connectionId: String) {
        self.serverId = serverId
        self.sessionId = sessionId
        self.connectionId = connectionId
    }

    func perform() async throws -> some IntentResult {
        guard !serverId.isEmpty else { return .result() }
        let handler = await MainActor.run { CodegLiveActivityActionBridge.onToggleVoice }
        await handler?(serverId, sessionId, connectionId)
        return .result()
    }
}

struct IslandActionIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "处理会话操作"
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
