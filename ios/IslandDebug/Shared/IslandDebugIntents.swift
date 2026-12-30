import AppIntents
import Foundation

enum IslandDebugIntentAction: String, CaseIterable, Sendable {
    case allow = "allow"
    case deny = "deny"
    case nextStep = "next_step"
    case cancel = "cancel"
    case toggleVoice = "toggle_voice"
    case applySuggestion = "apply_suggestion"
    case replay = "replay"
    case end = "end"

    var label: String {
        switch self {
        case .allow: return "允许（模拟）"
        case .deny: return "拒绝（模拟）"
        case .nextStep: return "下一步"
        case .cancel: return "终止"
        case .toggleVoice: return "切换录音模拟"
        case .applySuggestion: return "执行建议"
        case .replay: return "重播"
        case .end: return "结束灵动岛"
        }
    }
}

/// Host-app dispatcher invoked by `LiveActivityIntent` inside the standalone debug app process.
@MainActor
enum IslandDebugIntentBridge {
    static var onAction: ((IslandDebugIntentAction, String) async -> Void)?
}

struct IslandDebugActionIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "灵动岛模拟控制"
    static var openAppWhenRun: Bool = false

    @Parameter(title: "动作")
    var actionRaw: String

    @Parameter(title: "面板版本")
    var panelVersion: String

    @Parameter(title: "附加文本")
    var payload: String

    init() {
        self.panelVersion = IslandDebugConstants.panelTag
        self.actionRaw = IslandDebugIntentAction.nextStep.rawValue
        self.payload = ""
    }

    init(action: IslandDebugIntentAction, payload: String = "") {
        self.panelVersion = IslandDebugConstants.panelTag
        self.actionRaw = action.rawValue
        self.payload = payload
    }

    func perform() async throws -> some IntentResult {
        IslandDebugHeartbeat.recordIntent(action: actionRaw)
        guard let action = IslandDebugIntentAction(rawValue: actionRaw) else {
            return .result()
        }
        let extra = payload
        #if ISLAND_DEBUG_HOST
        let source = panelVersion
        let controller = await IslandDebugController.shared
        await controller.log("PANEL", "来源=\(source) 动作=\(action.rawValue)")
        await controller.handleIntent(action, payload: extra)
        #else
        let handler = await MainActor.run { IslandDebugIntentBridge.onAction }
        await handler?(action, extra)
        #endif
        return .result()
    }
}
