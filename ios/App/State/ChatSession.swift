import Combine
import Foundation

final class LiveBlocksStore: ObservableObject {
    @Published var blocks: [LiveBlock] = [] {
        didSet { updateEditedFileCount() }
    }
    private(set) var editedFileCount: Int = 0
    private var editPathCache: [String: (length: Int, path: String?)] = [:]

    private func updateEditedFileCount() {
        if blocks.isEmpty {
            editPathCache.removeAll(keepingCapacity: true)
            editedFileCount = 0
            return
        }
        var paths = Set<String>()
        for block in blocks {
            guard case .toolCall(let info) = block.kind else { continue }
            let lower = info.title.lowercased()
            guard lower.contains("edit") || lower.contains("write") || lower.contains("patch") else { continue }
            guard let raw = info.rawInput else { continue }
            let len = raw.utf8.count
            if let cached = editPathCache[info.id], cached.length == len {
                if let p = cached.path { paths.insert(p) }
                continue
            }
            var found: String? = nil
            if let data = raw.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for key in ["Path", "path", "file_path", "filePath", "TargetFile"] {
                    if let p = dict[key] as? String, !p.isEmpty {
                        found = p
                        break
                    }
                }
            }
            editPathCache[info.id] = (len, found)
            if let found { paths.insert(found) }
        }
        editedFileCount = paths.count
    }
}

struct PendingUserImage: Identifiable, Equatable {
    let id: String
    let data: Data
    let mimeType: String
}

struct LiveFeedbackBubble: Identifiable, Equatable {
    let id: String
    let text: String
    let images: [PendingUserImage]
    var status: String

    init(id: String, text: String, images: [PendingUserImage] = [], status: String) {
        self.id = id
        self.text = text
        self.images = images
        self.status = status
    }

    init?(raw: [String: Any]) {
        guard let id = CodegJSONRead.string(raw["id"]), !id.isEmpty else { return nil }
        let blocks = CodegJSONRead.array(raw["blocks"]).compactMap(CodegJSONRead.userBlock)
        let images = blocks.enumerated().compactMap { index, block -> PendingUserImage? in
            guard case .image(let encoded, let mime) = block,
                  let data = Data(base64Encoded: encoded), !data.isEmpty else { return nil }
            return PendingUserImage(id: "\(id)-img-\(index)", data: data, mimeType: mime)
        }
        let body = blocks.compactMap { block -> String? in
            if case .text(let text) = block { return text }
            return nil
        }.joined(separator: "\n")
        let text = body.isEmpty ? (CodegJSONRead.string(raw["text"]) ?? "") : body
        guard !text.isEmpty || !images.isEmpty else { return nil }
        self.init(id: id, text: text, images: images, status: CodegJSONRead.string(raw["status"]) ?? "delivered")
    }

    var isVisible: Bool {
        ["delivered", "sent", "pending", "queued", "submitted", "completed"].contains(status)
    }

    static func statusRank(_ status: String) -> Int {
        switch status {
        case "delivered", "completed": return 3
        case "queued", "submitted", "sent": return 2
        case "pending": return 1
        default: return 0
        }
    }

    static func mergedStatus(old: String, incoming: String) -> String {
        statusRank(incoming) >= statusRank(old) ? incoming : old
    }
}

extension Array where Element == LiveBlock {
    mutating func adoptFeedback(_ item: LiveFeedbackBubble) {
        let key = "steering-\(item.id)"
        if let i = firstIndex(where: { $0.id == key }) {
            guard case .steering(let old) = self[i].kind else { return }
            let status = LiveFeedbackBubble.mergedStatus(old: old.status, incoming: item.status)
            let text = item.text.isEmpty ? old.text : item.text
            let images = item.images.isEmpty ? old.images : item.images
            self[i].kind = .steering(LiveFeedbackBubble(id: item.id, text: text, images: images, status: status))
        } else {
            append(LiveBlock(id: key, kind: .steering(item)))
        }
    }
}

struct QueuedFollowupMessage: Identifiable, Equatable {
    let id: UUID
    let text: String
    let attachments: [PromptAttachment]
    let ksSelectedTerms: Set<String>
    let ksRules: [KsPreviewRule]
    let ksOptimisticSpans: [[KsRewriteSpan]]?
    let createdAt: Date

    init(
        id: UUID = UUID(),
        text: String,
        attachments: [PromptAttachment],
        ksSelectedTerms: Set<String> = [],
        ksRules: [KsPreviewRule] = [],
        ksOptimisticSpans: [[KsRewriteSpan]]? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.text = text
        self.attachments = attachments
        self.ksSelectedTerms = ksSelectedTerms
        self.ksRules = ksRules
        self.ksOptimisticSpans = ksOptimisticSpans
        self.createdAt = createdAt
    }
}

struct ActivitySignal {
    var sessionId: String
    var turnId: String
    var state: String
    var sessionTitle: String
    var agentName: String
    var phaseLabel: String
    var summaryText: String
    var pendingActionTitle: String?
    var pendingRequestId: String?
    var detail: IslandDetail? = nil
    var pendingAllowOptionId: String?
    var pendingDenyOptionId: String?
    var connectionId: String?
    var startedAtMs: Int64?
    var forceRefresh: Bool = false
    var promptSuggestion: String? = nil
    var newTurn = false
    var agentType: String? = nil
    var commandDescription: String? = nil
}

/// 切换智能体遇到后台运行任务时待用户确认的上下文。
struct PendingBusySwitch: Identifiable, Equatable {
    let targetAgent: String
    let targetInstance: String
    let targetModel: String?
    let targetStart: SwitchStart
    let tasks: [String]
    let retrySend: Bool

    var id: String {
        "\(targetInstance)|\(retrySend)|\(tasks.joined(separator: ","))"
    }
}

/// 切换目标智能体需要用户确认权限模式时的提示状态。
struct PendingModeNotice: Equatable {
    let targetAgent: String
    let targetInstance: String
    let mode: String?
    let message: String
}

/// One agent conversation: history, live stream, config options, Keysmith toggles, and pending cards.
@MainActor
final class ChatSession: ObservableObject {
    enum Phase: Equatable {
        case idle, connecting, connected, failed(String), closed
    }

    @Published private(set) var agentType: String
    @Published private(set) var agentDisplayName: String
    @Published private(set) var agentInstance: String?
    @Published private(set) var conversationId: Int? {
        didSet {
            if oldValue == nil, conversationId != nil, !draftClosedBtw.isEmpty {
                rememberClosedBtw(draftClosedBtw)
                draftClosedBtw.removeAll()
            }
        }
    }
    /// Live usage updates live in their own store so non-Grok `usage_update` events
    /// only redraw `ChatContextUsageBar` without invalidating `ChatContent`.
    let usageStore = ChatContextUsageStore()
    private(set) var contextUsage: ChatContextUsage {
        get { usageStore.value }
        set { if usageStore.value != newValue { usageStore.value = newValue } }
    }
    @Published private(set) var folderId: Int?
    private(set) var folderName: String?
    @Published private(set) var folderPath: String?
    @Published private(set) var title: String?
    private(set) var parentConversationId: Int?

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var isLoadingHistory: Bool = false
    private(set) var transcriptRevision = 0
    @Published private(set) var turns: [MessageTurn] = [] {
        didSet { transcriptRevision += 1 }
    }
    private var cachedDisplayKey: (revision: Int, prefixCount: Int) = (-1, -1)
    private var cachedDisplayTurns: [DisplayTurn] = []
    private var cachedDisplayIdByRawId: [String: String] = [:]

    func displayHistoryTurns(prefixCount: Int? = nil) -> [DisplayTurn] {
        let count = min(prefixCount ?? historyPrefixCount(turns, inFlight: inFlightUserTurnId), turns.count)
        if cachedDisplayKey.revision == transcriptRevision && cachedDisplayKey.prefixCount == count {
            return cachedDisplayTurns
        }
        let grouped = TurnDisplayGrouper.group(turns.prefix(count))
        var map: [String: String] = [:]
        map.reserveCapacity(count)
        for item in grouped {
            for rawId in item.memberIds {
                map[rawId] = item.id
            }
        }
        cachedDisplayKey = (transcriptRevision, count)
        cachedDisplayTurns = grouped
        cachedDisplayIdByRawId = map
        return grouped
    }

    func displayTurnId(forRawTurnId rawId: String) -> String? {
        _ = displayHistoryTurns()
        return cachedDisplayIdByRawId[rawId]
    }
    /// Streamed blocks live in their own observable store so token updates only
    /// invalidate the live turn view, never the whole transcript.
    let liveStore = LiveBlocksStore()
    var liveBlocks: [LiveBlock] {
        get { liveStore.blocks }
        set {
            let active = newValue.contains { block in
                guard case .toolCall(let tool) = block.kind else { return false }
                return ContextCompaction.active(tool.status) && ContextCompaction.matches(tool.title)
            }
            liveStore.blocks = newValue
            // The composer observes the session, while streaming rows observe liveStore.
            if hasActiveCompaction != active { hasActiveCompaction = active }
        }
    }
    @Published private(set) var pendingPermission: PendingPermission?
    @Published private(set) var pendingQuestion: PendingQuestion?
    @Published private(set) var pendingPlanApproval: PendingPlanApproval?
    @Published private(set) var pendingUserText: String?
    @Published private(set) var pendingUserKeysmithSpans: [[KsRewriteSpan]]?
    @Published private(set) var pendingUserImages: [PendingUserImage] = []
    @Published private(set) var promptMessageId: String?
    @Published private(set) var inFlightUserTurnId: String?

    // History may already contain the prompt, partial steps and steering shown by the live turn.
    func historyPrefixCount(_ history: [MessageTurn], inFlight: String?) -> Int {
        guard pendingUserText?.isEmpty == false || !pendingUserImages.isEmpty else { return history.count }
        if let id = promptMessageId, !id.isEmpty, id == inFlight,
           let index = history.lastIndex(where: { $0.role == "user" && ($0.id == id || $0.actionTurnId == id) }) {
            return index
        }
        // 若服务端明确标注了另一条不同的 inFlight 消息，不误裁历史。
        if let id = promptMessageId, !id.isEmpty, let inFlight, !inFlight.isEmpty, id != inFlight {
            return history.count
        }

        // 仅在当前回合处于进行中且服务端尚未对齐 inFlight 时，对历史末尾最后一条用户消息执行内容去重，
        // 避免关闭重进后乐观气泡与已落盘历史重复渲染，同时保留用户此前故意连续发送的相同消息。
        guard isPrompting else { return history.count }
        guard let lastUserIdx = history.lastIndex(where: { $0.role == "user" }) else { return history.count }
        let hasCompletedAssistantAfter = history[(lastUserIdx + 1)...].contains {
            $0.role == "assistant" && $0.completedAt != nil
        }
        if hasCompletedAssistantAfter {
            return history.count
        }
        let lastUser = history[lastUserIdx]
        if let startedMs = turnStartedAtMs,
           let rawTs = lastUser.timestamp,
           let date = ChineseTime.parseDate(rawTs) {
            let turnMs = Int64(date.timeIntervalSince1970 * 1000)
            if turnMs < startedMs - 30_000 {
                return history.count
            }
        }

        let expectedText = UserMessageSanitizer.clean(pendingUserText ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let expectedImages = pendingUserImages.map(\.data)
        let historyText = UserMessageSanitizer.clean(
            lastUser.blocks.compactMap { block -> String? in
                if case .text(let value) = block { return value }
                return nil
            }.joined(separator: "\n")
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        var historyImageCount = 0
        var historyImageBytes: [Data] = []
        for block in lastUser.blocks {
            if case .image(let b64, _, _) = block {
                historyImageCount += 1
                if let b64, !b64.isEmpty,
                   let decoded = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) {
                    historyImageBytes.append(decoded)
                }
            }
        }

        let textMatches = historyText == expectedText
        let imagesMatch: Bool
        if expectedImages.isEmpty {
            imagesMatch = historyImageCount == 0
        } else if historyImageBytes.count == expectedImages.count {
            imagesMatch = historyImageBytes == expectedImages || historyImageCount == expectedImages.count
        } else {
            imagesMatch = historyImageCount == expectedImages.count
        }

        if textMatches && imagesMatch && (!expectedText.isEmpty || !expectedImages.isEmpty) {
            return lastUserIdx
        }
        return history.count
    }

    private(set) var historyRevision = 0
    private var historyRequest = 0
    private var historyHash: String?
    private var outlineUserCount: Int?
    private var openingTicket: String?
    private var automaticEarlierLoadTask: Task<Void, Never>?
    private var automaticEarlierLoadGeneration = 0

    func beginOpeningHistory() {
        guard let id = conversationId else { return }
        openingTicket = ChatOpenMarker(server: serverId).begin(id)
    }

    func finishOpeningHistory() {
        guard let ticket = openingTicket else { return }
        ChatOpenMarker(server: serverId).finish(ticket)
        openingTicket = nil
    }

    private(set) var historyOffset = 0
    /// 整个会话的历史消息总条数（用于判断窗口后方是否还有较新消息）。
    private(set) var historyTotal = 0
    @Published private(set) var loadingEarlier = false
    @Published private(set) var loadingNewer = false
    @Published private(set) var loadingNavOutline = false

    /// 有界分窗参数：单次跳转仅拉取目标轮附近少量轮次，双向流式分页保持内存与视图数封顶。
    private static let maxBoundedWindowTurns = 96
    private static let jumpWindowMaxRawTurns = 48

    var hasEarlierHistory: Bool { historyOffset > 0 }
    var hasNewerHistory: Bool { historyOffset + turns.count < historyTotal }
    private var outlineLoadTask: Task<Void, Never>?
    private func cacheKey(_ id: Int) -> NSString { HistoryWindow.key(server: serverId, conversation: id) }
    @Published private(set) var queuedMessages: [QueuedFollowupMessage] = []
    @Published private(set) var promptSuggestion: String?
    @Published private(set) var lastTurnSummary: String?
    @Published private(set) var feedbackUsesNote = false
    private var turnSummaryTask: Task<Void, Never>?

    private func refreshTurnSummary(afterReply: Bool = false) {
        turnSummaryTask?.cancel()
        guard !stopped, agentType == "grok", let id = conversationId else {
            lastTurnSummary = nil
            return
        }
        let client = self.client
        turnSummaryTask = Task { [weak self] in
            // 原生总结可能晚于回合结束事件写入。
            let delays: [UInt64] = afterReply ? [0, 1500, 4000, 10000] : [0]
            for delay in delays {
                do {
                    if delay > 0 { try await Task.sleep(nanoseconds: delay * 1_000_000) }
                    try Task.checkCancellation()
                    let text = try await client.grokTurnSummary(id)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let self, !Task.isCancelled, !self.stopped,
                          self.conversationId == id, self.agentType == "grok" else { return }
                    self.lastTurnSummary = text?.isEmpty == false ? text : nil
                } catch {
                    // 旧服务缺少接口时继续显示对话。
                    return
                }
            }
        }
    }
    /// 当前窗口上方尚未加载的完整骨架（用于消息导航自动展示与按完整轮次分页）。
    @Published private(set) var navOutlineTurns: [MessageTurn] = []
    /// 按 turn.id 记录每条历史消息所属智能体类型（跨智能体切换的会话用于渲染切换分隔线）。
    private(set) var turnAgentById: [String: String] = [:]

    /// 查询指定历史消息所属的智能体标识。
    func turnAgentType(for turnId: String) -> String? {
        turnAgentById[turnId]
    }
    /// v0.61 已停止会话处理卡片状态（如配额耗尽、限流或源异常）。
    @Published private(set) var conversationStop: ConversationStopInfo?
    @Published private(set) var answeringConversationStop = false

    /// 窗口上方尚未加载的真实用户轮次数，避免将原始步骤偏移误显示为轮次。
    var remainingUserRounds: Int {
        guard historyOffset > 0 else { return 0 }
        let outlineCount: Int
        if !navOutlineTurns.isEmpty {
            let prefixLimit = min(historyOffset, navOutlineTurns.count)
            outlineCount = navOutlineTurns.prefix(prefixLimit).reduce(0) { $0 + ($1.role == "user" ? 1 : 0) }
        } else if let known = outlineUserCount {
            outlineCount = known
        } else {
            outlineCount = 0
        }
        // 若当前窗口首条为非 user（单轮步骤超长被服务端截断），至少还需补全当前这一轮。
        if outlineCount == 0 {
            return 1
        }
        return outlineCount
    }
    private var completedSummary: String?
    private var activityCommand: String?
    private var activityDetail: IslandDetail?
    private var activityBlockID: String?
    @Published private var hasActiveCompaction = false
    var isCompacting: Bool { isPrompting && hasActiveCompaction }
    @Published private(set) var isPrompting: Bool = false
    @Published private(set) var isCancelling: Bool = false
    @Published private(set) var errorMessage: String?

    // 跨智能体切换与未决状态
    @Published private(set) var conversationSource: ConversationSource?
    @Published private(set) var agentSwitchOptions: AgentSwitchOptions?
    @Published private(set) var isLoadingAgentSwitchOptions: Bool = false
    @Published private(set) var isSwitchingAgent: Bool = false
    @Published var pendingBusySwitch: PendingBusySwitch?
    @Published var pendingModeNotice: PendingModeNotice?
    @Published private(set) var configuredContextCapacity: Int?
    private var modelProviderConfigs: [ModelProviderConfig]?
    private var contextCapacityModelId: String?

    // Live session options, Keysmith, background tasks & subagents
    @Published private(set) var modes: SessionModeStateInfo?
    @Published private(set) var configOptions: [SessionConfigOptionInfo] = []
    /// v0.62 回合进行中暂存的配置项（后端返回 taken=false，将在当前回合结束后自动应用）。
    @Published private(set) var heldConfigValues: [String: String] = [:]
    @Published private(set) var keysmithStatus: KeysmithSessionStatus?
    @Published private(set) var keysmithBusy: Bool = false
    @Published private(set) var noticeMessage: String?
    @Published private(set) var asyncTasks: [AsyncTaskRecord] = []
    private let draftTaskScope = UUID()
    private var taskHistory: ClearedTaskHistory {
        ClearedTaskHistory(server: serverId, scope: conversationId.map { String($0) } ?? draftTaskScope.uuidString)
    }
    @Published private(set) var subagents: [SubagentItem] = []
    @Published private(set) var availableCommands: [AvailableCommandInfo] = []
    @Published private(set) var grokInteractions: [GrokInteractionResult] = []
    @Published private(set) var grokUnavailableInteractions: [String] = []
    @Published private(set) var nativeSideAvailable: Bool = false
    @Published private(set) var supportsFork: Bool = false
    @Published private(set) var supportsRewind: Bool = false
    @Published private(set) var messageChecks: [MessageCheckView] = []
    @Published private(set) var isCheckingMessage: Bool = false
    @Published private(set) var isForking: Bool = false

    var onConversationChanged: (() -> Void)?
    var onConversationStatusChanged: ((Int, String) -> Void)?
    var onActivity: ((ActivitySignal) -> Void)?
    var onTurnStartedChanged: ((Int?, Int64?) -> Void)?
    var onStopped: (() -> Void)?
    var agentNameResolver: ((String) -> String)?
    var onRecoverDraftText: ((String) -> Void)?

    let client: CodegClient
    let serverId: UUID
    private var preferredModeId: String?
    private var preferredConfigValues: [String: String]
    private var workingDir: String?

    /// 当前会话对应的工作区根路径，供工具步骤内联读取相对路径图片。
    var workspaceRootPath: String? { workingDir }
    private var resumeSessionId: String?
    private var agentSessionId: String?
    private var connectionIdValue: String?
    private var socket: CodegEventSocket?
    private var subscriptionId = UUID().uuidString
    private var lastAppliedSeq = 0
    private var lastTranscriptSeq = 0
    private var hasOpened = false
    /// 正在拉取权威转写快照期间暂存实时事件，快照就绪后按序回放，避免步骤缺失或从头计数。
    private var isRecoveringTranscript = false
    private var bufferedTranscriptEvents: [[String: Any]] = []

    /// 追踪 Scheme A 转写项的类型与已追加字节偏移，确保 reasoning 与 assistant_text 准确分流。
    private struct TranscriptItemMeta {
        var kind: String
        var parentId: String?
        var textBytes: Int
        var lastText: String
    }

    private var transcriptItems: [String: TranscriptItemMeta] = [:]
    private var transcriptRequestKinds: [String: String] = [:]
    private var cancelRequestedEpoch: UInt64?
    private var cancelGuardTask: Task<Void, Never>?
    private var deferredSendDraft: QueuedFollowupMessage?

    private struct PendingToolUpdate {
        var title: String?
        var status: String?
        var content: String?
        var rawInput: String?
        var rawOutput: String?
        var appendOutput: Bool = false
        var childSessionId: String?
        var inputChanged: Bool = false
        var statusChanged: Bool = false
    }

    private var pendingTextChunks: [(text: String, thinking: Bool)] = []
    private var pendingToolUpdates: [String: PendingToolUpdate] = [:]
    private var pendingToolOrder: [String] = []
    private var textFlushTask: Task<Void, Never>?
    private var trailingActivity: Task<Void, Never>?
    private var lastTextActivityAt: TimeInterval = -.infinity
    private var lastTextActivityThinking: Bool?
    private var connecting = false
    private var ownerRetries = ChatRetryBudget()
    private var ownerReconnect: Task<Void, Never>?
    private var stopped = false
    private var optimisticUserText: String?
    private var ksSyncTask: Task<Void, Never>?
    private var lastSyncedKsSignature: String = ""
    private var checkPollTask: Task<Void, Never>?
    private var workspaceSyncTask: Task<Void, Never>?
    private var reconcileTerminalSnapshot = false
    private var consumedFeedbackIds = Set<String>()
    @Published private(set) var turnStartedAtMs: Int64?
    private(set) var turnEpoch: UInt64 = 0

    var isConnected: Bool {
        if case .connected = phase { return true }
        return false
    }

    var isDraft: Bool {
        conversationId == nil && turns.isEmpty && liveBlocks.isEmpty && !isPrompting && pendingUserText == nil && pendingUserImages.isEmpty
    }

    /// 预约在下一条消息生效的其他智能体（若与当前智能体相同则返回 nil）。
    var nextAgentPick: NextPick? {
        guard let next = conversationSource?.next else { return nil }
        return next.agentType != agentType ? next : nil
    }

    /// 供输入框与配置面板使用的目标智能体类型。
    var effectiveComposerAgentType: String {
        nextAgentPick?.agentType ?? agentType
    }

    /// 预约目标智能体对应的候选项（用于读取上下文携带说明与 asksMode 标记）。
    var nextAgentOption: AgentOption? {
        guard let target = nextAgentPick?.agentType else { return nil }
        return agentSwitchOptions?.agents.first(where: { $0.agent == target })
    }

    /// 未决切换的目标智能体类型（后端存在未确认送达的跨智能体消息）。
    var unsettledAgentType: String? {
        conversationSource?.unsettled?.agentTypeFromInstance
    }

    /// 当前已有会话是否允许在下一条消息切换智能体。
    var canSwitchAgentNextMessage: Bool {
        !isDraft && conversationId != nil && parentConversationId == nil && agentSwitchOptions?.refused == nil
    }

    var isKeysmithEligible: Bool {
        agentType == "grok" || agentType == "codex"
    }

    /// Antigravity does not support image/file interjection mid-turn; queue and auto-send on turn finish or stop.
    var canFork: Bool {
        (isConnected || isPrompting) && conversationId != nil && supportsFork && connectionIdValue != nil
    }

    /// Grok 会话支持原生三模式回溯（未连时面板会自动重连）；其他支持回溯的智能体走编辑回溯重发。
    var canRewindGrok: Bool {
        guard conversationId != nil else { return false }
        if agentType.lowercased() == "grok" { return true }
        return supportsRewind && connectionIdValue != nil
    }

    /// Grok answers side questions through `_x.ai/btw`; Codex uses its native
    /// side-question channel and only advertises it after initialize.
    var supportsSideQuestion: Bool {
        let type = agentType.lowercased()
        if type == "grok" { return true }
        return type == "codex" && nativeSideAvailable
    }

    var sideQuestionAvailable: Bool {
        let type = agentType.lowercased()
        if type == "grok" { return true }
        return type == "codex" && nativeSideAvailable && !grokUnavailableInteractions.contains("btw")
    }

    func checksForMessage(_ text: String) -> [MessageCheckView] {
        guard !messageChecks.isEmpty, !text.isEmpty else { return [] }
        let fp = MessageCheckFingerprint.compute(text)
        let matched = messageChecks.filter { $0.messageFp == fp }
        return matched.sorted { lhs, rhs in
            let lQuote = lhs.quoteFp.isEmpty ? 0 : 1
            let rQuote = rhs.quoteFp.isEmpty ? 0 : 1
            if lQuote != rQuote { return lQuote < rQuote }
            return lhs.id < rhs.id
        }
    }

    var connectionId: String? { connectionIdValue }

    var currentModelLabel: String? {
        guard let option = configOptions.first(where: \.isModelOption) else { return nil }
        if let held = heldConfigValues[option.id],
           case .select(let info) = option.kind,
           let matched = info.allOptions.first(where: { $0.value == held }) {
            return matched.name
        }
        return option.currentDisplayLabel
    }

    /// 当前选中的模型 id，用于匹配 Codeg 模型提供方配置的上下文窗口。
    var currentModelId: String? {
        guard let option = configOptions.first(where: \.isModelOption),
              case .select(let info) = option.kind else { return nil }
        return info.currentValue.isEmpty ? nil : info.currentValue
    }

    var currentThinkingLabel: String? {
        guard let option = configOptions.first(where: \.isThinkingOption) else { return nil }
        if let held = heldConfigValues[option.id],
           case .select(let info) = option.kind,
           let matched = info.allOptions.first(where: { $0.value == held }) {
            return matched.name
        }
        return option.currentDisplayLabel
    }

    var currentModeLabel: String? {
        guard let modes else { return nil }
        return modes.availableModes.first(where: { $0.id == modes.currentModeId })?.name ?? modes.currentModeId
    }

    /// Most recent plan/checklist entries across live turn blocks and persisted turns (including `update_steps` / `TodoWrite`).
    var latestPlanEntries: [PlanEntry] {
        for block in liveBlocks.reversed() {
            if case .plan(let entries) = block.kind, !entries.isEmpty { return entries }
        }
        for block in ToolPlanParser.projecting(liveBlocks).reversed() {
            if case .plan(let entries) = block.kind, !entries.isEmpty { return entries }
        }
        // 正向遍历历史回合共享同一解析器，让跨回合 `merge: true` 继承前序回合的任务正文。
        var parser = ToolPlanParser()
        var latest: [PlanEntry] = []
        for turn in turns {
            var outputsById: [String: String] = [:]
            for block in turn.blocks {
                if case .toolResult(let id, let output, let isError, _) = block,
                   let id, !id.isEmpty, !isError, let output, !output.isEmpty {
                    outputsById[id] = output
                }
            }
            for block in turn.blocks {
                switch block {
                case .plan(let entries) where !entries.isEmpty:
                    latest = entries
                case .toolUse(let id, let name, let input, let status, _) where status != "failed":
                    let out = id.flatMap { outputsById[$0] }
                    if let entries = parser.apply(toolName: name, input: input, output: out), !entries.isEmpty {
                        latest = entries
                    }
                default: break
                }
            }
        }
        return latest
    }

    init(
        client: CodegClient,
        serverId: UUID,
        agentType: String,
        agentDisplayName: String,
        conversation: DbConversationSummary?,
        folder: FolderDetail?,
        preferredModeId: String? = nil,
        preferredConfigValues: [String: String] = [:],
        initialModes: SessionModeStateInfo? = nil,
        initialConfigOptions: [SessionConfigOptionInfo] = [],
        initialKeysmithInject: Bool? = nil,
        initialKeysmithRewrite: Bool? = nil,
        initialTurnStartedAtMs: Int64? = nil,
        initialConversationId: Int? = nil
    ) {
        self.client = client
        self.serverId = serverId
        self.agentType = agentType
        self.agentDisplayName = agentDisplayName.isEmpty ? agentType : agentDisplayName
        self.workingDir = Self.workingDirectory(folder?.path)
        self.folderPath = Self.workingDirectory(folder?.path)
        self.folderName = folder?.alias?.isEmpty == false ? folder?.alias : folder?.name
        self.resumeSessionId = conversation?.externalId
        self.agentSessionId = conversation?.externalId
        self.conversationId = conversation?.id ?? initialConversationId
        self.isLoadingHistory = conversation != nil
        self.folderId = conversation?.folderId ?? folder?.id
        self.title = conversation?.title
        self.parentConversationId = conversation?.parentId
        self.preferredModeId = preferredModeId
        self.turnStartedAtMs = initialTurnStartedAtMs
        var merged = preferredConfigValues
        if agentType == "grok" || agentType == "codex" {
            if let inj = initialKeysmithInject {
                merged["codeg.keysmith.inject"] = inj ? "true" : "false"
            }
            if let rew = initialKeysmithRewrite {
                merged["codeg.keysmith.rewrite"] = rew ? "true" : "false"
            }
            // An unset option inherits the server policy; wait for its confirmed value.
            if let inj = initialKeysmithInject, let rew = initialKeysmithRewrite {
                self.keysmithStatus = KeysmithSessionStatus(inject: inj, rewrite: rew)
            }
        }
        self.preferredConfigValues = merged
        self.modes = initialModes
        self.configOptions = initialConfigOptions
        if let row = conversation, let cached = client.historyCache.object(forKey: cacheKey(row.id)),
           row.externalId == cached.externalId, Date().timeIntervalSince(cached.validatedAt) < 300 {
            turns = cached.turns
            if cached.turnAgents.count == cached.turns.count && !cached.turnAgents.isEmpty {
                var map: [String: String] = [:]
                map.reserveCapacity(cached.turns.count)
                for (turn, agent) in zip(cached.turns, cached.turnAgents) {
                    map[turn.id] = agent
                }
                turnAgentById = map
            }
            historyOffset = cached.offset
            historyTotal = cached.turnsTotal
            historyHash = cached.hash
            navOutlineTurns = cached.outline
            isLoadingHistory = false
            if supportsNativeChildren { rebuildHistoricalSubagents() }
        }
    }

    func promoteFromActivityObserver(folder: FolderDetail?, agentDisplayName: String?) {
        activityObserver = false
        keepAliveInBackground = false
        stopped = false
        socket?.limitRetries = true
        if let folder {
            if self.folderId == nil { self.folderId = folder.id }
            if self.folderName == nil {
                self.folderName = folder.alias?.isEmpty == false ? folder.alias : folder.name
            }
            if self.folderPath == nil { self.folderPath = Self.workingDirectory(folder.path) }
            if self.workingDir == nil { self.workingDir = Self.workingDirectory(folder.path) }
        }
        if let agentDisplayName, !agentDisplayName.isEmpty {
            self.agentDisplayName = agentDisplayName
        }
        if !turns.isEmpty || !liveBlocks.isEmpty || isPrompting {
            isLoadingHistory = false
        }
    }

    func prewarmHistoryIfNeeded() {
        guard !stopped, conversationId != nil, turns.isEmpty, historyRequest == 0 else { return }
        Task { [weak self] in
            await self?.loadHistory()
        }
    }

    func start() async {
        ClientLog.shared.record("chat", "open id=\(conversationId ?? 0) agent=\(DesktopAgentIcon.type(for: agentType) ?? "custom")")
        stopped = false
        refreshTurnSummary()
        if case .closed = phase {
            await reconnect()
            return
        }
        if case .failed = phase {
            await reconnect()
            return
        }
        if connectionIdValue != nil {
            // Keep an already-open live WebSocket warm without flickering back to `.connecting`.
            if socket == nil || socket?.state != .open || phase != .connected {
                resumeSocket()
            }
            if conversationId != nil {
                Task { [weak self] in
                    await self?.loadHistory()
                    await self?.loadMessageChecks()
                    await self?.refreshConversationSource(includeSwitchOptions: false)
                    await self?.refreshConversationStop()
                }
            }
            return
        }
        if conversationId != nil {
            async let historyTask: Void = loadHistory()
            async let connectTask: Void = connect()
            async let sourceTask: Void = refreshConversationSource(includeSwitchOptions: false)
            async let stopTask: Void = refreshConversationStop()
            _ = await (historyTask, connectTask, sourceTask, stopTask)
            Task { [weak self] in await self?.loadMessageChecks() }
            return
        }
        await connect()
    }

    func synchronizeClock(_ start: Int64) {
        guard !stopped, isPrompting, turnStartedAtMs != start else { return }
        turnStartedAtMs = start
    }

    func reconnect() async {
        ownerReconnect?.cancel()
        cancelGuardTask?.cancel()
        cancelGuardTask = nil
        ownerRetries = ChatRetryBudget()
        stopped = false
        // Other clients may still be using this connection. Only detach our subscription.
        socket?.detach(subscriptionId: subscriptionId)
        socket?.disconnect()
        socket = nil
        connectionIdValue = nil
        lastSyncedKsSignature = ""
        hasOpened = false
        lastAppliedSeq = 0
        lastTranscriptSeq = 0
        transcriptItems.removeAll()
        transcriptRequestKinds.removeAll()
        contextUsage.live = nil
        errorMessage = nil
        isPrompting = false
        isCancelling = false
        if conversationId != nil {
            await loadHistory()
            await refreshConversationSource(includeSwitchOptions: false)
        }
        await connect()
    }

    func loadHistory(fromIndex: Int? = nil, limit: Int? = nil, forceLatest: Bool = false) async {
        guard !stopped, let id = conversationId else { return }
        // 用户正在浏览历史中部窗口时，忽略后台周期刷新，避免强行拉离阅读位置。
        if fromIndex == nil && !forceLatest && hasNewerHistory {
            return
        }
        historyRequest += 1
        let request = historyRequest
        isLoadingHistory = turns.isEmpty && liveBlocks.isEmpty && !isPrompting
        defer { if historyRequest == request { isLoadingHistory = false } }
        let key = cacheKey(id)
        do {
            var args = ["conversationId": id]
            var base: HistoryWindow?
            if forceLatest {
                args["tailTurns"] = HistoryWindow.initial
            } else if let fromIndex {
                args["fromIndex"] = fromIndex
                if let limit, limit > 0 {
                    args["limit"] = limit
                }
            } else if turns.count > HistoryWindow.initial, let cached = client.historyCache.object(forKey: key),
                      historyOffset < cached.offset, !hasNewerHistory, turns.count <= Self.maxBoundedWindowTurns {
                // Preserve older pages opened in this session when a turn completes.
                args["fromIndex"] = historyOffset
            } else if let cached = client.historyCache.object(forKey: key),
                      cached.externalId == resumeSessionId, let index = cached.refreshIndex {
                base = cached
                args["fromIndex"] = index
            } else {
                args["tailTurns"] = turns.isEmpty ? HistoryWindow.coldStart : HistoryWindow.initial
            }
            ClientLog.shared.record("history", "request id=\(id) req=\(request) tail=\(args["tailTurns"] ?? -1) from=\(args["fromIndex"] ?? -1) limit=\(args["limit"] ?? -1) cached=\(turns.count) offset=\(historyOffset) total=\(historyTotal)")
            var (history, bytes) = try await client.history(args)
            guard !stopped, conversationId == id, request == historyRequest else { return }
            if let cached = base, let index = args["fromIndex"], !cached.accepts(history.detail, at: index) {
                base = nil
                ClientLog.shared.record("history", "retry id=\(id) req=\(request) tail=\(HistoryWindow.initial) reason=seam")
                (history, bytes) = try await client.history(["conversationId": id, "tailTurns": HistoryWindow.initial])
            }
            let detail = history.detail
            guard !stopped, conversationId == id, request == historyRequest,
                  detail.summary.id == id, !Task.isCancelled else { return }
            if folderId == nil { folderId = detail.summary.folderId }
            let window = HistoryWindow(detail: detail, bytes: bytes, base: base)
            if !window.hasNewer, window.turns.count <= 80, window.bytes <= 12 * 1024 * 1024 {
                client.historyCache.setObject(window, forKey: key, cost: window.bytes)
            } else if !window.hasNewer {
                client.historyCache.removeObject(forKey: key)
            }
            if let external = detail.summary.externalId, !external.isEmpty, connectionIdValue == nil {
                resumeSessionId = external
                agentSessionId = external
            }
            if let stats = history.stats, stats != contextUsage.stats {
                contextUsage.stats = stats
            }
            inFlightUserTurnId = detail.inFlightUserTurnId
            historyRevision += 1
            if base == nil { outlineUserCount = detail.userTurnsBeforeOffset }
            let reuseOutline = !navOutlineTurns.isEmpty && navOutlineTurns.count == window.turnsTotal
            historyOffset = window.offset
            historyTotal = window.turnsTotal
            historyHash = window.hash
            if reuseOutline {
                window.outline = navOutlineTurns
            } else if !navOutlineTurns.isEmpty && window.turnsTotal != navOutlineTurns.count {
                navOutlineTurns = []
            }
            if window.turnAgents.count == window.turns.count && !window.turnAgents.isEmpty {
                var map: [String: String] = [:]
                map.reserveCapacity(window.turns.count)
                for (turn, agent) in zip(window.turns, window.turnAgents) {
                    map[turn.id] = agent
                }
                turnAgentById = map
            } else {
                turnAgentById = [:]
            }
            if turns != window.turns { turns = window.turns }
            ClientLog.shared.record("history", "applied id=\(id) req=\(request) bytes=\(bytes) returned=\(detail.turns.count) offset=\(historyOffset) total=\(historyTotal) turns=\(turns.count) blocks=\(turns.reduce(0) { $0 + $1.blocks.count }) revision=\(transcriptRevision)")
            if title == nil { title = detail.summary.title }
            rebuildHistoricalSubagents()
            Task { [weak self] in
                await self?.refreshChildConversations()
            }
            // 有窗口外历史时后台自动预取全会话轻量骨架，供消息导航展示和双向整轮分页使用。
            if (historyOffset > 0 || hasNewerHistory) && navOutlineTurns.count != historyTotal {
                Task { [weak self] in
                    await self?.loadNavOutlineIfNeeded()
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !stopped, request == historyRequest else { return }
            if let api = error as? CodegAPIError, [401, 403, 404].contains(api.status ?? 0) {
                client.historyCache.removeObject(forKey: key)
                turns = []
                navOutlineTurns = []
                historyOffset = 0
                historyTotal = 0
            }
            errorMessage = readable(error)
        }
    }

    /// 向上滚动触发的自动分页（保留兼容入口）。
    func loadEarlierIfNeeded() {
        guard !stopped, !loadingEarlier, !loadingNewer, historyOffset > 0 else { return }
        automaticEarlierLoadGeneration += 1
        let generation = automaticEarlierLoadGeneration
        automaticEarlierLoadTask?.cancel()
        automaticEarlierLoadTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, self.automaticEarlierLoadGeneration == generation else { return }
            _ = await self.loadEarlier(roundsPerBatch: 3)
        }
    }

    /// 按完整用户轮次流式加载更早的对话，并维持有界窗口避免长会话挂载过多视图。
    @discardableResult
    func loadEarlier(roundsPerBatch: Int = 3) async -> Bool {
        guard !loadingEarlier, !loadingNewer, !stopped, let id = conversationId, historyOffset > 0 else { return false }
        loadingEarlier = true
        defer { loadingEarlier = false }

        if navOutlineTurns.count < historyTotal {
            await loadNavOutlineIfNeeded()
        }
        guard !stopped, conversationId == id, historyOffset > 0 else { return false }

        let before = historyOffset
        let target = computeWholeRoundStartIndex(before: before, roundsPerBatch: max(1, roundsPerBatch))
        guard target < before else { return false }

        let currentEnd = before + turns.count
        let added = before - target
        let fetchLimit: Int?
        if hasNewerHistory || (historyTotal - target) > Self.maxBoundedWindowTurns {
            let keepBottom = min(currentEnd, before + max(36, Self.maxBoundedWindowTurns - added))
            let desiredEnd = min(historyTotal, max(keepBottom, target + Self.maxBoundedWindowTurns))
            fetchLimit = desiredEnd < historyTotal ? (desiredEnd - target) : nil
        } else {
            fetchLimit = nil
        }

        ClientLog.shared.record("history", "earlier_whole_round id=\(id) before=\(before) from=\(target) limit=\(fetchLimit ?? -1)")
        await loadHistory(fromIndex: target, limit: fetchLimit)
        guard !stopped, conversationId == id else { return false }
        ClientLog.shared.record("history", "earlier_whole_round applied id=\(id) offset=\(historyOffset) total=\(historyTotal) turns=\(turns.count)")
        return historyOffset < before
    }

    /// 当处于历史回看窗口且用户向下滑近底部边缘时，流式加载更接近当前的对话轮次。
    @discardableResult
    func loadNewer(roundsPerBatch: Int = 3) async -> Bool {
        guard !loadingNewer, !loadingEarlier, !stopped, let id = conversationId, hasNewerHistory else { return false }
        loadingNewer = true
        defer { loadingNewer = false }

        if navOutlineTurns.count < historyTotal {
            await loadNavOutlineIfNeeded()
        }
        guard !stopped, conversationId == id, hasNewerHistory else { return false }

        let currentStart = historyOffset
        let currentEnd = historyOffset + turns.count
        let nextEnd = computeWholeRoundEndIndex(after: currentEnd, roundsPerBatch: max(1, roundsPerBatch))
        guard nextEnd > currentEnd else { return false }

        let nextStart: Int
        if nextEnd - currentStart <= Self.maxBoundedWindowTurns {
            nextStart = currentStart
        } else {
            let minStart = max(currentStart, nextEnd - Self.maxBoundedWindowTurns)
            nextStart = alignToUserRoundStart(atOrAfter: minStart, upperBound: max(minStart, currentEnd - 24))
        }
        let fetchLimit: Int? = nextEnd < historyTotal ? (nextEnd - nextStart) : nil

        ClientLog.shared.record("history", "newer_whole_round id=\(id) prev=\(currentStart)..<\(currentEnd) next=\(nextStart)..<\(nextEnd)")
        await loadHistory(fromIndex: nextStart, limit: fetchLimit)
        guard !stopped, conversationId == id else { return false }
        return (historyOffset + turns.count) > currentEnd
    }

    /// 从历史回看窗口一键回到最新尾部窗口。
    func returnToLatestWindow() async {
        guard !stopped, conversationId != nil, hasNewerHistory else { return }
        await loadHistory(forceLatest: true)
    }

    /// 根据骨架中的用户轮次边界计算整轮向上加载起点。
    private func computeWholeRoundStartIndex(before: Int, roundsPerBatch: Int) -> Int {
        guard before > 0 else { return 0 }
        let outline = navOutlineTurns
        guard !outline.isEmpty else {
            return max(0, before - 36)
        }
        let limit = min(before, outline.count)
        var userIndices: [Int] = []
        userIndices.reserveCapacity(64)
        for idx in 0..<limit where outline[idx].role == "user" {
            userIndices.append(idx)
        }
        guard !userIndices.isEmpty else {
            return 0
        }

        let currentStartsMidRound = turns.first.map { $0.role != "user" } ?? false
        let maxSoftRawTurns = 48

        if currentStartsMidRound {
            let currentRoundStart = userIndices[userIndices.count - 1]
            var chosen = currentRoundStart
            var extraRounds = 0
            var cursor = userIndices.count - 2
            while cursor >= 0 && extraRounds < max(0, roundsPerBatch - 1) {
                let candidate = userIndices[cursor]
                if before - candidate > maxSoftRawTurns {
                    break
                }
                chosen = candidate
                extraRounds += 1
                cursor -= 1
            }
            return chosen
        }

        var chosen = userIndices[userIndices.count - 1]
        var pickedRounds = 1
        var cursor = userIndices.count - 2
        while cursor >= 0 && pickedRounds < roundsPerBatch {
            let candidate = userIndices[cursor]
            if before - candidate > maxSoftRawTurns {
                break
            }
            chosen = candidate
            pickedRounds += 1
            cursor -= 1
        }
        return chosen
    }

    /// 根据骨架中的用户轮次边界计算整轮向下加载终点（不含）。
    private func computeWholeRoundEndIndex(after currentEnd: Int, roundsPerBatch: Int) -> Int {
        let total = max(historyTotal, navOutlineTurns.count)
        guard currentEnd < total else { return total }
        let outline = navOutlineTurns
        guard !outline.isEmpty else {
            return min(total, currentEnd + 36)
        }
        let bound = min(total, outline.count)
        var cursor = currentEnd
        // 若当前右边界截断在某轮助手回复中间，先补齐当前这一整轮。
        while cursor < bound && outline[cursor].role != "user" {
            cursor += 1
        }
        var pickedRounds = cursor > currentEnd ? 1 : 0
        let maxSoftRawTurns = 48
        while cursor < bound && pickedRounds < roundsPerBatch {
            var nextUser = cursor + 1
            while nextUser < bound && outline[nextUser].role != "user" {
                nextUser += 1
            }
            if pickedRounds > 0 && nextUser - currentEnd > maxSoftRawTurns {
                break
            }
            cursor = nextUser
            pickedRounds += 1
        }
        return min(total, max(cursor, min(total, currentEnd + 1)))
    }

    /// 将裁剪起点对齐到不晚于 `upperBound` 的用户轮起始下标，避免窗口开头出现半截助手消息。
    private func alignToUserRoundStart(atOrAfter candidate: Int, upperBound: Int) -> Int {
        let outline = navOutlineTurns
        guard !outline.isEmpty, candidate < outline.count else { return candidate }
        let limit = min(upperBound, outline.count - 1)
        if candidate <= limit {
            for idx in candidate...limit where outline[idx].role == "user" {
                return idx
            }
        }
        var back = min(candidate, outline.count - 1)
        while back > 0 && outline[back].role != "user" {
            back -= 1
        }
        return back
    }

    /// 计算围绕目标完整轮次 `[roundStart..<roundEnd)` 的紧凑有界加载窗口，避免长会话一次性挂载数百条消息。
    private func computeJumpWindow(roundStart: Int, roundEnd: Int, outline: [MessageTurn]) -> (from: Int, limit: Int?) {
        let total = max(historyTotal, outline.count)
        guard total > 0 else { return (0, nil) }
        let clampedStart = max(0, min(roundStart, total - 1))
        let clampedEnd = max(clampedStart + 1, min(roundEnd, total))

        // 向前最多附带 1 个用户轮次作上下文。
        var windowStart = clampedStart
        if clampedStart > 0 && !outline.isEmpty {
            var prevUser = clampedStart - 1
            while prevUser > 0 && outline[prevUser].role != "user" {
                prevUser -= 1
            }
            if outline[prevUser].role == "user" && (clampedEnd - prevUser) <= Self.jumpWindowMaxRawTurns {
                windowStart = prevUser
            }
        }

        // 向后附带 2~3 个完整用户轮次，保证阅读上下文流畅且总量有界。
        var windowEnd = clampedEnd
        var extraRounds = 0
        let bound = min(total, outline.count)
        let softMax = max(clampedEnd - windowStart + 8, Self.jumpWindowMaxRawTurns)
        while windowEnd < bound && extraRounds < 3 {
            var nextEnd = windowEnd + 1
            while nextEnd < bound && outline[nextEnd].role != "user" {
                nextEnd += 1
            }
            if nextEnd - windowStart > softMax {
                break
            }
            windowEnd = nextEnd
            extraRounds += 1
        }
        if bound < total && windowEnd - windowStart < Self.jumpWindowMaxRawTurns {
            windowEnd = min(total, windowStart + Self.jumpWindowMaxRawTurns)
        }
        let limit: Int? = windowEnd < total ? max(1, windowEnd - windowStart) : nil
        return (windowStart, limit)
    }

    /// 查找某个原始下标所属完整用户轮次的区间 `[start..<end)`。
    private func wholeRoundBounds(for rawIndex: Int, in outline: [MessageTurn]) -> (start: Int, end: Int) {
        guard !outline.isEmpty else { return (rawIndex, rawIndex + 1) }
        let clamped = max(0, min(rawIndex, outline.count - 1))
        var start = clamped
        while start > 0 && outline[start].role != "user" {
            start -= 1
        }
        var end = clamped + 1
        while end < outline.count && outline[end].role != "user" {
            end += 1
        }
        return (start, end)
    }

    /// 消息导航的大纲：拉取全会话轻量骨架，完整保留用于目录展示、长会话有界跳转与双向整轮分页。
    func loadNavOutlineIfNeeded(force: Bool = false) async {
        guard !stopped, let id = conversationId else { return }
        if !force && historyOffset == 0 && !hasNewerHistory { return }
        if !navOutlineTurns.isEmpty && navOutlineTurns.count >= max(historyTotal, historyOffset + turns.count) { return }
        if let existing = outlineLoadTask {
            await existing.value
            return
        }
        let hash = historyHash, revision = historyRevision
        loadingNavOutline = true
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.loadingNavOutline = false
                self.outlineLoadTask = nil
            }
            guard let allTurns = try? await self.client.getFolderConversationOutlineTurns(conversationId: id) else { return }
            guard !Task.isCancelled, !self.stopped, self.conversationId == id,
                  self.historyRevision == revision else { return }
            let prefixLimit = min(self.historyOffset, allTurns.count)
            self.outlineUserCount = allTurns.prefix(prefixLimit).reduce(0) { $0 + ($1.role == "user" ? 1 : 0) }
            if allTurns.count > self.historyTotal {
                self.historyTotal = allTurns.count
            }
            self.historyRevision += 1
            self.navOutlineTurns = allTurns
            if let cached = self.client.historyCache.object(forKey: self.cacheKey(id)), cached.hash == hash,
               allTurns.count < 4000 {
                cached.outline = allTurns
            }
        }
        outlineLoadTask = task
        await task.value
    }

    /// 定位导航目录中的目标消息：若不在当前窗口内，按目标轮附近紧凑有界窗口加载到位。
    func resolveNavTarget(_ target: String) async -> Bool {
        if turns.contains(where: { $0.id == target || $0.actionTurnId == target }) {
            return true
        }
        if navOutlineTurns.isEmpty || navOutlineTurns.count < historyTotal {
            await loadNavOutlineIfNeeded(force: true)
        }
        guard let index = navOutlineTurns.firstIndex(where: { $0.id == target || $0.actionTurnId == target }) else {
            return turns.contains(where: { $0.id == target || $0.actionTurnId == target })
        }
        let bounds = wholeRoundBounds(for: index, in: navOutlineTurns)
        let window = computeJumpWindow(roundStart: bounds.start, roundEnd: bounds.end, outline: navOutlineTurns)
        await loadHistory(fromIndex: window.from, limit: window.limit)
        return !stopped && turns.contains(where: { $0.id == target || $0.actionTurnId == target })
    }

    /// 按搜索命中坐标（`ConversationPlace`）有界加载目标轮次窗口，并返回最精准的可跳转消息 ID（区分用户消息与助手回复）。
    func resolveSearchPlace(_ place: ConversationPlace, role: String? = nil, query: String? = nil) async -> String? {
        if navOutlineTurns.isEmpty && (historyOffset > 0 || hasNewerHistory) {
            await loadNavOutlineIfNeeded(force: true)
        }
        let outline = !navOutlineTurns.isEmpty ? navOutlineTurns : turns

        // 1. 优先按 itemId 精确匹配；否则按逻辑用户轮次号 place.turnIndex 定位该轮范围。
        var roundBounds: (start: Int, end: Int)?
        if let exactIdx = outline.firstIndex(where: { $0.id == place.itemId || $0.actionTurnId == place.itemId }) {
            roundBounds = wholeRoundBounds(for: exactIdx, in: outline)
        } else {
            var currentRound = -1
            for (idx, turn) in outline.enumerated() where turn.role == "user" {
                currentRound += 1
                if currentRound == place.turnIndex {
                    roundBounds = wholeRoundBounds(for: idx, in: outline)
                    break
                }
            }
            if roundBounds == nil && place.turnIndex >= 0 && place.turnIndex < outline.count {
                roundBounds = wholeRoundBounds(for: place.turnIndex, in: outline)
            }
        }
        guard let bounds = roundBounds else { return nil }

        // 2. 若目标整轮尚未完全落在当前已加载窗口内，按紧凑有界窗口拉取。
        let currentEnd = historyOffset + turns.count
        let alreadyLoaded = bounds.start >= historyOffset && bounds.end <= currentEnd && !turns.isEmpty
        if !alreadyLoaded {
            let window = computeJumpWindow(roundStart: bounds.start, roundEnd: bounds.end, outline: outline)
            await loadHistory(fromIndex: window.from, limit: window.limit)
            guard !stopped else { return nil }
        }

        // 3. 在已加载的当前轮切片内锁定最精确的落地消息（区分用户/助手并优先含关键词的 turn）。
        let localStart = max(0, bounds.start - historyOffset)
        let localEnd = min(turns.count, max(localStart, bounds.end - historyOffset))
        let slice = localStart < localEnd ? Array(turns[localStart..<localEnd]) : turns
        if let exact = slice.first(where: { $0.id == place.itemId || $0.actionTurnId == place.itemId }) {
            return exact.id
        }

        let preferredRole: String?
        switch role {
        case "owner", "user": preferredRole = "user"
        case "agent", "assistant": preferredRole = "assistant"
        default: preferredRole = nil
        }

        func turnPlainText(_ turn: MessageTurn) -> String {
            turn.blocks.compactMap { block -> String? in
                switch block {
                case .text(let s): return s
                case .thinking(let s): return s
                default: return nil
                }
            }.joined(separator: "\n")
        }

        if let query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let preferredRole,
               let matched = slice.first(where: { $0.role == preferredRole && SearchTermHighlighter.containsMatch(in: turnPlainText($0), query: query) }) {
                return matched.id
            }
            if let matched = slice.first(where: { SearchTermHighlighter.containsMatch(in: turnPlainText($0), query: query) }) {
                return matched.id
            }
        }
        if let preferredRole, let matched = slice.first(where: { $0.role == preferredRole }) {
            return matched.id
        }
        return slice.first?.id ?? outline[bounds.start].id
    }

    /// 按逻辑轮次序号（从 0 开始计完整用户轮次）有界加载并定位到目标消息 ID。
    func resolveUserRoundIndex(_ roundIndex: Int) async -> String? {
        await resolveSearchPlace(ConversationPlace(turnIndex: roundIndex, itemId: ""))
    }

    /// 解析全局全文搜索命中记录，按有界窗口加载历史并返回可滚动跳转的消息 ID。
    func locateAndLoadSearchMatch(matchId: Int64, query: String? = nil) async -> String? {
        guard !stopped, let id = conversationId else { return nil }
        guard let place = try? await client.conversationSearchLocate(
            conversationId: id,
            matchId: matchId,
            connectionId: connectionIdValue
        ) else {
            return nil
        }
        guard !stopped, conversationId == id else { return nil }
        return await resolveSearchPlace(place, role: nil, query: query)
    }

    /// 在当前会话内进行全文查找（覆盖用户与助手回复）。
    func findInConversation(query: String) async -> [ConversationFindMatch] {
        guard !stopped, let id = conversationId else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return (try? await client.conversationFind(
            conversationId: id,
            query: trimmed,
            connectionId: connectionIdValue
        )) ?? []
    }

    func refreshChildConversations() async {
        guard !stopped, let id = conversationId else { return }
        guard let children = try? await client.listChildConversations(parentConversationId: id) else { return }
        guard !stopped, conversationId == id else { return }
        var agents = subagents.filter { agent in
            if case .childConversation = agent.source { return false }
            return true
        }
        for child in children where child.parentId == nil || child.parentId == id {
            let label = child.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let status = SubagentItem.normalizedStatus(child.status)
            agents.append(SubagentItem(
                id: "conv-\(child.id)", source: .childConversation(conversationId: child.id),
                title: label.isEmpty ? "\(child.agentType.capitalized) 子会话 #\(child.id)" : label,
                agentName: child.agentType.capitalized, prompt: nil, status: status,
                thinkingText: "", outputText: "", toolCalls: [], childConversationId: child.id,
                childSessionId: child.agentType == agentType && supportsNativeChildren ? GrokChildReference.clean(child.externalId) : nil,
                parentToolUseId: child.parentToolUseId,
                activityDate: ChineseTime.parseDate(child.updatedAt) ?? ChineseTime.parseDate(child.createdAt)
            ))
        }
        if subagents != agents { subagents = agents }
    }

    func loadNativeChildTurns(sessionId: String) async throws -> [MessageTurn] {
        try await client.nativeChildTranscript(agentType: agentType, sessionId: sessionId).turns
    }

    func loadChildConversationTurns(conversationId childId: Int) async -> [MessageTurn] {
        guard let detail = try? await client.getFolderConversation(conversationId: childId, tailTurns: 60) else {
            return []
        }
        return detail.turns
    }

    func stopAsyncTask(_ taskId: String) async {
        guard let cid = connectionIdValue else { return }
        do {
            try await client.stopAsyncTask(connectionId: cid, taskId: taskId)
            if let idx = asyncTasks.firstIndex(where: { $0.taskId == taskId }) {
                asyncTasks[idx].state = "stopped"
            }
        } catch {
            noticeMessage = "停止后台任务失败：\(readable(error))"
        }
    }

    func clearSettledAsyncTasks() {
        let settled = backgroundTasks.filter { !$0.isRunning }
        let ids = Set(settled.map(\.taskId))
        var history = taskHistory
        for task in settled {
            history.clear(task.taskId, revision: task.revision, connection: connectionId, seq: lastAppliedSeq)
        }
        asyncTasks.removeAll { ids.contains($0.taskId) }
    }

    /// 读取后台任务日志：优先调用 v0.61 `acp_read_task_output` 获取尾部追尾内容，
    /// 避免大日志文件超出单文件读取上限；不可用时回退到文件直读。
    func loadTaskOutput(task: AsyncTaskRecord) async throws -> String {
        if let cid = connectionIdValue {
            if let chunk = try? await client.readTaskOutput(connectionId: cid, taskId: task.taskId, offset: 0, maxBytes: 256 * 1024) {
                if !chunk.text.isEmpty || chunk.size == 0 {
                    return chunk.text
                }
            }
        }
        if let path = task.outputFilePath, !path.isEmpty {
            return try await loadTaskOutputFile(path: path)
        }
        return task.outputTail ?? ""
    }

    func loadTaskOutputFile(path: String) async throws -> String {
        let encoded = try await client.readFileBase64(path: path, maxBytes: 16 * 1024 * 1024)
        guard let data = Data(base64Encoded: encoded) else { throw CocoaError(.fileReadCorruptFile) }
        return String(decoding: data, as: UTF8.self)
    }

    func send(
        text: String,
        attachments: [PromptAttachment],
        ksSelectedTerms: Set<String> = [],
        ksRules: [KsPreviewRule] = [],
        ksOptimisticSpans: [[KsRewriteSpan]]? = nil,
        rewind: RewindTargetPayload? = nil
    ) async {
        ClientLog.shared.record("chat", "send id=\(conversationId ?? 0) chars=\(text.count) files=\(attachments.count)")
        guard !isCompacting else { return }
        let blocks = PromptBlocks.blocks(text: text, attachments: attachments)
        if blocks.isEmpty { return }
        if hasNewerHistory {
            await returnToLatestWindow()
        }
        reconcileTerminalSnapshot = false
        workspaceSyncTask?.cancel()
        promptSuggestion = nil
        completedSummary = nil
        let shown = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let optimisticImages: [PendingUserImage] = attachments.compactMap { att -> PendingUserImage? in
            guard att.isImage, let data = att.previewData, !data.isEmpty else { return nil }
            return PendingUserImage(id: att.id.uuidString, data: data, mimeType: att.mimeType ?? "image/jpeg")
        }
        let display = PromptBlocks.message(text: shown, attachments: attachments)
        let optimistic: String? = display.isEmpty ? (optimisticImages.isEmpty ? "[附件]" : nil) : display
        let clientMessageId = UUID().uuidString
        promptMessageId = clientMessageId
        pendingUserText = optimistic
        pendingUserKeysmithSpans = ksOptimisticSpans
        pendingUserImages = optimisticImages
        optimisticUserText = optimistic
        isPrompting = true
        let startMs = Int64(Date().timeIntervalSince1970 * 1000)
        turnEpoch &+= 1
        let sendingEpoch = turnEpoch
        cancelRequestedEpoch = nil
        isCancelling = false
        cancelGuardTask?.cancel()
        cancelGuardTask = nil
        turnStartedAtMs = startMs
        onTurnStartedChanged?(conversationId, startMs)
        if let id = conversationId {
            onConversationStatusChanged?(id, "in_progress")
        }
        errorMessage = nil

        var announced = false
        func finishUnsentTurn(cancelled: Bool) {
            guard turnEpoch == sendingEpoch, turnStartedAtMs != nil else { return }
            if announced {
                emitActivity(state: cancelled ? CodegActivityState.cancelled : CodegActivityState.failed,
                             turnId: nil, phaseLabel: cancelled ? "已取消" : "发送失败", summaryText: "", forceRefresh: true)
            }
            isPrompting = false
            isCancelling = false
            promptMessageId = nil
            pendingUserText = nil
            pendingUserKeysmithSpans = nil
            pendingUserImages = []
            optimisticUserText = nil
            turnStartedAtMs = nil
            onTurnStartedChanged?(conversationId, nil)
            if let id = conversationId {
                onConversationStatusChanged?(id, "cancelled")
            }
        }

        let currentDraft = QueuedFollowupMessage(
            text: text,
            attachments: attachments,
            ksSelectedTerms: ksSelectedTerms,
            ksRules: ksRules,
            ksOptimisticSpans: ksOptimisticSpans
        )

        do {
            if case .closed = phase {
                await reconnect()
            } else if case .failed = phase {
                await reconnect()
            }
            if cancelRequestedEpoch == sendingEpoch {
                finishUnsentTurn(cancelled: true)
                return
            }
            if connectionIdValue == nil || conversationId == nil {
                if conversationId == nil {
                    if let targetFolderId = folderId {
                        let newId = try await client.createConversation(
                            folderId: targetFolderId,
                            agentType: agentType
                        )
                        conversationId = newId
                        if title == nil {
                            title = shown.isEmpty ? folderName : String(shown.prefix(36))
                        }
                        onTurnStartedChanged?(conversationId, startMs)
                        onConversationStatusChanged?(newId, "in_progress")
                        onConversationChanged?()
                    } else {
                        let created = try await client.createChatConversation(agentType: agentType)
                        conversationId = created.conversationId
                        folderId = created.folderId
                        folderName = created.folder.name
                        folderPath = Self.workingDirectory(created.folder.path)
                        workingDir = folderPath
                        if title == nil { title = created.folder.name }
                        onTurnStartedChanged?(conversationId, startMs)
                        onConversationStatusChanged?(created.conversationId, "in_progress")
                        onConversationChanged?()
                    }
                }
                if cancelRequestedEpoch == sendingEpoch {
                    finishUnsentTurn(cancelled: true)
                    return
                }
                await connectIfNeeded()
            }
            if cancelRequestedEpoch == sendingEpoch {
                finishUnsentTurn(cancelled: true)
                return
            }
            let cid = connectionIdValue
            if cid == nil && conversationId == nil {
                finishUnsentTurn(cancelled: false)
                if errorMessage == nil { errorMessage = "尚未连接到代理" }
                return
            }
            // 在建连后、发送前同步 Keysmith 跳过词，避免与后端重写竞争。
            if let cid {
                await syncKeysmithBeforePrompt(
                    connectionId: cid,
                    selected: ksSelectedTerms,
                    rules: ksRules
                )
            }
            if cancelRequestedEpoch == sendingEpoch {
                finishUnsentTurn(cancelled: true)
                return
            }
            announced = true
            emitActivity(
                state: CodegActivityState.running,
                turnId: nil,
                phaseLabel: "正在处理中",
                summaryText: "",
                newTurn: true,
                forceRefresh: true
            )
            do {
                try await client.prompt(
                    connectionId: cid,
                    blocks: blocks,
                    folderId: folderId,
                    conversationId: conversationId,
                    clientMessageId: clientMessageId,
                    rewind: rewind
                )
            } catch let api as CodegAPIError where api.isConnectionReplaced {
                // 会话已切换至另一连接，跟随新连接后复用相同 clientMessageId 重试发送。
                if let followed = await followConversationConnection(),
                   cancelRequestedEpoch != sendingEpoch {
                    try await client.prompt(
                        connectionId: followed,
                        blocks: blocks,
                        folderId: folderId,
                        conversationId: conversationId,
                        clientMessageId: clientMessageId,
                        rewind: rewind
                    )
                } else {
                    throw api
                }
            }
            // 预约了跨智能体切换时，发送完成后主动刷新来源与连接绑定。
            if nextAgentPick != nil {
                Task { [weak self] in
                    await self?.refreshConversationSource(includeSwitchOptions: false)
                    _ = await self?.followConversationConnection()
                }
            }
        } catch is CancellationError {
            finishUnsentTurn(cancelled: true)
            return
        } catch let api as CodegAPIError {
            guard turnEpoch == sendingEpoch else { return }
            if let sourceError = api.sourceError {
                switch sourceError {
                case .sourceBusy(let tasks):
                    finishUnsentTurn(cancelled: true)
                    let target = nextAgentPick
                    let targetInstance = target?.instance ?? agentInstance ?? agentType
                    deferredSendDraft = currentDraft
                    pendingBusySwitch = PendingBusySwitch(
                        targetAgent: targetInstance.agentTypeFromInstance,
                        targetInstance: targetInstance,
                        targetModel: target?.model,
                        targetStart: target?.start ?? SwitchStart(),
                        tasks: tasks,
                        retrySend: true
                    )
                    return
                case .sourceNotSwitched(let to, let message, let why, let mode):
                    finishUnsentTurn(cancelled: true)
                    if why == "mode" {
                        pendingModeNotice = PendingModeNotice(
                            targetAgent: to.agentTypeFromInstance,
                            targetInstance: to,
                            mode: mode,
                            message: message
                        )
                        showTransientNotice("请在会话设置中确认目标智能体权限模式后再发送")
                    } else if why == "unsettled" {
                        Task { [weak self] in await self?.refreshConversationSource(includeSwitchOptions: false) }
                        showTransientNotice("上一次跨智能体切换尚未确认，请先决定继续或撤回")
                    } else {
                        errorMessage = message
                    }
                    return
                default:
                    break
                }
            }
            finishUnsentTurn(cancelled: false)
            errorMessage = readable(api)
        } catch {
            guard turnEpoch == sendingEpoch else { return }
            finishUnsentTurn(cancelled: false)
            errorMessage = readable(error)
        }
    }

    /// 终止当前生成回合：兼容建连中取消、连接切换跟随、失效连接收敛与超时核验。
    func cancel() async {
        guard isPrompting || isCompacting else { return }
        guard !isCancelling else { return }
        isCancelling = true
        let endingEpoch = turnEpoch
        cancelRequestedEpoch = endingEpoch
        ClientLog.shared.record("chat", "cancel id=\(conversationId ?? 0) cid=\(connectionIdValue ?? "nil")")

        var targetCid = connectionIdValue
        if targetCid == nil, conversationId != nil {
            targetCid = await followConversationConnection()
        }
        guard let cid = targetCid else {
            // 尚未真正建立连接（例如仍在建连/创建会话阶段），直接本地收敛。
            settleCancelledLocally(endingEpoch: endingEpoch)
            return
        }

        do {
            try await client.cancel(connectionId: cid)
            scheduleCancelConvergenceGuard(endingEpoch: endingEpoch)
        } catch let api as CodegAPIError where api.isConnectionReplaced {
            if let followed = await followConversationConnection() {
                do {
                    try await client.cancel(connectionId: followed)
                    scheduleCancelConvergenceGuard(endingEpoch: endingEpoch)
                } catch {
                    handleCancelFailure(error, endingEpoch: endingEpoch)
                }
            } else {
                settleCancelledLocally(endingEpoch: endingEpoch)
            }
        } catch let api as CodegAPIError where api.isConnectionNotFound {
            // 服务端连接已不存在，立即收敛本地状态避免界面卡在运行态。
            settleCancelledLocally(endingEpoch: endingEpoch)
            Task { [weak self] in await self?.loadHistory() }
        } catch {
            // 若会话实际已转移至新连接，优先切往新连接再补停一次。
            if let followed = await followConversationConnection(), followed != cid {
                do {
                    try await client.cancel(connectionId: followed)
                    scheduleCancelConvergenceGuard(endingEpoch: endingEpoch)
                    return
                } catch {
                    handleCancelFailure(error, endingEpoch: endingEpoch)
                    return
                }
            }
            handleCancelFailure(error, endingEpoch: endingEpoch)
        }
    }

    private func handleCancelFailure(_ error: Error, endingEpoch: UInt64) {
        guard turnEpoch == endingEpoch else { return }
        if let api = error as? CodegAPIError, api.isConnectionNotFound {
            settleCancelledLocally(endingEpoch: endingEpoch)
            Task { [weak self] in await self?.loadHistory() }
            return
        }
        isCancelling = false
        showTransientNotice("停止生成失败：\(readable(error))")
    }

    private func settleCancelledLocally(endingEpoch: UInt64) {
        guard turnEpoch == endingEpoch else { return }
        cancelGuardTask?.cancel()
        cancelGuardTask = nil
        clearTurnState()
        finalizeRunningInlineSubagents(status: "cancelled")
        turnStartedAtMs = nil
        onTurnStartedChanged?(conversationId, nil)
        if let id = conversationId {
            onConversationStatusChanged?(id, "cancelled")
        }
        emitActivity(
            state: CodegActivityState.cancelled,
            turnId: nil,
            phaseLabel: "已停止生成",
            summaryText: "",
            forceRefresh: true
        )
    }

    /// 发送取消指令后如短时间内未收到回合结束帧，主动与服务端对齐真实状态避免按钮卡死。
    private func scheduleCancelConvergenceGuard(endingEpoch: UInt64) {
        cancelGuardTask?.cancel()
        cancelGuardTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, let self, !self.stopped,
                  self.turnEpoch == endingEpoch, self.isPrompting, self.isCancelling else { return }
            if let id = self.conversationId {
                do {
                    let info = try await self.client.findConversationConnection(
                        conversationId: id,
                        agentType: self.agentType,
                        sessionId: self.resumeSessionId,
                        follow: true
                    )
                    guard !Task.isCancelled, !self.stopped,
                          self.turnEpoch == endingEpoch, self.isPrompting else { return }
                    if let cid = info?.connectionId {
                        if cid != self.connectionIdValue {
                            self.adoptReplacedConnection(
                                byConnectionId: cid,
                                instance: info?.agentInstance ?? self.agentType
                            )
                        } else if self.socket?.state == .open {
                            self.reconcileTerminalSnapshot = true
                            self.attach(sinceSeq: nil)
                        } else {
                            self.reconcileTerminalSnapshot = true
                            self.resumeSocket()
                        }
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        guard !Task.isCancelled, !self.stopped,
                              self.turnEpoch == endingEpoch, self.isPrompting, self.isCancelling else { return }
                        self.isCancelling = false
                    } else {
                        self.settleCancelledLocally(endingEpoch: endingEpoch)
                        await self.loadHistory()
                    }
                } catch {
                    if self.turnEpoch == endingEpoch {
                        self.isCancelling = false
                    }
                }
            } else {
                self.isCancelling = false
            }
        }
    }

    /// 生成中途插话：v0.61.0 全智能体（含 Grok）统一走 `submit_session_feedback`。
    @discardableResult
    func sendFeedback(
        text: String,
        attachments: [PromptAttachment],
        ksSelectedTerms: Set<String> = [],
        ksRules: [KsPreviewRule] = [],
        ksOptimisticSpans: [[KsRewriteSpan]]? = nil
    ) async -> Bool {
        guard !isCompacting else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return false }
        guard isPrompting, var cid = connectionIdValue else {
            await send(
                text: text,
                attachments: attachments,
                ksSelectedTerms: ksSelectedTerms,
                ksRules: ksRules,
                ksOptimisticSpans: ksOptimisticSpans
            )
            return true
        }
        await syncKeysmithBeforePrompt(connectionId: cid, selected: ksSelectedTerms, rules: ksRules)
        let blocks = attachments.isEmpty ? nil : PromptBlocks.blocks(text: trimmed, attachments: attachments)
        let feedbackImages: [PendingUserImage] = attachments.compactMap { att -> PendingUserImage? in
            guard att.isImage, let data = att.previewData, !data.isEmpty else { return nil }
            return PendingUserImage(id: att.id.uuidString, data: data, mimeType: att.mimeType ?? "image/jpeg")
        }
        let body = PromptBlocks.message(text: trimmed, attachments: attachments)
        let apiText = body.isEmpty ? "[附件]" : body
        let requestId = UUID().uuidString
        let started = turnStartedAtMs
        do {
            let outcome: (kind: String, item: LiveFeedbackBubble?, reason: String?)
            do {
                outcome = try await client.submitSessionFeedback(
                    connectionId: cid,
                    text: apiText,
                    blocks: blocks,
                    requestId: requestId
                )
            } catch let api as CodegAPIError where api.isConnectionReplaced {
                if let followed = await followConversationConnection() {
                    cid = followed
                    outcome = try await client.submitSessionFeedback(
                        connectionId: cid,
                        text: apiText,
                        blocks: blocks,
                        requestId: requestId
                    )
                } else {
                    throw api
                }
            }
            if outcome.kind == "rerouted" {
                if isPrompting {
                    enqueueFollowup(
                        text: trimmed,
                        attachments: attachments,
                        ksSelectedTerms: ksSelectedTerms,
                        ksRules: ksRules,
                        ksOptimisticSpans: ksOptimisticSpans,
                        reason: "当前回合无法接收插话，已排队"
                    )
                    return true
                }
                await send(
                    text: text,
                    attachments: attachments,
                    ksSelectedTerms: ksSelectedTerms,
                    ksRules: ksRules,
                    ksOptimisticSpans: ksOptimisticSpans
                )
                return true
            }
            if outcome.kind == "denied" {
                let reason = outcome.reason?.trimmingCharacters(in: .whitespacesAndNewlines)
                showTransientNotice((reason?.isEmpty == false) ? "插话被拒绝：\(reason!)" : "插话已被拒绝")
                return false
            }
            guard outcome.kind == "submitted" else {
                showTransientNotice("插话未被接受")
                return false
            }
            if isPrompting, connectionIdValue == cid, started == turnStartedAtMs {
                if let item = outcome.item {
                    guard item.isVisible else {
                        showTransientNotice("插话未确认：\(item.status)")
                        return false
                    }
                    let mergedImages = item.images.isEmpty ? feedbackImages : item.images
                    liveBlocks.adoptFeedback(LiveFeedbackBubble(
                        id: item.id,
                        text: item.text.isEmpty ? apiText : item.text,
                        images: mergedImages,
                        status: item.status
                    ))
                } else {
                    liveBlocks.adoptFeedback(LiveFeedbackBubble(
                        id: requestId,
                        text: apiText,
                        images: feedbackImages,
                        status: "queued"
                    ))
                }
            }
            showTransientNotice("已发送插话")
        } catch let err as CodegAPIError where err.status == 400 || err.status == 409 {
            if !isPrompting {
                await send(
                    text: text,
                    attachments: attachments,
                    ksSelectedTerms: ksSelectedTerms,
                    ksRules: ksRules,
                    ksOptimisticSpans: ksOptimisticSpans
                )
            } else if !attachments.isEmpty {
                enqueueFollowup(
                    text: trimmed,
                    attachments: attachments,
                    ksSelectedTerms: ksSelectedTerms,
                    ksRules: ksRules,
                    ksOptimisticSpans: ksOptimisticSpans,
                    reason: "当前智能体不支持带附件插话，已自动转为排队发送"
                )
            } else {
                showTransientNotice("插话失败：\(err.message)")
                return false
            }
        } catch {
            showTransientNotice("插话未确认：\(readable(error))")
            return false
        }
        return true
    }

    func enqueueFollowup(
        text: String,
        attachments: [PromptAttachment],
        ksSelectedTerms: Set<String> = [],
        ksRules: [KsPreviewRule] = [],
        ksOptimisticSpans: [[KsRewriteSpan]]? = nil,
        reason: String? = nil
    ) {
        queuedMessages.append(QueuedFollowupMessage(
            text: text,
            attachments: attachments,
            ksSelectedTerms: ksSelectedTerms,
            ksRules: ksRules,
            ksOptimisticSpans: ksOptimisticSpans
        ))
        if let reason, !reason.isEmpty {
            showTransientNotice(reason)
        }
    }

    func removeQueuedMessage(_ id: UUID) {
        queuedMessages.removeAll { $0.id == id }
    }

    /// Cancels the in-flight turn so queued messages auto-send immediately.
    func stopTurnAndFlushQueue() async {
        guard !queuedMessages.isEmpty else { return }
        if isPrompting {
            await cancel()
            for _ in 0..<20 {
                if !isPrompting { break }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            if !isPrompting && !queuedMessages.isEmpty {
                await flushNextQueuedMessageIfNeeded()
            }
        } else {
            await flushNextQueuedMessageIfNeeded()
        }
    }

    private func flushNextQueuedMessageIfNeeded() async {
        guard !stopped, !isPrompting, !queuedMessages.isEmpty else { return }
        let next = queuedMessages.removeFirst()
        await send(
            text: next.text,
            attachments: next.attachments,
            ksSelectedTerms: next.ksSelectedTerms,
            ksRules: next.ksRules,
            ksOptimisticSpans: next.ksOptimisticSpans
        )
    }

    private func showTransientNotice(_ message: String) {
        noticeMessage = message
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if self?.noticeMessage == message {
                self?.noticeMessage = nil
            }
        }
    }

    func setMode(_ modeId: String) async {
        preferredModeId = modeId
        if let existing = modes {
            modes = SessionModeStateInfo(currentModeId: modeId, availableModes: existing.availableModes)
        }
        guard let cid = connectionIdValue else { return }
        do {
            try await client.setMode(connectionId: cid, modeId: modeId)
        } catch {
            errorMessage = readable(error)
        }
    }

    func setConfigOption(id configId: String, value valueId: String) async {
        preferredConfigValues[configId] = valueId
        guard let cid = connectionIdValue else { return }
        do {
            let taken = try await client.setConfigOption(connectionId: cid, configId: configId, valueId: valueId)
            if taken {
                heldConfigValues.removeValue(forKey: configId)
            } else {
                heldConfigValues[configId] = valueId
                showTransientNotice("已暂存设置，将在当前回合结束后生效")
            }
        } catch {
            errorMessage = readable(error)
        }
    }

    /// 当服务端下发最新配置项后，移除已同步生效的暂存标记。
    private func reconcileHeldConfigValues(with options: [SessionConfigOptionInfo]) {
        guard !heldConfigValues.isEmpty else { return }
        if !isPrompting {
            heldConfigValues.removeAll()
            return
        }
        for option in options {
            guard let held = heldConfigValues[option.id] else { continue }
            switch option.kind {
            case .select(let info):
                if info.currentValue == held { heldConfigValues.removeValue(forKey: option.id) }
            case .boolean(let info):
                if (info.currentValue ? "true" : "false") == held { heldConfigValues.removeValue(forKey: option.id) }
            }
        }
    }

    // MARK: - 已有会话下一条消息切换智能体

    /// 刷新会话来源状态，可选同时拉取可切换的目标智能体列表。
    func refreshConversationSource(includeSwitchOptions: Bool = false) async {
        guard !stopped, let id = conversationId else { return }
        if let source = try? await client.conversationSourceGet(conversationId: id),
           !stopped, conversationId == id {
            applyConversationSource(source)
        }
        guard includeSwitchOptions, !stopped, conversationId == id else { return }
        isLoadingAgentSwitchOptions = true
        defer { isLoadingAgentSwitchOptions = false }
        if let options = try? await client.agentSwitchOptions(conversationId: id),
           !stopped, conversationId == id {
            agentSwitchOptions = options
        }
    }

    /// 应用服务端返回或广播的 `ConversationSource`。
    func applyConversationSource(_ source: ConversationSource) {
        guard !stopped, conversationId == source.conversationId else { return }
        conversationSource = source
        agentInstance = source.instance
        updateAgentIdentity(agentType: source.agentType, instance: source.instance)
        if source.next == nil || source.next?.agentType == agentType {
            pendingModeNotice = nil
        }
        Task { [weak self] in await self?.refreshConfiguredContextCapacity() }
    }

    /// 拉取模型提供方配置，用配置的上下文窗口修正服务端上报的旧默认窗口。
    func refreshConfiguredContextCapacity(force: Bool = false) async {
        guard !stopped, let modelId = currentModelId, !modelId.isEmpty else { return }
        guard force || contextCapacityModelId != modelId || configuredContextCapacity == nil else { return }
        if modelProviderConfigs == nil || force {
            if let providers = try? await client.listModelProviderConfigs() {
                modelProviderConfigs = providers
            }
        }
        guard !stopped, currentModelId == modelId else { return }
        guard let providers = modelProviderConfigs else { return }

        let sourceInstance = conversationSource?.instance ?? agentInstance
        var resolved: Int?
        if let sourceInstance, !sourceInstance.isEmpty {
            for provider in providers where provider.sources.contains(where: { $0.instance == sourceInstance }) {
                if let window = provider.models.first(where: { $0.id == modelId })?.contextWindow, window > 0 {
                    resolved = window
                    break
                }
            }
        }
        if resolved == nil {
            let candidates = providers.compactMap { provider in
                provider.models.first(where: { $0.id == modelId })?.contextWindow
            }.filter { $0 > 0 }
            if Set(candidates).count == 1 {
                resolved = candidates.first
            }
        }
        let normalized = (resolved ?? 0) > 0 ? resolved : nil
        contextCapacityModelId = modelId
        if configuredContextCapacity != normalized {
            configuredContextCapacity = normalized
            var updated = contextUsage
            updated.configuredCapacity = normalized
            contextUsage = updated
        }
    }

    private func preserveConfiguredCapacity() -> ChatContextUsage {
        var fresh = ChatContextUsage()
        fresh.configuredCapacity = configuredContextCapacity
        return fresh
    }

    /// 预约下一条消息切换为指定智能体；若选回当前智能体则撤回预约。
    func selectNextAgent(
        _ option: AgentOption,
        stopBackgroundWork: Bool = false,
        allowUnlistedMode: Bool = false
    ) async {
        guard let id = conversationId else { return }
        if option.agent == agentType {
            await cancelNextAgentSwitch()
            return
        }
        guard let targetInstance = option.instance, !targetInstance.isEmpty else {
            showTransientNotice("目标智能体当前没有可用的接入来源")
            return
        }
        var start = option.start
        if allowUnlistedMode {
            start.unlistedOk = true
        }
        await performSourceSwitch(
            conversationId: id,
            targetAgent: option.agent,
            targetInstance: targetInstance,
            model: option.model,
            start: start,
            stopBackgroundWork: stopBackgroundWork,
            retrySend: false
        )
    }

    /// 撤回“下一条消息切换智能体”的预约，恢复由当前智能体继续。
    func cancelNextAgentSwitch() async {
        guard let id = conversationId else { return }
        let currentInstance = conversationSource?.instance ?? agentInstance ?? agentType
        isSwitchingAgent = true
        defer { isSwitchingAgent = false }
        do {
            let updated = try await client.sourceSwitch(
                conversationId: id,
                to: currentInstance,
                model: nil,
                when: "next_message",
                stopBackgroundWork: nil,
                start: nil
            )
            applyConversationSource(updated)
            pendingModeNotice = nil
            pendingBusySwitch = nil
            showTransientNotice("已取消下一条消息切换")
        } catch {
            showTransientNotice("取消切换失败：\(readable(error))")
        }
    }

    /// 更新已预约目标智能体的模型或动态配置项（如思考强度），写入 `source_switch`。
    func updateNextAgentConfig(optionId: String, value: String, isModelOption: Bool) async {
        guard let id = conversationId, let pick = nextAgentPick else { return }
        var nextModel = pick.model
        var nextStart = pick.start
        if isModelOption {
            nextModel = value
        } else {
            nextStart.options[optionId] = value
        }
        await performSourceSwitch(
            conversationId: id,
            targetAgent: pick.agentType,
            targetInstance: pick.instance,
            model: nextModel,
            start: nextStart,
            stopBackgroundWork: false,
            retrySend: false
        )
    }

    /// 更新已预约目标智能体的权限模式，写入 `source_switch`。
    func updateNextAgentMode(_ modeId: String) async {
        guard let id = conversationId, let pick = nextAgentPick else { return }
        var nextStart = pick.start
        nextStart.mode = modeId
        await performSourceSwitch(
            conversationId: id,
            targetAgent: pick.agentType,
            targetInstance: pick.instance,
            model: pick.model,
            start: nextStart,
            stopBackgroundWork: false,
            retrySend: false
        )
    }

    /// 确认目标智能体存在更高或未知权限模式（`asks_mode` / `unlisted_ok`）。
    func confirmNextAgentUnlistedMode() async {
        guard let id = conversationId, let pick = nextAgentPick else { return }
        var nextStart = pick.start
        nextStart.unlistedOk = true
        await performSourceSwitch(
            conversationId: id,
            targetAgent: pick.agentType,
            targetInstance: pick.instance,
            model: pick.model,
            start: nextStart,
            stopBackgroundWork: false,
            retrySend: false
        )
    }

    /// 用户确认停止后台任务后继续切换（必要时自动重发被拦截的消息）。
    func confirmBusySwitch() async {
        guard let pending = pendingBusySwitch, let id = conversationId else { return }
        pendingBusySwitch = nil
        let succeeded = await performSourceSwitch(
            conversationId: id,
            targetAgent: pending.targetAgent,
            targetInstance: pending.targetInstance,
            model: pending.targetModel,
            start: pending.targetStart,
            stopBackgroundWork: true,
            retrySend: pending.retrySend
        )
        if succeeded, pending.retrySend, let draft = deferredSendDraft {
            deferredSendDraft = nil
            await send(
                text: draft.text,
                attachments: draft.attachments,
                ksSelectedTerms: draft.ksSelectedTerms,
                ksRules: draft.ksRules,
                ksOptimisticSpans: draft.ksOptimisticSpans
            )
        }
    }

    func dismissBusySwitch() {
        pendingBusySwitch = nil
        deferredSendDraft = nil
    }

    /// 结算未决的跨智能体切换：`goesOn == true` 继续用目标智能体，`false` 退回原智能体并取回原消息。
    @discardableResult
    func settleUnsettledAgentSwitch(goesOn: Bool) async -> SettledMessage? {
        guard let id = conversationId else { return nil }
        isSwitchingAgent = true
        defer { isSwitchingAgent = false }
        do {
            let settled = try await client.agentSwitchSettle(conversationId: id, goesOn: goesOn)
            applyConversationSource(settled.source)
            _ = await followConversationConnection()
            if let message = settled.message, !message.text.isEmpty {
                onRecoverDraftText?(message.text)
                showTransientNotice("已撤回切换并恢复原消息")
            } else {
                showTransientNotice(goesOn ? "已确认由目标智能体继续" : "已退回原智能体")
            }
            onConversationChanged?()
            return settled.message
        } catch {
            showTransientNotice("处理切换状态失败：\(readable(error))")
            return nil
        }
    }

    @discardableResult
    private func performSourceSwitch(
        conversationId id: Int,
        targetAgent: String,
        targetInstance: String,
        model: String?,
        start: SwitchStart,
        stopBackgroundWork: Bool,
        retrySend: Bool
    ) async -> Bool {
        isSwitchingAgent = true
        defer { isSwitchingAgent = false }
        do {
            let updated = try await client.sourceSwitch(
                conversationId: id,
                to: targetInstance,
                model: model,
                when: "next_message",
                stopBackgroundWork: stopBackgroundWork ? true : nil,
                start: start.isEmpty ? nil : start
            )
            applyConversationSource(updated)
            pendingModeNotice = nil
            return true
        } catch let api as CodegAPIError {
            if let sourceError = api.sourceError {
                switch sourceError {
                case .sourceBusy(let tasks):
                    pendingBusySwitch = PendingBusySwitch(
                        targetAgent: targetAgent,
                        targetInstance: targetInstance,
                        targetModel: model,
                        targetStart: start,
                        tasks: tasks,
                        retrySend: retrySend
                    )
                    return false
                case .sourceNotSwitched(let to, let message, let why, let mode):
                    if why == "mode" {
                        pendingModeNotice = PendingModeNotice(
                            targetAgent: to.agentTypeFromInstance,
                            targetInstance: to,
                            mode: mode,
                            message: message
                        )
                    }
                    showTransientNotice(message)
                    return false
                default:
                    break
                }
            }
            showTransientNotice("切换智能体失败：\(readable(api))")
            return false
        } catch {
            showTransientNotice("切换智能体失败：\(readable(error))")
            return false
        }
    }

    private func updateAgentIdentity(agentType newType: String, instance newInstance: String?) {
        let trimmed = newType.trimmingCharacters(in: .whitespacesAndNewlines)
        let previousType = agentType
        let previousInstance = agentInstance
        if !trimmed.isEmpty, self.agentType != trimmed {
            self.agentType = trimmed
            if let resolved = agentNameResolver?(trimmed), !resolved.isEmpty {
                self.agentDisplayName = resolved
            } else {
                self.agentDisplayName = trimmed
            }
        }
        if let newInstance, !newInstance.isEmpty {
            self.agentInstance = newInstance
        }
        if agentType != previousType || agentInstance != previousInstance {
            promptSuggestion = nil
            lastTurnSummary = nil
            feedbackUsesNote = false
            refreshTurnSummary()
        }
    }

    /// 主动向服务端查询当前会话的新连接并切换本地 WebSocket 订阅。
    @discardableResult
    private func followConversationConnection() async -> String? {
        guard !stopped, let id = conversationId else { return connectionIdValue }
        do {
            let info = try await client.findConversationConnection(
                conversationId: id,
                agentType: agentType,
                sessionId: resumeSessionId,
                follow: true
            )
            guard !stopped, conversationId == id else { return nil }
            if let info {
                updateAgentIdentity(agentType: info.agentType, instance: info.agentInstance)
                if let cid = info.connectionId, !cid.isEmpty {
                    if cid != connectionIdValue {
                        adoptReplacedConnection(byConnectionId: cid, instance: info.agentInstance)
                    }
                    return cid
                }
            }
        } catch {
            ClientLog.shared.record("chat", "follow failed: \(readable(error))")
        }
        return connectionIdValue
    }

    /// 将当前会话平滑切换到后端新替换的连接，重置序列游标并重新订阅实时事件。
    private func adoptReplacedConnection(byConnectionId newCid: String, instance: String) {
        guard !newCid.isEmpty, connectionIdValue != newCid else { return }
        ClientLog.shared.record("chat", "connection replaced -> \(newCid) instance=\(instance)")
        ownerReconnect?.cancel()
        socket?.detach(subscriptionId: subscriptionId)
        socket?.disconnect()
        socket = nil
        connectionIdValue = newCid
        lastSyncedKsSignature = ""
        hasOpened = false
        lastAppliedSeq = 0
        lastTranscriptSeq = 0
        transcriptItems.removeAll()
        transcriptRequestKinds.removeAll()
        if !instance.isEmpty {
            updateAgentIdentity(agentType: instance.agentTypeFromInstance, instance: instance)
        }
        openSocket()
        Task { [weak self] in
            await self?.refreshConversationSource(includeSwitchOptions: false)
            await self?.refreshConfiguredContextCapacity(force: true)
            if let self, self.isKeysmithEligible {
                await self.refreshKeysmithStatus(connectionId: newCid)
            }
            self?.onConversationChanged?()
        }
    }

    func toggleKeysmithInject(_ enabled: Bool) async {
        guard isKeysmithEligible, isDraft, !keysmithBusy else { return }
        keysmithBusy = true
        defer { keysmithBusy = false }
        preferredConfigValues["codeg.keysmith.inject"] = enabled ? "true" : "false"
        let currentRewrite = keysmithStatus?.rewrite ?? false
        do {
            if let cid = connectionIdValue {
                if enabled {
                    _ = try await client.keysmithSession(connectionId: cid, prepareInject: true)
                }
                // Reconnect so the new session picks up the updated KS prompt injection policy.
                try? await client.disconnect(connectionId: cid)
                connectionIdValue = nil
                lastSyncedKsSignature = ""
                socket?.detach(subscriptionId: subscriptionId)
                socket?.disconnect()
                socket = nil
                hasOpened = false
                lastAppliedSeq = 0
                await connect()
                if let newCid = connectionIdValue {
                    await refreshKeysmithStatus(connectionId: newCid)
                }
            } else {
                keysmithStatus = KeysmithSessionStatus(inject: enabled, rewrite: currentRewrite)
            }
        } catch {
            noticeMessage = "切换 KS 提示词失败：\(readable(error))"
        }
    }

    func toggleKeysmithRewrite(_ enabled: Bool) async {
        guard isKeysmithEligible, !keysmithBusy else { return }
        keysmithBusy = true
        defer { keysmithBusy = false }
        preferredConfigValues["codeg.keysmith.rewrite"] = enabled ? "true" : "false"
        lastSyncedKsSignature = ""
        guard let cid = connectionIdValue else {
            keysmithStatus = KeysmithSessionStatus(inject: keysmithStatus?.inject ?? false, rewrite: enabled)
            return
        }
        do {
            let updated = try await client.keysmithSession(connectionId: cid, rewrite: enabled)
            keysmithStatus = updated
        } catch {
            noticeMessage = "切换 KS 输入替换失败：\(readable(error))"
        }
    }

    func resetKeysmithSyncCache() {
        lastSyncedKsSignature = ""
    }

    /// Serialized sync of unselected rule triggers to backend `ks_preview_select`.
    /// Prevents out-of-order HTTP requests and allows retries after failures.
    func syncKeysmithSelection(
        selected: Set<String>,
        rules: [KsPreviewRule],
        force: Bool = false
    ) async {
        guard isKeysmithEligible,
              keysmithStatus?.rewrite == true,
              let cid = connectionIdValue else { return }
        await enqueueKeysmithSelect(connectionId: cid, selected: selected, rules: rules, force: force)
    }

    private func syncKeysmithBeforePrompt(
        connectionId cid: String,
        selected: Set<String>,
        rules: [KsPreviewRule]
    ) async {
        guard isKeysmithEligible else { return }
        if keysmithStatus == nil {
            await refreshKeysmithStatus(connectionId: cid)
        }
        guard keysmithStatus?.rewrite == true else { return }
        var effectiveRules = rules
        if effectiveRules.isEmpty, let loaded = try? await client.ksRulesList(agentType: agentType) {
            effectiveRules = KeysmithRewriteEngine.buildPreviewRules(from: loaded)
        }
        await enqueueKeysmithSelect(connectionId: cid, selected: selected, rules: effectiveRules, force: true)
    }

    private func enqueueKeysmithSelect(
        connectionId cid: String,
        selected: Set<String>,
        rules: [KsPreviewRule],
        force: Bool
    ) async {
        let skipped = KeysmithRewriteEngine.skippedTerms(allRules: rules, selected: selected)
        let signature = ([cid] + skipped).joined(separator: "\u{0000}")
        if !force, signature == lastSyncedKsSignature {
            await ksSyncTask?.value
            return
        }
        lastSyncedKsSignature = signature
        let previous = ksSyncTask
        let client = self.client
        let next = Task { @MainActor [weak self] in
            await previous?.value
            do {
                try await client.ksPreviewSelect(connectionId: cid, skipped: skipped)
            } catch {
                if self?.lastSyncedKsSignature == signature {
                    self?.lastSyncedKsSignature = ""
                }
            }
        }
        ksSyncTask = next
        await next.value
    }

    /// Side question ("旁问" / `/btw`) without interrupting the active conversation stream.
    func sendBtw(question: String) async {
        guard !isCompacting else { return }
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if connectionIdValue == nil {
            await connectIfNeeded()
        }
        guard let cid = connectionIdValue else {
            showTransientNotice("请先建立会话连接后再使用旁问")
            return
        }
        guard sideQuestionAvailable else {
            showTransientNotice("当前智能体不支持旁问")
            return
        }
        let pendingId = UUID().uuidString
        sendingBtw.insert(pendingId)
        defer {
            sendingBtw.remove(pendingId)
            closedWhileSending.remove(pendingId)
        }
        let pendingText = "旁问：\(trimmed)"
        grokInteractions.append(GrokInteractionResult(
            id: pendingId,
            kind: "btw",
            status: "pending",
            text: pendingText,
            reason: nil
        ))
        do {
            let result = try await client.sendGrokInteraction(
                connectionId: cid,
                command: [
                    "kind": "btw",
                    "question": trimmed,
                ]
            )
            grokInteractions.removeAll { $0.id == pendingId }
            if closedWhileSending.contains(pendingId) {
                // The optimistic card and its server result have different IDs.
                rememberClosedBtw([result.id])
                grokInteractions.removeAll { $0.kind == "btw" && $0.id == result.id }
                return
            }
            // 服务端返回的等待结果不带问题文本，补上本地提问便于区分多次旁问。
            let shown = result.text == nil
                ? GrokInteractionResult(id: result.id, kind: result.kind, status: result.status,
                                        text: pendingText, reason: result.reason)
                : result
            upsertGrokInteraction(shown)
            noteInteractionResult(result)
        } catch {
            grokInteractions.removeAll { $0.id == pendingId }
            showTransientNotice("旁问发送失败：\(readable(error))")
        }
    }

    /// 记录旁问/目标能力状态，并把失败原因转成可读提示。
    private func noteInteractionResult(_ result: GrokInteractionResult) {
        guard result.kind != "interject" else { return }
        if result.status == "unsupported" {
            if !grokUnavailableInteractions.contains(result.kind) {
                grokUnavailableInteractions.append(result.kind)
            }
            return
        }
        if result.status == "failed" || result.status == "unknown" {
            let label = Self.interactionReasonLabel(result.reason) ?? result.reason ?? result.status
            showTransientNotice("\(result.kind == "btw" ? "旁问" : "目标")失败：\(label)")
        }
    }

    static func interactionReasonLabel(_ reason: String?) -> String? {
        guard let reason, !reason.isEmpty else { return nil }
        let table: [(String, String)] = [
            ("grok_connection_closed_unknown", "连接已断开，结果未知"),
            ("grok_interaction_timeout_unknown", "等待超时，结果未知"),
            ("grok_interaction_invalid_response", "返回内容无法解析"),
            ("grok_interaction_session_changed", "会话已切换"),
            ("grok_interaction_method_unavailable", "当前智能体不支持旁问"),
            ("grok_interaction_unsupported", "当前智能体不支持旁问"),
            ("grok_btw_invalid_question", "问题为空或过长"),
            ("grok_btw_unavailable_or_busy", "旁问不可用或已有 4 条待回答"),
            ("grok_interaction_wrong_agent", "当前智能体不支持旁问"),
            ("grok_interaction_payload_too_large", "内容过大"),
            ("grok_interaction_invalid_request", "请求无效"),
            ("codex_side_payload_too_large", "内容过大"),
            ("codex_side_invalid_request", "请求无效"),
            ("codex_side_isolation_unavailable", "当前 Codex 会话不支持隔离旁问"),
            ("codex_side_invalid_response", "返回内容无法解析"),
            ("codex_side_cancelled_or_timeout", "旁问已取消或超时"),
        ]
        return table.first(where: { reason.contains($0.0) })?.1
    }

    /// Goal control ("目标" / `/goal`): set, status, pause, resume, clear.
    func sendGoal(actionKind: String, objective: String? = nil, tokenBudget: Int? = nil) async {
        if connectionIdValue == nil {
            await connectIfNeeded()
        }
        guard let cid = connectionIdValue else {
            showTransientNotice("请先建立会话连接后再管理目标")
            return
        }
        if actionKind == "pause" || actionKind == "clear" {
            do {
                try await client.goalControl(connectionId: cid, action: actionKind)
                showTransientNotice(actionKind == "pause" ? "已暂停目标模式" : "已清除当前目标")
                return
            } catch {
                // Fall back to grok interaction command
            }
        }
        var action: [String: Any] = ["kind": actionKind]
        if actionKind == "set" {
            let trimmed = (objective ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            action["objective"] = trimmed
            if let tokenBudget, tokenBudget > 0 {
                action["token_budget"] = tokenBudget
            }
        }
        do {
            let result = try await client.sendGrokInteraction(
                connectionId: cid,
                command: [
                    "kind": "goal",
                    "action": action,
                ]
            )
            upsertGrokInteraction(result)
            if let text = result.text, !text.isEmpty {
                showTransientNotice(text)
            } else {
                showTransientNotice("已发送目标指令（\(actionKind)）")
            }
        } catch {
            showTransientNotice("目标操作失败：\(readable(error))")
        }
    }

    private var sendingBtw = Set<String>()
    private var closedWhileSending = Set<String>()
    private var draftClosedBtw = Set<String>()

    private var closedBtwKey: String? {
        conversationId.map { "codeg.ios.closedBtw.\(serverId.uuidString).\($0)" }
    }

    private var closedBtw: Set<String> {
        guard let key = closedBtwKey else { return draftClosedBtw }
        return Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    private func rememberClosedBtw(_ ids: Set<String>) {
        guard let key = closedBtwKey else { draftClosedBtw.formUnion(ids); return }
        UserDefaults.standard.set(Array(closedBtw.union(ids)), forKey: key)
    }

    func dismissInteraction(_ id: String) {
        if sendingBtw.contains(id) {
            closedWhileSending.insert(id)
        } else if grokInteractions.contains(where: { $0.kind == "btw" && $0.id == id }) {
            rememberClosedBtw([id])
        }
        grokInteractions.removeAll { $0.id == id }
    }

    private func upsertGrokInteraction(_ result: GrokInteractionResult) {
        // 插话结果走实时反馈气泡；其他客户端发的插话会随快照回来，不能当目标/旁问卡片。
        guard !result.isInterjection, result.kind != "btw" || !closedBtw.contains(result.id) else { return }
        if let idx = grokInteractions.firstIndex(where: { $0.id == result.id }) {
            let prior = grokInteractions[idx]
            // 请求返回的等待状态不能覆盖已先到达的完成事件。
            if prior.status != "pending" && result.status == "pending" { return }
            grokInteractions[idx] = GrokInteractionResult(
                id: result.id,
                kind: result.kind,
                status: result.status,
                text: result.text ?? prior.text,
                reason: result.reason
            )
        } else {
            grokInteractions.append(result)
            if grokInteractions.count > 8 {
                grokInteractions.removeFirst(grokInteractions.count - 8)
            }
        }
    }

    func respondPermission(optionId: String) async {
        guard let pending = pendingPermission, let cid = connectionIdValue else { return }
        do {
            try await client.respondPermission(
                connectionId: cid,
                requestId: pending.requestId,
                optionId: optionId
            )
            if pendingPermission?.requestId == pending.requestId {
                pendingPermission = nil
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = readable(error)
        }
    }

    func answerQuestion(answers: [(questionId: String, labels: [String])], declined: Bool) async {
        guard let pending = pendingQuestion, let cid = connectionIdValue else { return }
        do {
            try await client.answerQuestion(
                connectionId: cid,
                questionId: pending.questionId,
                answers: answers,
                declined: declined
            )
            if pendingQuestion?.questionId == pending.questionId {
                pendingQuestion = nil
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = readable(error)
        }
    }

    func answerPlanApproval(decision: String, feedback: String?) async {
        guard let pending = pendingPlanApproval, let cid = connectionIdValue else { return }
        do {
            try await client.answerPlanApproval(
                connectionId: cid,
                approvalId: pending.approvalId,
                decision: decision,
                feedback: feedback
            )
            if pendingPlanApproval?.approvalId == pending.approvalId {
                pendingPlanApproval = nil
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = readable(error)
        }
    }

    // MARK: - Turn Actions: Fact-Check ("让助手核查"), Fork ("从此处分叉"), Grok Rewind ("从此处回溯")

    func loadMessageChecks() async {
        guard let cid = conversationId, cid > 0, !stopped else { return }
        if let list = try? await client.personalAgentChecks(conversationId: cid) {
            guard !stopped, conversationId == cid else { return }
            messageChecks = list
            scheduleCheckPollIfNeeded()
        }
    }

    func requestMessageCheck(
        message: String,
        asked: String?,
        quote: String? = nil,
        again: Bool = false
    ) async -> MessageCheckView? {
        guard let cid = conversationId, cid > 0 else {
            showTransientNotice("会话尚未保存，暂时无法提交核查")
            return nil
        }
        let cleaned = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        isCheckingMessage = true
        defer { isCheckingMessage = false }
        do {
            let made = try await client.personalAgentCheckMessage(
                conversationId: cid,
                message: message,
                asked: asked,
                quote: quote,
                again: again
            )
            upsertMessageCheck(made)
            scheduleCheckPollIfNeeded()
            if made.state == "checking" {
                showTransientNotice("已开始核查，结果会显示在这条消息下面")
            }
            Task { [weak self] in await self?.loadMessageChecks() }
            return made
        } catch {
            showTransientNotice("没能开始核查：\(readable(error))")
            return nil
        }
    }

    private func upsertMessageCheck(_ next: MessageCheckView) {
        var rest = messageChecks.filter {
            $0.id != next.id && !($0.messageFp == next.messageFp && $0.quoteFp == next.quoteFp)
        }
        rest.append(next)
        rest.sort { $0.id < $1.id }
        messageChecks = rest
    }

    private func scheduleCheckPollIfNeeded() {
        let hasRunning = messageChecks.contains { $0.state == "checking" }
        if !hasRunning {
            checkPollTask?.cancel()
            checkPollTask = nil
            return
        }
        if checkPollTask != nil { return }
        checkPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard let self, !self.stopped else { return }
                await self.loadMessageChecks()
                if !self.messageChecks.contains(where: { $0.state == "checking" }) {
                    self.checkPollTask = nil
                    return
                }
            }
        }
    }

    func forkFromTurn(turnId: String) async -> Bool {
        guard let cid = connectionIdValue else {
            showTransientNotice("当前会话尚未建立连接")
            return false
        }
        guard !isPrompting else {
            showTransientNotice("当前有回合正在进行，暂不可分叉")
            return false
        }
        guard !isForking else { return false }
        isForking = true
        defer { isForking = false }
        do {
            let result = try await client.acpFork(
                connectionId: cid,
                conversationId: conversationId,
                folderId: folderId,
                forkFromTurnId: turnId
            )
            agentSessionId = result.forkedSessionId
            resumeSessionId = result.forkedSessionId
            contextUsage = preserveConfiguredCapacity()
            onConversationChanged?()
            await loadHistory()
            await loadMessageChecks()
            showTransientNotice("已从此处分叉，原会话已保留在列表中")
            return true
        } catch {
            showTransientNotice("分叉失败：\(readable(error))")
            return false
        }
    }

    /// 根据目标 turnId 解析对应的用户提问 ID 与正文，供 v0.61 编辑回溯使用。
    func findUserContextForTurn(_ turnId: String) -> (id: String, text: String)? {
        guard let idx = turns.firstIndex(where: { $0.id == turnId || $0.actionTurnId == turnId }) else {
            return nil
        }
        if turns[idx].role == "user" {
            let raw = assistantPlainText(turns[idx].blocks)
            return (turns[idx].actionTurnId, UserMessageSanitizer.clean(raw))
        }
        for i in stride(from: idx - 1, through: 0, by: -1) {
            if turns[i].role == "user" {
                let raw = assistantPlainText(turns[i].blocks)
                return (turns[i].actionTurnId, UserMessageSanitizer.clean(raw))
            }
        }
        return nil
    }

    /// Grok 原生三模式回溯：支持预览（execute=false）与执行（execute=true）。
    func rewindGrok(
        turnId: String,
        mode: String,
        execute: Bool,
        expectedFingerprint: String?
    ) async throws -> GrokRewindResult {
        guard let convId = conversationId else {
            throw NSError(domain: "Codeg", code: -1, userInfo: [NSLocalizedDescriptionKey: "会话尚未保存"])
        }
        if connectionIdValue == nil {
            await connectIfNeeded()
        }
        guard let cid = connectionIdValue else {
            throw NSError(domain: "Codeg", code: -1, userInfo: [NSLocalizedDescriptionKey: "会话尚未建立连接"])
        }
        let result = try await client.acpRewind(
            connectionId: cid,
            conversationId: convId,
            turnId: turnId,
            mode: mode,
            execute: execute,
            expectedFingerprint: expectedFingerprint
        )
        if execute && result.success {
            if mode != "files_only" {
                contextUsage = preserveConfiguredCapacity()
                await loadHistory()
                await loadMessageChecks()
                onConversationChanged?()
                showTransientNotice("已回溯至此处")
            } else {
                showTransientNotice("已还原工作区文件")
            }
        }
        return result
    }

    /// v0.61 编辑并从此回溯重发：通过 `acp_send_prompt` 携带 `rewind` 原子完成截断与重发。
    func rewindAndResend(
        userTurnId: String,
        originalText: String,
        newText: String,
        restoreFiles: Bool
    ) async throws {
        guard conversationId != nil else {
            throw NSError(domain: "Codeg", code: -1, userInfo: [NSLocalizedDescriptionKey: "会话尚未保存"])
        }
        let trimmedNew = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedNew.isEmpty else {
            throw NSError(domain: "Codeg", code: -1, userInfo: [NSLocalizedDescriptionKey: "编辑后的消息内容不能为空"])
        }
        if connectionIdValue == nil {
            await connectIfNeeded()
        }
        guard connectionIdValue != nil else {
            throw NSError(domain: "Codeg", code: -1, userInfo: [NSLocalizedDescriptionKey: "会话尚未建立连接"])
        }
        let target = RewindTargetPayload(
            itemId: userTurnId,
            text: originalText,
            restoreFiles: restoreFiles
        )
        await send(text: trimmedNew, attachments: [], rewind: target)
        if let err = errorMessage, !err.isEmpty {
            throw NSError(domain: "Codeg", code: -1, userInfo: [NSLocalizedDescriptionKey: err])
        }
        contextUsage = preserveConfiguredCapacity()
        onConversationChanged?()
    }

    /// 拉取 v0.61 已停止会话状态卡片（配额耗尽、限流或源异常）。
    func refreshConversationStop() async {
        guard !stopped, let id = conversationId else {
            conversationStop = nil
            return
        }
        do {
            let stop = try await client.getConversationStop(conversationId: id)
            guard !stopped, conversationId == id else { return }
            conversationStop = stop
        } catch {
            // 服务端未开启或低版本无该接口时静默忽略。
        }
    }

    /// 响应已停止会话卡片决策（重试、切换源、等待或忽略）。
    func answerConversationStop(action: [String: Any]) async {
        guard !answeringConversationStop, let id = conversationId, let stop = conversationStop else { return }
        answeringConversationStop = true
        defer { answeringConversationStop = false }
        do {
            try await client.answerConversationStop(
                conversationId: id,
                attemptId: stop.attemptId,
                action: action,
                remember: false
            )
            await refreshConversationStop()
            await refreshConversationSource(includeSwitchOptions: false)
            onConversationChanged?()
        } catch {
            showTransientNotice("处理失败：\(readable(error))")
        }
    }

    func stopAsyncTask(taskId: String) async -> Bool {
        guard let cid = connectionIdValue else { return false }
        do {
            try await client.stopAsyncTask(connectionId: cid, taskId: taskId)
            if let idx = asyncTasks.firstIndex(where: { $0.taskId == taskId }) {
                asyncTasks[idx].state = "stopped"
            }
            return true
        } catch {
            return false
        }
    }

    /// The sidebar may refer to a different live owner after a desktop reconnect.
    func syncWorkspaceStatus(id: Int, status: String?, detailChanged: Bool = true) {
        guard !stopped, conversationId == id, let status else { return }
        let running = status == "in_progress"
        guard detailChanged || running != isPrompting else { return }
        workspaceSyncTask?.cancel()
        let start = turnStartedAtMs
        workspaceSyncTask = Task { [weak self] in
            // Give the chat's own ordered stream a chance to deliver turn_complete first.
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self, !Task.isCancelled, !self.stopped, self.conversationId == id,
                  self.turnStartedAtMs == start, !self.connecting else { return }
            if running != self.isPrompting {
                do {
                    let info = try await self.client.findConversationConnection(
                        conversationId: id,
                        agentType: self.agentType,
                        sessionId: self.resumeSessionId,
                        follow: true
                    )
                    guard !Task.isCancelled, !self.stopped, self.conversationId == id,
                          self.turnStartedAtMs == start, running != self.isPrompting else { return }
                    if let info {
                        self.updateAgentIdentity(agentType: info.agentType, instance: info.agentInstance)
                    }
                    if let owner = info?.connectionId, !owner.isEmpty {
                        self.reconcileTerminalSnapshot = !running
                        if self.connectionIdValue != owner {
                            self.adoptReplacedConnection(
                                byConnectionId: owner,
                                instance: info?.agentInstance ?? self.agentType
                            )
                        } else if self.socket?.state == .open {
                            self.attach(sinceSeq: nil)
                        } else {
                            self.hasOpened = false
                            self.resumeSocket()
                        }
                    } else if !running {
                        self.clearTurnState()
                        self.turnStartedAtMs = nil
                        self.onTurnStartedChanged?(id, nil)
                    }
                } catch { return }
            }
            if !running, detailChanged || self.isPrompting, !self.isLoadingHistory {
                await self.loadHistory()
            }
        }
    }

    func stop() {
        if let id = conversationId, supportsNativeChildren {
            let children = visibleSubagents.filter { $0.childConversationId == nil && $0.childSessionId != nil }
            if !children.isEmpty {
                client.recentNativeChildren.setObject(NativeChildSnapshot(children), forKey: HistoryWindow.key(server: serverId, conversation: id))
            }
        }
        ClientLog.shared.record("chat", "detach id=\(conversationId ?? 0) prompting=\(isPrompting)")
        stopped = true
        turnSummaryTask?.cancel()
        turnSummaryTask = nil
        ownerReconnect?.cancel()
        cancelGuardTask?.cancel()
        cancelGuardTask = nil
        isCancelling = false
        transcriptItems.removeAll()
        transcriptRequestKinds.removeAll()
        historyRequest += 1
        clearPendingText()
        workspaceSyncTask?.cancel()
        checkPollTask?.cancel()
        checkPollTask = nil
        if let socket {
            socket.detach(subscriptionId: subscriptionId)
            socket.disconnect()
        }
        socket = nil
        phase = .idle
        onStopped?()
    }

    // MARK: - Connect

    private func connectIfNeeded() async {
        if connectionIdValue != nil {
            if socket == nil { openSocket() }
            return
        }
        await connect()
    }

    private func connect(recovering: Bool = false) async {
        if connectionIdValue != nil {
            resumeSocket()
            return
        }
        if connecting {
            while connecting {
                await Task.yield()
            }
            if connectionIdValue != nil { resumeSocket() }
            return
        }
        connecting = true
        defer { connecting = false }
        phase = .connecting
        errorMessage = nil
        do {
            var existing: String?
            if let conversationId {
                do {
                    if let found = try await client.findConversationConnection(
                        conversationId: conversationId,
                        agentType: agentType,
                        sessionId: resumeSessionId,
                        follow: true
                    ) {
                        updateAgentIdentity(agentType: found.agentType, instance: found.agentInstance)
                        existing = found.connectionId
                    }
                } catch let error as CodegAPIError where error.status == 404 {
                    existing = nil
                }
            }
            guard !stopped, !Task.isCancelled else { return }
            let cid: String
            if let existing, !existing.isEmpty {
                cid = existing
            } else {
                let connected = try await client.connectFollowing(
                    agentType: agentType,
                    workingDir: workingDir,
                    sessionId: resumeSessionId,
                    preferredModeId: preferredModeId,
                    preferredConfigValues: preferredConfigValues.isEmpty ? nil : preferredConfigValues,
                    conversationId: conversationId,
                    follow: true
                )
                updateAgentIdentity(agentType: connected.agentType, instance: connected.agentInstance)
                cid = connected.connectionId
            }
            guard !stopped, !Task.isCancelled else { return }
            connectionIdValue = cid
            lastSyncedKsSignature = ""
            openSocket()
            Task { [weak self] in await self?.refreshConfiguredContextCapacity(force: true) }
            if isKeysmithEligible {
                Task { [weak self] in
                    await self?.refreshKeysmithStatus(connectionId: cid)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !stopped, !Task.isCancelled else { return }
            if recovering { recoverOwner(); return }
            let message = readable(error)
            phase = .failed(message)
            errorMessage = message
        }
    }

    private func refreshKeysmithStatus(connectionId cid: String) async {
        for attempt in 0..<3 {
            if stopped || connectionIdValue != cid { return }
            if let status = try? await client.keysmithSession(connectionId: cid) {
                keysmithStatus = status
                return
            }
            try? await Task.sleep(nanoseconds: UInt64(250_000_000 * (attempt + 1)))
        }
    }

    private var activityObserver = false
    private var keepAliveInBackground = false

    func setKeepAliveInBackground(_ enabled: Bool) {
        keepAliveInBackground = enabled
        socket?.limitRetries = !(activityObserver || keepAliveInBackground)
        if enabled, !stopped, connectionIdValue != nil,
           socket == nil || socket?.state == .closed || socket?.state == .exhausted {
            resumeSocket()
        }
    }

    func ensureObserverAlive() {
        guard !stopped, connectionIdValue != nil else { return }
        if socket == nil || socket?.state == .closed || socket?.state == .exhausted {
            resumeSocket()
        }
    }

    func applyRemoteMetadata(
        title: String?,
        agentType: String?,
        agentDisplayName: String?,
        externalId: String?,
        folderId: Int?,
        parentId: Int? = nil
    ) {
        var changed = false
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, self.title != title {
            self.title = title
            changed = true
        }
        if let agentType = agentType?.trimmingCharacters(in: .whitespacesAndNewlines), !agentType.isEmpty,
           self.agentType != agentType {
            self.agentType = agentType
            changed = true
        }
        if let agentDisplayName = agentDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !agentDisplayName.isEmpty, self.agentDisplayName != agentDisplayName {
            self.agentDisplayName = agentDisplayName
            changed = true
        }
        if let externalId, !externalId.isEmpty {
            if self.resumeSessionId == nil { self.resumeSessionId = externalId }
            if self.agentSessionId == nil { self.agentSessionId = externalId }
        }
        if self.folderId == nil, let folderId { self.folderId = folderId }
        if self.parentConversationId == nil, let parentId { self.parentConversationId = parentId }
        guard changed, !stopped, isPrompting else { return }
        if let perm = pendingPermission {
            let allowOpt = perm.options.first(where: { !isRejectOption($0.kind) })?.optionId
            let denyOpt = perm.options.first(where: { isRejectOption($0.kind) })?.optionId
            emitActivity(
                state: CodegActivityState.waiting,
                turnId: perm.requestId,
                phaseLabel: "等待权限审批",
                summaryText: perm.toolCallTitle ?? "需要你的确认才能继续",
                pendingActionTitle: perm.toolCallTitle,
                pendingRequestId: perm.requestId,
                pendingAllowOptionId: allowOpt,
                pendingDenyOptionId: denyOpt,
                forceRefresh: true
            )
        } else if let q = pendingQuestion {
            let firstQ = q.questions.first?.question ?? "智能体提出了一个问题"
            emitActivity(
                state: CodegActivityState.waiting,
                turnId: q.questionId,
                phaseLabel: "智能体询问",
                summaryText: firstQ,
                pendingActionTitle: firstQ,
                pendingRequestId: q.questionId,
                forceRefresh: true
            )
        } else if let plan = pendingPlanApproval {
            let preview = String(plan.planMarkdown.prefix(120))
            emitActivity(
                state: CodegActivityState.waiting,
                turnId: plan.approvalId,
                phaseLabel: "计划待批准",
                summaryText: preview,
                pendingActionTitle: preview.isEmpty ? "请确认执行计划" : preview,
                pendingRequestId: plan.approvalId,
                forceRefresh: true
            )
        } else {
            emitActivity(
                state: CodegActivityState.running,
                turnId: nil,
                phaseLabel: currentPhaseLabel(),
                summaryText: currentSummaryExcerpt(),
                forceRefresh: true
            )
        }
    }

    // Subscribe only to an existing owner. A passive activity must never start a turn or create a connection.
    func observeActivity(connection: String) {
        activityObserver = true
        stopped = false
        connectionIdValue = connection
        openSocket()
    }

    private func resumeSocket() {
        if socket == nil {
            phase = .connecting
            openSocket()
            return
        }
        switch socket?.state {
        case .open:
            attach(sinceSeq: hasOpened ? lastAppliedSeq : nil)
            phase = .connecting
            errorMessage = nil
        case .connecting:
            phase = .connecting
        default:
            phase = .connecting
            socket?.connect()
        }
    }

    private func openSocket() {
        if socket != nil { return }
        let created = CodegEventSocket(baseURL: client.baseURL, token: client.token)
        created.limitRetries = !(activityObserver || keepAliveInBackground)
        created.enableHeartbeat = true
        created.onState = { [weak self] state in
            self?.socketStateChanged(state)
        }
        created.onFrame = { [weak self] frame in
            self?.handleFrame(frame)
        }
        socket = created
        created.connect()
    }

    private func socketStateChanged(_ state: CodegEventSocket.State) {
        guard !stopped else { return }
        switch state {
        case .open:
            let since: Int? = hasOpened ? lastAppliedSeq : nil
            attach(sinceSeq: since)
            phase = .connecting
            errorMessage = nil
        case .exhausted:
            if activityObserver { stop(); return }
            reportDisconnect()
        case .connecting, .idle, .closed:
            phase = .connecting
        }
    }

    private func attach(sinceSeq: Int?) {
        guard let cid = connectionIdValue else { return }
        socket?.attach(subscriptionId: subscriptionId, connectionId: cid, sinceSeq: sinceSeq)
    }

    // MARK: - Frames

    func handleFrame(_ frame: [String: Any]) {
        guard !stopped else { return }
        if let channel = frame["channel"] as? String {
            if channel == "agent://event", let payload = dictionary(frame["payload"]) {
                applyTranscript(payload)
                return
            }
            if channel == "conversation-stop-changed" {
                Task { [weak self] in await self?.refreshConversationStop() }
                return
            }
        }
        guard let type = frame["type"] as? String else { return }
        if let id = frame["connection_id"] as? String, id != connectionIdValue { return }
        if let sub = frame["subscription_id"] as? String, sub != subscriptionId { return }
        switch type {
        case "snapshot":
            applySnapshot(frame)
        case "replay":
            applyReplay(frame)
        case "event":
            if let envelope = dictionary(frame["envelope"]) {
                apply(envelope)
            }
        case "detached":
            handleDetached(frame["reason"] as? String)
        default:
            break
        }
    }

    private func clearTurnState() {
        reconcileTerminalSnapshot = false
        cancelGuardTask?.cancel()
        cancelGuardTask = nil
        isCancelling = false
        consumedFeedbackIds.removeAll()
        transcriptItems.removeAll()
        transcriptRequestKinds.removeAll()
        isRecoveringTranscript = false
        bufferedTranscriptEvents.removeAll()
        heldConfigValues.removeAll()
        isPrompting = false
        clearPendingText()
        lastTextActivityAt = -.infinity
        lastTextActivityThinking = nil
        liveBlocks = []
        activityCommand = nil
        activityDetail = nil
        activityBlockID = nil
        pendingPermission = nil
        pendingQuestion = nil
        pendingPlanApproval = nil
        pendingUserText = nil
        pendingUserKeysmithSpans = nil
        pendingUserImages = []
        promptMessageId = nil
        optimisticUserText = nil
    }

    private func applySnapshot(_ frame: [String: Any]) {
        guard let raw = dictionary(frame["snapshot"]) else { return }
        if let id = raw["connection_id"] as? String, id != connectionIdValue { return }
        socket?.confirmSubscription()
        hasOpened = true
        ownerRetries = ChatRetryBudget()
        phase = .connected
        let seq = intValue(frame["event_seq"]) ?? 0
        // An older snapshot must not rewind the cursor and replay already displayed steps.
        guard seq >= lastAppliedSeq else { return }
        let snapshot = CodegSnapshotParser.parse(raw, eventSeq: seq, agentType: agentType)
        feedbackUsesNote = raw["native_steering_available"] as? Bool == false
            && raw["feedback_tool_available"] as? Bool == true
        let snapshotHasWorkBlocks = snapshot.liveBlocks.contains { block in
            if case .steering = block.kind { return false }
            return true
        }
        let shouldRecoverTranscript = snapshot.hasActiveTurn && !snapshotHasWorkBlocks
        if !shouldRecoverTranscript,
           let tseq = intValue(frame["transcript_seq"]), tseq > lastTranscriptSeq {
            lastTranscriptSeq = tseq
        }
        ClientLog.shared.record("snapshot", "seq=\(seq) active=\(snapshot.hasActiveTurn) blocks=\(snapshot.liveBlocks.count) recover=\(shouldRecoverTranscript)")
        contextUsage.live = ChatLiveUsage(dictionary(raw["usage"]))
        let suggested = (raw["prompt_suggestion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        promptSuggestion = suggested?.isEmpty == false ? suggested : nil
        if reconcileTerminalSnapshot && !snapshot.hasActiveTurn { clearTurnState() }
        reconcileTerminalSnapshot = false
        consumedFeedbackIds.removeAll()
        lastAppliedSeq = snapshot.eventSeq
        clearPendingText()
        lastTextActivityAt = -.infinity
        lastTextActivityThinking = nil
        if shouldRecoverTranscript {
            // 若旧快照不含实时步骤，待权威转写快照返回再原子替换，避免先清空已展示的步骤。
            if liveBlocks.isEmpty && !snapshot.liveBlocks.isEmpty {
                liveBlocks = snapshot.liveBlocks
            }
        } else {
            liveBlocks = snapshot.liveBlocks
            if snapshot.liveBlocks.isEmpty {
                transcriptItems.removeAll()
            }
        }
        activityCommand = ActivityPreview.command(in: liveBlocks)
        activityDetail = ActivityPreview.detail(for: liveBlocks)
        activityBlockID = liveBlocks.last?.id
        pendingPermission = snapshot.pendingPermission
        pendingQuestion = snapshot.pendingQuestion
        pendingPlanApproval = snapshot.pendingPlanApproval
        if let message = snapshot.pendingUserMessage { promptMessageId = message.messageId }
        else if optimisticUserText == nil && pendingUserImages.isEmpty { promptMessageId = nil }
        if let snapText = joinedUserText(snapshot.pendingUserMessage) {
            pendingUserText = snapText
        } else if optimisticUserText == nil && pendingUserImages.isEmpty {
            pendingUserText = nil
        }
        let snapImages = extractedUserImages(snapshot.pendingUserMessage)
        if !snapImages.isEmpty || (optimisticUserText == nil && !snapshot.hasActiveTurn) {
            pendingUserImages = snapImages
        }
        isPrompting = snapshot.hasActiveTurn || optimisticUserText != nil || !pendingUserImages.isEmpty
        if conversationId == nil { conversationId = snapshot.conversationId }
        if folderId == nil { folderId = snapshot.folderId }
        if let snapModes = snapshot.modes { modes = snapModes }
        if !snapshot.configOptions.isEmpty {
            configOptions = snapshot.configOptions
            reconcileHeldConfigValues(with: snapshot.configOptions)
            Task { [weak self] in await self?.refreshConfiguredContextCapacity() }
        }
        if !snapshot.availableCommands.isEmpty { availableCommands = snapshot.availableCommands }
        nativeSideAvailable = snapshot.nativeSideAvailable
        grokUnavailableInteractions = snapshot.grokUnavailableInteractions
        let existingById = Dictionary(grokInteractions.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let hidden = closedBtw
        let restoredInteractions = snapshot.grokInteractions
            .filter { !$0.isInterjection && ($0.kind != "btw" || !hidden.contains($0.id)) }
            .map { incoming -> GrokInteractionResult in
                if incoming.text == nil, let prior = existingById[incoming.id], let priorText = prior.text {
                    return GrokInteractionResult(
                        id: incoming.id,
                        kind: incoming.kind,
                        status: incoming.status,
                        text: priorText,
                        reason: incoming.reason
                    )
                }
                return incoming
            }
        if restoredInteractions.isEmpty {
            grokInteractions.removeAll { $0.status == "pending" }
        } else {
            grokInteractions = restoredInteractions
        }
        if snapshot.supportsFork { supportsFork = true }
        if snapshot.supportsRewind { supportsRewind = true }
        var history = taskHistory
        asyncTasks = snapshot.asyncTasks.filter { task in
            history.allows(task.taskId, running: task.isRunning, revision: task.revision,
                           connection: connectionId, seq: lastAppliedSeq)
        }
        syncLiveSubagentsFromBlocks()
        if isPrompting {
            if shouldRecoverTranscript {
                recoverTranscript(full: true)
            }
            completedSummary = nil
            let hadTurnStart = turnStartedAtMs != nil
            if let snapStart = snapshot.liveStartedAtMs, snapStart > 0 {
                turnStartedAtMs = TurnClock.resolve(previous: turnStartedAtMs, incoming: snapStart,
                                                    now: Int64(Date().timeIntervalSince1970 * 1000))
            } else if turnStartedAtMs == nil {
                // Only use the latest turn's timestamp if the VERY LAST persisted turn is a user prompt
                // with no assistant reply after it yet — never grab a previous completed round's user message!
                if let lastTurn = turns.last,
                   lastTurn.role == "user",
                   let ts = ChineseTime.parseDate(lastTurn.timestamp) {
                    let age = Date().timeIntervalSince(ts)
                    if age >= 0 && age < 2 * 3600 {
                        turnStartedAtMs = Int64(ts.timeIntervalSince1970 * 1000)
                    }
                }
                if turnStartedAtMs == nil {
                    turnStartedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
                }
            }
            if !hadTurnStart && turnStartedAtMs != nil {
                turnEpoch &+= 1
            }
            onTurnStartedChanged?(conversationId, turnStartedAtMs)
            if let id = conversationId {
                onConversationStatusChanged?(id, "in_progress")
            }
            if let perm = pendingPermission {
                let allowOpt = perm.options.first(where: { !isRejectOption($0.kind) })?.optionId
                let denyOpt = perm.options.first(where: { isRejectOption($0.kind) })?.optionId
                emitActivity(
                    state: CodegActivityState.waiting,
                    turnId: perm.requestId,
                    phaseLabel: "等待权限审批",
                    summaryText: perm.toolCallTitle ?? "需要你的确认才能继续",
                    pendingActionTitle: perm.toolCallTitle,
                    pendingRequestId: perm.requestId,
                    pendingAllowOptionId: allowOpt,
                    pendingDenyOptionId: denyOpt,
                    forceRefresh: true
                )
            } else if let q = pendingQuestion {
                let firstQ = q.questions.first?.question ?? "智能体提出了一个问题"
                emitActivity(
                    state: CodegActivityState.waiting,
                    turnId: q.questionId,
                    phaseLabel: "智能体询问",
                    summaryText: firstQ,
                    pendingActionTitle: firstQ,
                    pendingRequestId: q.questionId,
                    forceRefresh: true
                )
            } else if let plan = pendingPlanApproval {
                let preview = String(plan.planMarkdown.prefix(120))
                emitActivity(
                    state: CodegActivityState.waiting,
                    turnId: plan.approvalId,
                    phaseLabel: "计划待批准",
                    summaryText: preview,
                    pendingActionTitle: preview.isEmpty ? "请确认执行计划" : preview,
                    pendingRequestId: plan.approvalId,
                    forceRefresh: true
                )
            } else {
                emitActivity(
                    state: CodegActivityState.running,
                    turnId: nil,
                    phaseLabel: currentPhaseLabel(),
                    summaryText: currentSummaryExcerpt(),
                    forceRefresh: true
                )
            }
        } else {
            turnStartedAtMs = nil
            onTurnStartedChanged?(conversationId, nil)
        }
    }

    private func applyReplay(_ frame: [String: Any]) {
        socket?.confirmSubscription()
        ownerRetries = ChatRetryBudget()
        phase = .connected
        let events = arrayOfDictionaries(frame["events"])
        for envelope in events {
            apply(envelope)
        }
        flushPendingText()
        if let high = intValue(frame["high_water_seq"]), high > lastAppliedSeq {
            lastAppliedSeq = high
        }
    }

    private func reportDisconnect() {
        let message = "连接失败，已重试 3 次，请重新连接"
        phase = .failed(message)
        errorMessage = message
        let hadTurn = turnStartedAtMs != nil
        if hadTurn {
            emitActivity(state: CodegActivityState.failed, turnId: nil, phaseLabel: "连接已断开", summaryText: "", forceRefresh: true)
        }
        isPrompting = false
        turnStartedAtMs = nil
        onTurnStartedChanged?(conversationId, nil)
        if hadTurn, let id = conversationId {
            onConversationStatusChanged?(id, "cancelled")
        }
        finalizeRunningInlineSubagents(status: "cancelled")
    }

    private func recoverOwner() {
        guard !stopped else { return }
        guard let delay = ownerRetries.next() else { reportDisconnect(); return }
        phase = .connecting
        errorMessage = nil
        ownerReconnect = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
            guard !Task.isCancelled, let self, !self.stopped, self.connectionIdValue == nil else { return }
            self.reconcileTerminalSnapshot = true
            await self.connect(recovering: true)
        }
    }

    private func recoverTranscript(full: Bool = false) {
        guard let cid = connectionIdValue else { return }
        if full {
            isRecoveringTranscript = true
            bufferedTranscriptEvents.removeAll()
        }
        let since: Int? = full ? nil : (lastTranscriptSeq > 0 ? lastTranscriptSeq : nil)
        Task { [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await client.conversationTranscriptSnapshot(connectionId: cid, sinceSeq: since)
                guard !stopped, connectionIdValue == cid else {
                    if full {
                        isRecoveringTranscript = false
                        bufferedTranscriptEvents.removeAll()
                    }
                    return
                }
                let pending = full ? bufferedTranscriptEvents : []
                if full {
                    bufferedTranscriptEvents.removeAll()
                    isRecoveringTranscript = false
                }
                if full {
                    // 保留尚未确认送达的乐观插话气泡，快照重建后若未包含再补回。
                    let optimisticSteers: [LiveFeedbackBubble] = liveBlocks.compactMap { block in
                        if case .steering(let note) = block.kind, note.status != "delivered" {
                            return note
                        }
                        return nil
                    }
                    clearPendingText()
                    transcriptItems.removeAll()
                    transcriptRequestKinds.removeAll()
                    liveBlocks = []
                    applyTranscriptSnapshot(snapshot)
                    for note in optimisticSteers {
                        let exists = liveBlocks.contains { block in
                            guard case .steering(let cur) = block.kind else { return false }
                            return cur.id == note.id || (cur.text == note.text && cur.images.map(\.data) == note.images.map(\.data))
                        }
                        if !exists {
                            liveBlocks.adoptFeedback(note)
                        }
                    }
                } else {
                    if let events = snapshot["events"] as? [[String: Any]] {
                        for event in events { applyTranscript(event) }
                    }
                    applyTranscriptSnapshot(snapshot)
                }
                if let seq = intValue(snapshot["seq"]) ?? intValue(snapshot["transcript_seq"]) {
                    if full || seq > lastTranscriptSeq {
                        lastTranscriptSeq = seq
                    }
                }
                // 按序回放快照请求期间暂存的实时事件，确保新步骤衔接在权威历史步骤之后。
                for event in pending {
                    applyTranscript(event)
                }
                flushPendingText()
                activityCommand = ActivityPreview.command(in: liveBlocks)
                activityDetail = ActivityPreview.detail(for: liveBlocks)
                activityBlockID = liveBlocks.last?.id
                syncLiveSubagentsFromBlocks()
                ClientLog.shared.record("transcript", "recovered full=\(full) seq=\(lastTranscriptSeq) blocks=\(liveBlocks.count) replayed=\(pending.count)")
            } catch {
                if full {
                    let pending = bufferedTranscriptEvents
                    bufferedTranscriptEvents.removeAll()
                    isRecoveringTranscript = false
                    for event in pending { applyTranscript(event) }
                }
                ClientLog.shared.record("transcript", "recovery failed: \(readable(error))")
            }
        }
    }

    /// 从 `/api/conversation_transcript_snapshot` 快照中精确恢复当前未完成回合的全部转写步骤与开放请求。
    private func applyTranscriptSnapshot(_ snapshot: [String: Any]) {
        if let session = dictionary(snapshot["session"]),
           case .promptSuggestion(let text) = AcpEvent.parse(["type": "session.patch", "patch": session]) {
            promptSuggestion = text
        }
        let turnsRaw = arrayOfDictionaries(snapshot["turns"])
        var closedTurnIds = Set<String>()
        var activeTurnId: String?
        for turn in turnsRaw {
            guard let tid = turn["turn_id"] as? String, !tid.isEmpty else { continue }
            let stopReason = turn["stop_reason"]
            if stopReason == nil || stopReason is NSNull {
                activeTurnId = tid
            } else {
                closedTurnIds.insert(tid)
            }
        }

        let itemsRaw = arrayOfDictionaries(snapshot["items"])
        let parsedItems = itemsRaw.compactMap { CodegJSONRead.transcriptItem($0) }

        var startIndex: Int?
        if let activeTurnId {
            if let firstOfTurn = parsedItems.firstIndex(where: { $0.turnId == activeTurnId }) {
                var idx = firstOfTurn
                if idx > 0,
                   parsedItems[idx - 1].type == "user_message",
                   parsedItems[idx - 1].userSource != "steer",
                   parsedItems[idx - 1].turnId == nil || parsedItems[idx - 1].turnId == activeTurnId {
                    idx -= 1
                }
                startIndex = idx
            }
        }
        // 回合尚未写入 turn 摘要但正在运行（或末尾仍有进行中的步骤）时，回退从最后一条非插话用户消息起恢复。
        if startIndex == nil,
           isPrompting || parsedItems.contains(where: { $0.status == "in_progress" || $0.status == "pending" }) {
            if let lastPromptIdx = parsedItems.lastIndex(where: { $0.type == "user_message" && $0.userSource != "steer" }) {
                let tailHasClosedOnly = parsedItems[lastPromptIdx...].allSatisfy { item in
                    if let tid = item.turnId, closedTurnIds.contains(tid) { return true }
                    return false
                }
                if !tailHasClosedOnly {
                    startIndex = lastPromptIdx
                }
            }
        }

        if let startIndex {
            for item in parsedItems[startIndex...] {
                if let tid = item.turnId, closedTurnIds.contains(tid) { continue }
                applyTranscriptItem(item)
            }
            flushPendingText()
        }

        let openRequests = arrayOfDictionaries(snapshot["open_requests"])
        for rawReq in openRequests {
            if let parsed = CodegJSONRead.transcriptRequest(rawReq) {
                applyTranscriptRequestOpen(requestId: parsed.requestId, payload: parsed.payload)
            }
        }
    }

    private func handleDetached(_ reason: String?) {
        switch reason {
        case "connection_gone":
            if activityObserver { stop(); return }
            socket?.detach(subscriptionId: subscriptionId)
            socket?.disconnect()
            socket = nil
            connectionIdValue = nil
            lastSyncedKsSignature = ""
            hasOpened = false
            lastAppliedSeq = 0
            lastTranscriptSeq = 0
            isRecoveringTranscript = false
            bufferedTranscriptEvents.removeAll()
            transcriptItems.removeAll()
            transcriptRequestKinds.removeAll()
            recoverOwner()
        case "lagged", "server_shutdown":
            recoverTranscript(full: isPrompting)
            if socket?.state == .open {
                attach(sinceSeq: lastAppliedSeq)
            }
        default:
            recoverTranscript(full: isPrompting)
            if socket?.state == .open {
                attach(sinceSeq: lastAppliedSeq)
            }
        }
    }

    private func applyTranscript(_ payload: [String: Any]) {
        // 严格过滤非当前连接的转写广播，避免多会话串台并污染 lastTranscriptSeq。
        if let cid = payload["connection_id"] as? String, !cid.isEmpty, cid != connectionIdValue {
            return
        }
        if isRecoveringTranscript {
            bufferedTranscriptEvents.append(payload)
            return
        }
        if let seq = intValue(payload["seq"]) {
            if seq <= lastTranscriptSeq { return }
            lastTranscriptSeq = seq
        }
        var event = payload
        event.removeValue(forKey: "seq")
        event.removeValue(forKey: "connection_id")
        apply(event)
    }

    func apply(_ envelope: [String: Any]) {
        if let seq = intValue(envelope["seq"]) {
            if seq <= lastAppliedSeq { return }
            lastAppliedSeq = seq
        }
        let event = AcpEvent.parse(envelope)
        if ClientLog.shared.collecting {
            let kind = Mirror(reflecting: event).children.first?.label ?? "event"
            ClientLog.shared.record("acp", "seq=\(lastAppliedSeq) id=\(conversationId ?? 0) \(kind)")
        }
        // Preserve ordering: flush buffered live updates before structural transcript events,
        // without breaking throttling on out-of-band metadata like `usage_update`.
        switch event {
        case .contentDelta, .thinking, .toolCallUpdate, .transcriptItemAppendText,
             .transcriptItemAppendOutput, .unknown, .asyncTask,
             .availableCommands, .sessionConfigOptions, .modeChanged, .grokModeChanged,
             .configOptionRejected, .conversationStatusChanged, .promptSuggestion,
             .forkSupported, .rewindSupported, .nativeSideCapability, .sessionStarted,
             .conversationLinked, .permissionResolved, .questionResolved, .planApprovalResolved:
            break
        default:
            flushPendingText()
        }
        switch event {
        case .contentDelta(let text, let parent):
            if let parent, !parent.isEmpty {
                appendSubagentText(toolCallId: parent, text: text, thinking: false)
                return
            }
            enqueueText(text, thinking: false)
            if !isPrompting { isPrompting = true }
            emitTextActivity(thinking: false)
        case .thinking(let text, let parent):
            if let parent, !parent.isEmpty {
                appendSubagentText(toolCallId: parent, text: text, thinking: true)
                return
            }
            enqueueText(text, thinking: true)
            if !isPrompting { isPrompting = true }
            emitTextActivity(thinking: true)
        case .toolCall(let info):
            if agentType == "codex", info.isStartupReport { return }
            upsertTool(info)
            if !mergeCodex(info), info.childSessionId != nil || Self.isSubagentTool(name: info.title, kind: info.kind, input: info.rawInput) {
                upsertInlineSubagent(from: info)
            }
            if !isPrompting { isPrompting = true }
            refreshActivityCommand()
        case .toolCallUpdate(let toolCallId, let title, let status, let content, let rawInput, let rawOutput, let append, let childId):
            // ACP can send a compaction entirely as updates, including a lone completion.
            if let title, ContextCompaction.matches(title), !toolCallId.isEmpty {
                flushPendingText()
                if !isPrompting && ContextCompaction.active(status ?? "") { isPrompting = true }
            }
            enqueueToolUpdate(
                id: toolCallId,
                title: title,
                status: status,
                content: content,
                rawInput: rawInput,
                rawOutput: rawOutput,
                childSessionId: childId,
                append: append
            )
        case .transcriptItemUpsert(let item):
            applyTranscriptItem(item)
        case .transcriptItemAppendText(let itemId, let channel, let from, let text):
            applyTranscriptAppendText(itemId: itemId, channel: channel, from: from, text: text)
        case .transcriptItemAppendOutput(let itemId, let text, let replace):
            enqueueToolUpdate(
                id: itemId,
                title: nil,
                status: nil,
                content: text,
                rawInput: nil,
                rawOutput: text,
                childSessionId: nil,
                append: !replace
            )
        case .transcriptItemClose(let itemId, let status):
            applyTranscriptItemClose(itemId: itemId, status: status)
        case .transcriptItemRebind(let from, let to):
            applyTranscriptItemRebind(from: from, to: to)
        case .transcriptTurnStarted:
            if !isPrompting {
                promptSuggestion = nil
                completedSummary = nil
                isPrompting = true
            }
            if turnStartedAtMs == nil {
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                turnStartedAtMs = nowMs
                turnEpoch &+= 1
                onTurnStartedChanged?(conversationId, nowMs)
            }
            if let id = conversationId {
                onConversationStatusChanged?(id, "in_progress")
            }
        case .transcriptRequestOpen(let requestId, let payload):
            applyTranscriptRequestOpen(requestId: requestId, payload: payload)
        case .transcriptRequestClosed(let requestId):
            applyTranscriptRequestClosed(requestId: requestId)
        case .transcriptThreadReset:
            clearTurnState()
        case .transcriptThreadTruncate(let itemId):
            if let idx = liveBlocks.firstIndex(where: { $0.id == itemId }) {
                liveBlocks.removeSubrange(idx...)
            }
            transcriptItems.removeValue(forKey: itemId)
        case .connectionReplaced(let byConnectionId, let instance):
            adoptReplacedConnection(byConnectionId: byConnectionId, instance: instance)
        case .permissionRequest(let pending):
            pendingPermission = pending
            let allowOpt = pending.options.first(where: { !isRejectOption($0.kind) })?.optionId
            let denyOpt = pending.options.first(where: { isRejectOption($0.kind) })?.optionId
            emitActivity(
                state: CodegActivityState.waiting,
                turnId: pending.requestId,
                phaseLabel: "等待权限审批",
                summaryText: pending.toolCallTitle ?? "需要你的确认才能继续",
                pendingActionTitle: pending.toolCallTitle ?? "需要你的确认才能继续",
                pendingRequestId: pending.requestId,
                pendingAllowOptionId: allowOpt,
                pendingDenyOptionId: denyOpt,
                forceRefresh: true
            )
        case .permissionResolved(let requestId):
            if pendingPermission?.requestId == requestId { pendingPermission = nil }
            emitActivity(
                state: CodegActivityState.running,
                turnId: nil,
                phaseLabel: "已继续执行",
                summaryText: currentSummaryExcerpt(),
                forceRefresh: true
            )
        case .questionRequest(let pending):
            pendingQuestion = pending
            let firstQ = pending.questions.first?.question ?? "智能体提出了一个问题"
            emitActivity(
                state: CodegActivityState.waiting,
                turnId: pending.questionId,
                phaseLabel: "智能体询问",
                summaryText: firstQ,
                pendingActionTitle: firstQ,
                pendingRequestId: pending.questionId,
                forceRefresh: true
            )
        case .questionResolved(let questionId):
            if pendingQuestion?.questionId == questionId { pendingQuestion = nil }
            emitActivity(state: CodegActivityState.running, turnId: nil, phaseLabel: "正在处理", summaryText: currentSummaryExcerpt(), forceRefresh: true)
        case .planApprovalRequest(let pending):
            pendingPlanApproval = pending
            let preview = String(pending.planMarkdown.prefix(120))
            emitActivity(
                state: CodegActivityState.waiting,
                turnId: pending.approvalId,
                phaseLabel: "计划待批准",
                summaryText: preview,
                pendingActionTitle: preview.isEmpty ? "请确认执行计划" : preview,
                pendingRequestId: pending.approvalId,
                forceRefresh: true
            )
        case .planApprovalResolved(let approvalId):
            if pendingPlanApproval?.approvalId == approvalId { pendingPlanApproval = nil }
            emitActivity(state: CodegActivityState.running, turnId: nil, phaseLabel: "正在执行计划", summaryText: currentSummaryExcerpt(), forceRefresh: true)
        case .promptSuggestion(let suggestion):
            promptSuggestion = suggestion
            if !isPrompting, let summary = completedSummary {
                emitActivity(state: CodegActivityState.completed, turnId: nil, phaseLabel: "回复已完成",
                             summaryText: summary, forceRefresh: true)
            }
        case .turnComplete(_, let stopReason):
            if stopReason == "end_turn" { refreshTurnSummary(afterReply: true) }
            let hadCompaction = liveBlocks.contains { block in
                if case .toolCall(let tool) = block.kind {
                    return ContextCompaction.matches(tool.title)
                }
                return false
            }
            let rawFinalSummary = ActivityPreview.finalReply(liveBlocks)
            let finalSummary = (stopReason == "end_turn" && rawFinalSummary.isEmpty && hadCompaction)
                ? "上下文已压缩" : rawFinalSummary
            let endingEpoch = turnEpoch
            let historyBeforeEnd = turns.last
            completedSummary = stopReason == "end_turn" ? finalSummary : nil
            if completedSummary == nil { promptSuggestion = nil }
            clearTurnState()
            let finalSubagentStatus = stopReason == "cancelled" ? "cancelled" : "completed"
            finalizeRunningInlineSubagents(status: finalSubagentStatus)
            if let id = conversationId {
                onConversationStatusChanged?(id, stopReason == "end_turn" ? "pending_review" : "cancelled")
            }
            let state: String
            let label: String
            if stopReason == "cancelled" {
                state = CodegActivityState.cancelled
                label = "已停止生成"
            } else if stopReason == "end_turn" {
                state = CodegActivityState.completed
                label = (rawFinalSummary.isEmpty && hadCompaction) ? "上下文已压缩" : "回复已完成"
            } else {
                state = CodegActivityState.failed
                label = "执行异常结束"
            }
            emitActivity(
                state: state,
                turnId: nil,
                phaseLabel: label,
                summaryText: finalSummary,
                forceRefresh: true
            )
            turnStartedAtMs = nil
            onTurnStartedChanged?(conversationId, nil)
            if activityObserver && !finalSummary.isEmpty { return }
            Task { [weak self] in
                await self?.loadHistory()
                if let self, !self.stopped, self.turnEpoch == endingEpoch, !self.isPrompting,
                   self.completedSummary?.isEmpty == true, let persisted = self.turns.last,
                   persisted.role == "assistant", persisted != historyBeforeEnd {
                    let reply = ActivityPreview.persistedReply(persisted.blocks)
                    if !reply.isEmpty {
                        self.completedSummary = reply
                        self.emitActivity(state: CodegActivityState.completed, turnId: nil, phaseLabel: "回复已完成",
                                          summaryText: reply, forceRefresh: true)
                    }
                }
                self?.onConversationChanged?()
                await self?.flushNextQueuedMessageIfNeeded()
            }
        case .sessionStarted(let sessionId):
            agentSessionId = sessionId
            resumeSessionId = sessionId
        case .conversationLinked(let linkedId, let linkedFolder):
            var changed = false
            if conversationId == nil {
                conversationId = linkedId
                changed = true
            }
            if folderId == nil, let linkedFolder {
                folderId = linkedFolder
                changed = true
            }
            if changed {
                onConversationChanged?()
                Task { [weak self] in await self?.loadMessageChecks() }
            }
        case .conversationStatusChanged(let cid, let status):
            onConversationStatusChanged?(cid, status)
        case .feedbackSubmitted(let item):
            if item.isVisible {
                var resolved = item
                if consumedFeedbackIds.contains(item.id) {
                    resolved.status = LiveFeedbackBubble.mergedStatus(old: resolved.status, incoming: "delivered")
                }
                liveBlocks.adoptFeedback(resolved)
            } else if item.status == "failed" || item.status == "unsupported" {
                liveBlocks.removeAll { $0.id == "steering-\(item.id)" }
            }
        case .feedbackConsumed(let ids):
            consumedFeedbackIds.formUnion(ids)
            for index in liveBlocks.indices {
                guard case .steering(var item) = liveBlocks[index].kind, ids.contains(item.id) else { continue }
                item.status = LiveFeedbackBubble.mergedStatus(old: item.status, incoming: "delivered")
                liveBlocks[index].kind = .steering(item)
            }
        case .feedbackFailed(let id, let message):
            liveBlocks.removeAll { $0.id == "steering-\(id)" }
            showTransientNotice("插话失败：\(message)")
        case .userMessage(let message):
            let text = joinedUserText(message)
            let imgs = extractedUserImages(message)
            // Match only ambiguous user_message echoes by payload. Explicit feedback
            // operations with identical content still own distinct server IDs.
            if message.messageId != promptMessageId {
                let existing = liveBlocks.contains { $0.id == "steering-\(message.messageId)" }
                if !existing, text != nil || !imgs.isEmpty {
                    let data = imgs.map(\.data)
                    if promptMessageId != nil, text == pendingUserText,
                       data == pendingUserImages.map(\.data) { return }
                    if liveBlocks.contains(where: { block in
                        guard case .steering(let note) = block.kind else { return false }
                        return note.text == (text ?? "") && note.images.map(\.data) == data
                    }) { return }
                }
                // Streamed steps alone do not prove that the first prompt has arrived.
                if existing || (promptMessageId != nil && message.isInterjection(
                    promptId: promptMessageId, hasLiveOutput: !liveBlocks.isEmpty, isPrompting: isPrompting
                )) {
                    liveBlocks.adoptFeedback(LiveFeedbackBubble(id: message.messageId, text: text ?? "",
                                                               images: imgs, status: "delivered"))
                    return
                }
                consumedFeedbackIds.removeAll()
            }
            promptMessageId = message.messageId
            promptSuggestion = nil
            completedSummary = nil
            if let text, text != optimisticUserText {
                pendingUserText = text
            }
            if !imgs.isEmpty {
                pendingUserImages = imgs
            }
            if let id = conversationId {
                onConversationStatusChanged?(id, "in_progress")
            }
        case .error(let message, let code):
            let endedCompaction = isCompacting
            if endedCompaction { isPrompting = false }
            errorMessage = message
            if code != nil {
                emitActivity(state: CodegActivityState.failed, turnId: nil, phaseLabel: "发生错误", summaryText: message, forceRefresh: true)
            }
            if endedCompaction || code != nil, turnStartedAtMs != nil {
                turnStartedAtMs = nil
                onTurnStartedChanged?(conversationId, nil)
            }
        case .statusChanged(let status):
            let endedCompaction = isCompacting && ["error", "idle", "closed", "ready"].contains(status)
            if endedCompaction {
                if status == "idle" || status == "ready" {
                    for index in liveBlocks.indices {
                        if case .toolCall(var tool) = liveBlocks[index].kind,
                           ContextCompaction.matches(tool.title),
                           ContextCompaction.active(tool.status) {
                            tool.status = "completed"
                            liveBlocks[index].kind = .toolCall(tool)
                        }
                    }
                }
                isPrompting = false
            }
            if status == "prompting" {
                if !isPrompting {
                    promptSuggestion = nil
                    completedSummary = nil
                    isPrompting = true
                }
                if let id = conversationId {
                    onConversationStatusChanged?(id, "in_progress")
                }
                emitActivity(state: CodegActivityState.running, turnId: nil, phaseLabel: currentPhaseLabel(), summaryText: currentSummaryExcerpt())
            } else if status == "error" {
                emitActivity(state: CodegActivityState.failed, turnId: nil, phaseLabel: "连接出错", summaryText: errorMessage ?? "连接已中断", forceRefresh: true)
                if turnStartedAtMs != nil {
                    turnStartedAtMs = nil
                    onTurnStartedChanged?(conversationId, nil)
                    if let id = conversationId {
                        onConversationStatusChanged?(id, "cancelled")
                    }
                }
            } else if status == "disconnected" {
                if isPrompting || turnStartedAtMs != nil {
                    isPrompting = false
                    isCancelling = false
                    cancelGuardTask?.cancel()
                    cancelGuardTask = nil
                    turnStartedAtMs = nil
                    onTurnStartedChanged?(conversationId, nil)
                    if let id = conversationId {
                        onConversationStatusChanged?(id, "cancelled")
                    }
                    finalizeRunningInlineSubagents(status: "cancelled")
                    emitActivity(
                        state: CodegActivityState.cancelled,
                        turnId: nil,
                        phaseLabel: "连接已断开",
                        summaryText: "",
                        forceRefresh: true
                    )
                }
            } else if endedCompaction || status == "closed", turnStartedAtMs != nil {
                if endedCompaction && (status == "idle" || status == "ready") {
                    emitActivity(
                        state: CodegActivityState.completed,
                        turnId: nil,
                        phaseLabel: "上下文已压缩",
                        summaryText: "上下文已压缩",
                        forceRefresh: true
                    )
                }
                if status == "closed" {
                    isPrompting = false
                    isCancelling = false
                }
                turnStartedAtMs = nil
                onTurnStartedChanged?(conversationId, nil)
                if status == "closed", let id = conversationId {
                    onConversationStatusChanged?(id, "cancelled")
                }
            } else if isCancelling && (status == "idle" || status == "ready") {
                // 用户已触发停止且服务端回到空闲态时，立即收敛本地状态并刷新历史。
                let endingEpoch = turnEpoch
                settleCancelledLocally(endingEpoch: endingEpoch)
                Task { [weak self] in
                    await self?.loadHistory()
                    self?.onConversationChanged?()
                }
            }
        case .planUpdate(let entries):
            replacePlan(entries)
            if isPrompting, pendingPermission == nil, pendingQuestion == nil, pendingPlanApproval == nil {
                emitActivity(state: CodegActivityState.running, turnId: nil, phaseLabel: "更新计划",
                             summaryText: currentSummaryExcerpt())
            }
        case .sessionConfigOptions(let options):
            if configOptions != options {
                configOptions = options
                Task { [weak self] in await self?.refreshConfiguredContextCapacity() }
            }
            reconcileHeldConfigValues(with: options)
        case .availableCommands(let commands):
            if availableCommands != commands { availableCommands = commands }
        case .interactionResult(let result):
            if result.isInterjection {
                let turnActive = isPrompting || pendingUserText != nil || !pendingUserImages.isEmpty || !liveBlocks.isEmpty
                if turnActive, result.isAcceptedInterjection, let text = result.text, !text.isEmpty {
                    let status = consumedFeedbackIds.contains(result.id)
                        ? LiveFeedbackBubble.mergedStatus(old: result.status, incoming: "delivered")
                        : result.status
                    liveBlocks.adoptFeedback(LiveFeedbackBubble(id: result.id, text: text, status: status))
                } else if result.status == "failed" || result.status == "unsupported" {
                    liveBlocks.removeAll { $0.id == "steering-\(result.id)" }
                }
            } else {
                upsertGrokInteraction(result)
                noteInteractionResult(result)
            }
        case .nativeSideCapability(let available):
            if nativeSideAvailable != available { nativeSideAvailable = available }
        case .modeChanged(let modeId):
            if modes?.currentModeId != modeId {
                if let existing = modes {
                    modes = SessionModeStateInfo(currentModeId: modeId, availableModes: existing.availableModes)
                } else {
                    modes = SessionModeStateInfo(currentModeId: modeId, availableModes: [])
                }
            }
        case .grokModeChanged(let permissionMode, _):
            if let existing = modes, existing.currentModeId != permissionMode {
                modes = SessionModeStateInfo(currentModeId: permissionMode, availableModes: existing.availableModes)
            }
        case .configOptionRejected(let optionName, let requested, let actual):
            noticeMessage = "\(optionName) 无法设为 \(requested)，已保持 \(actual)"
        case .forkSupported(let supported):
            if supportsFork != supported { supportsFork = supported }
        case .rewindSupported(let supported):
            if supportsRewind != supported { supportsRewind = supported }
        case .asyncTask(let delta):
            applyAsyncTaskDelta(delta)
        case .unknown:
            let updated = contextUsage.updating(envelope)
            if updated != contextUsage { contextUsage = updated }
        }
    }

    // MARK: - Scheme A 转写事件处理

    private func applyTranscriptItem(_ item: TranscriptItemPayload) {
        if item.status == "retracted" {
            transcriptItems.removeValue(forKey: item.id)
            liveBlocks.removeAll { $0.id == item.id }
            return
        }

        switch item.type {
        case "reasoning", "assistant_text":
            let isThinking = item.type == "reasoning"
            let incoming = item.text ?? ""
            let previous = transcriptItems[item.id]
            transcriptItems[item.id] = TranscriptItemMeta(
                kind: item.type,
                parentId: item.parentId ?? previous?.parentId,
                textBytes: incoming.utf8.count,
                lastText: incoming
            )
            let delta: String
            if let prev = previous {
                if incoming.hasPrefix(prev.lastText) {
                    delta = String(incoming.dropFirst(prev.lastText.count))
                } else if incoming == prev.lastText {
                    delta = ""
                } else {
                    delta = ""
                }
            } else {
                delta = incoming
            }
            if !delta.isEmpty {
                let parent = item.parentId ?? previous?.parentId
                if let parent, !parent.isEmpty {
                    appendSubagentText(toolCallId: parent, text: delta, thinking: isThinking)
                } else {
                    enqueueText(delta, thinking: isThinking)
                    if !isPrompting { isPrompting = true }
                    emitTextActivity(thinking: isThinking)
                }
            }

        case "tool_call":
            guard let info = item.toolCall else { return }
            if agentType == "codex", info.isStartupReport { return }
            transcriptItems[item.id] = TranscriptItemMeta(
                kind: "tool_call",
                parentId: item.parentId,
                textBytes: (item.inputStreaming ?? "").utf8.count,
                lastText: item.inputStreaming ?? ""
            )
            let alreadyExists = liveBlocks.contains { block in
                if case .toolCall(let current) = block.kind { return current.id == info.id }
                return false
            }
            if alreadyExists {
                enqueueToolUpdate(
                    id: info.id,
                    title: info.title.isEmpty ? nil : info.title,
                    status: info.status.isEmpty ? nil : info.status,
                    content: info.content,
                    rawInput: info.rawInput,
                    rawOutput: info.rawOutput,
                    childSessionId: info.childSessionId,
                    append: false
                )
            } else {
                upsertTool(info)
                if !mergeCodex(info),
                   info.childSessionId != nil || Self.isSubagentTool(name: info.title, kind: info.kind, input: info.rawInput) {
                    upsertInlineSubagent(from: info)
                }
                refreshActivityCommand()
            }
            if !isPrompting { isPrompting = true }

        case "todo":
            if !item.todoEntries.isEmpty {
                replacePlan(item.todoEntries, itemId: item.id)
                if isPrompting, pendingPermission == nil, pendingQuestion == nil, pendingPlanApproval == nil {
                    emitActivity(
                        state: CodegActivityState.running,
                        turnId: nil,
                        phaseLabel: "更新计划",
                        summaryText: currentSummaryExcerpt()
                    )
                }
            }

        case "plan":
            let incoming = item.text ?? ""
            transcriptItems[item.id] = TranscriptItemMeta(
                kind: "plan",
                parentId: item.parentId,
                textBytes: incoming.utf8.count,
                lastText: incoming
            )

        case "user_message":
            let message = PendingUserMessage(messageId: item.opId ?? item.id, blocks: item.userBlocks)
            let text = joinedUserText(message)
            let imgs = extractedUserImages(message)
            if item.userSource == "steer" {
                let data = imgs.map(\.data)
                let duplicate = liveBlocks.contains { block in
                    guard case .steering(let note) = block.kind else { return false }
                    return note.id == item.id || note.id == (item.opId ?? "")
                        || (note.text == (text ?? "") && note.images.map(\.data) == data)
                }
                if !duplicate {
                    liveBlocks.adoptFeedback(LiveFeedbackBubble(
                        id: item.opId ?? item.id,
                        text: text ?? "",
                        images: imgs,
                        status: "delivered"
                    ))
                } else {
                    // 已存在乐观气泡时仅推进其状态为已送达，不重复插入。
                    for index in liveBlocks.indices {
                        guard case .steering(var note) = liveBlocks[index].kind else { continue }
                        if note.id == item.id || note.id == (item.opId ?? "")
                            || (note.text == (text ?? "") && note.images.map(\.data) == data) {
                            note.status = LiveFeedbackBubble.mergedStatus(old: note.status, incoming: "delivered")
                            liveBlocks[index].kind = .steering(note)
                            break
                        }
                    }
                }
            } else {
                promptMessageId = message.messageId
                promptSuggestion = nil
                completedSummary = nil
                if let text, text != optimisticUserText {
                    pendingUserText = text
                }
                if !imgs.isEmpty {
                    pendingUserImages = imgs
                }
                if let id = conversationId {
                    onConversationStatusChanged?(id, "in_progress")
                }
            }

        case "subagent":
            if let parentId = item.parentId, !parentId.isEmpty {
                updateInlineSubagent(
                    toolCallId: parentId,
                    title: item.subagentTitle,
                    status: item.status == "in_progress" ? "running" : item.status,
                    content: nil,
                    rawInput: nil,
                    rawOutput: nil,
                    childSessionId: item.subagentChildSessionId,
                    append: false
                )
            }

        case "background_task":
            if let delta = item.asyncTask {
                applyAsyncTaskDelta(delta)
            }

        case "notice":
            if let text = item.noticeText, !text.isEmpty {
                showTransientNotice(text)
            }

        case "error":
            if let message = item.errorMessage, !message.isEmpty {
                errorMessage = message
            }

        case "unmodelled":
            if item.unmodelledFrame == "context_compaction" {
                let status = item.status
                if !isPrompting && ContextCompaction.active(status) {
                    isPrompting = true
                }
                enqueueToolUpdate(
                    id: item.id,
                    title: "context_compaction",
                    status: status,
                    content: nil,
                    rawInput: nil,
                    rawOutput: nil,
                    childSessionId: nil,
                    append: false
                )
            }

        default:
            break
        }
    }

    private func applyTranscriptAppendText(itemId: String, channel: String, from: Int?, text: String) {
        guard !text.isEmpty else { return }
        if channel == "input" {
            // 工具参数流式片段归属于工具输入频道，不得渲染到正文气泡。
            if var meta = transcriptItems[itemId], meta.kind == "tool_call" {
                let delta = deduplicatedDelta(incoming: text, from: from, existingBytes: meta.textBytes)
                guard !delta.isEmpty else { return }
                meta.textBytes += delta.utf8.count
                meta.lastText += delta
                transcriptItems[itemId] = meta
                enqueueToolUpdate(
                    id: itemId,
                    title: nil,
                    status: nil,
                    content: nil,
                    rawInput: meta.lastText,
                    rawOutput: nil,
                    childSessionId: nil,
                    append: false
                )
            }
            return
        }

        var meta = transcriptItems[itemId] ?? TranscriptItemMeta(
            kind: "assistant_text",
            parentId: nil,
            textBytes: 0,
            lastText: ""
        )
        let delta = deduplicatedDelta(incoming: text, from: from, existingBytes: meta.textBytes)
        guard !delta.isEmpty else { return }
        meta.textBytes += delta.utf8.count
        meta.lastText += delta
        transcriptItems[itemId] = meta

        if meta.kind == "plan" {
            return
        }
        let isThinking = meta.kind == "reasoning"
        if let parent = meta.parentId, !parent.isEmpty {
            appendSubagentText(toolCallId: parent, text: delta, thinking: isThinking)
            return
        }
        enqueueText(delta, thinking: isThinking)
        if !isPrompting { isPrompting = true }
        emitTextActivity(thinking: isThinking)
    }

    private func applyTranscriptItemClose(itemId: String, status: String) {
        if status == "retracted" {
            transcriptItems.removeValue(forKey: itemId)
            liveBlocks.removeAll { $0.id == itemId }
            return
        }
        guard let meta = transcriptItems[itemId] else { return }
        if meta.kind == "tool_call" {
            enqueueToolUpdate(
                id: itemId,
                title: nil,
                status: status,
                content: nil,
                rawInput: nil,
                rawOutput: nil,
                childSessionId: nil,
                append: false
            )
        }
    }

    private func applyTranscriptItemRebind(from: String, to: String) {
        guard !from.isEmpty, !to.isEmpty, from != to else { return }
        if let meta = transcriptItems.removeValue(forKey: from) {
            transcriptItems[to] = meta
        }
        for index in liveBlocks.indices {
            if case .toolCall(let info) = liveBlocks[index].kind, info.id == from {
                let rebound = ToolCallInfo(
                    id: to,
                    title: info.title,
                    kind: info.kind,
                    status: info.status,
                    content: info.content,
                    rawInput: info.rawInput,
                    rawOutput: info.rawOutput,
                    isError: info.isError,
                    childSessionId: info.childSessionId
                )
                liveBlocks[index] = LiveBlock(id: to, kind: .toolCall(rebound))
            }
        }
    }

    private func applyTranscriptRequestOpen(requestId: String, payload: TranscriptRequestPayload) {
        switch payload {
        case .permission(let pending):
            transcriptRequestKinds[requestId] = "permission"
            pendingPermission = pending
            let allowOpt = pending.options.first(where: { !isRejectOption($0.kind) })?.optionId
            let denyOpt = pending.options.first(where: { isRejectOption($0.kind) })?.optionId
            emitActivity(
                state: CodegActivityState.waiting,
                turnId: pending.requestId,
                phaseLabel: "等待权限审批",
                summaryText: pending.toolCallTitle ?? "需要你的确认才能继续",
                pendingActionTitle: pending.toolCallTitle ?? "需要你的确认才能继续",
                pendingRequestId: pending.requestId,
                pendingAllowOptionId: allowOpt,
                pendingDenyOptionId: denyOpt,
                forceRefresh: true
            )
        case .question(let pending):
            transcriptRequestKinds[requestId] = "question"
            pendingQuestion = pending
            let firstQ = pending.questions.first?.question ?? "智能体提出了一个问题"
            emitActivity(
                state: CodegActivityState.waiting,
                turnId: pending.questionId,
                phaseLabel: "智能体询问",
                summaryText: firstQ,
                pendingActionTitle: firstQ,
                pendingRequestId: pending.questionId,
                forceRefresh: true
            )
        case .planApproval(let pending):
            transcriptRequestKinds[requestId] = "plan"
            pendingPlanApproval = pending
            let preview = String(pending.planMarkdown.prefix(120))
            emitActivity(
                state: CodegActivityState.waiting,
                turnId: pending.approvalId,
                phaseLabel: "计划待批准",
                summaryText: preview,
                pendingActionTitle: preview.isEmpty ? "请确认执行计划" : preview,
                pendingRequestId: pending.approvalId,
                forceRefresh: true
            )
        }
    }

    private func applyTranscriptRequestClosed(requestId: String) {
        let kind = transcriptRequestKinds.removeValue(forKey: requestId)
        var cleared = false
        if pendingPermission?.requestId == requestId {
            pendingPermission = nil
            cleared = true
        }
        if pendingQuestion?.questionId == requestId {
            pendingQuestion = nil
            cleared = true
        }
        if pendingPlanApproval?.approvalId == requestId {
            pendingPlanApproval = nil
            cleared = true
        }
        guard cleared, isPrompting else { return }
        let label = kind == "plan" ? "正在执行计划" : "已继续执行"
        emitActivity(
            state: CodegActivityState.running,
            turnId: nil,
            phaseLabel: label,
            summaryText: currentSummaryExcerpt(),
            forceRefresh: true
        )
    }

    /// 按 `from` UTF-8 字节偏移裁剪重复片段，防止重放或快照补发导致文字重复。
    private func deduplicatedDelta(incoming: String, from: Int?, existingBytes: Int) -> String {
        guard let from, from < existingBytes else { return incoming }
        let overlap = existingBytes - from
        let utf8 = incoming.utf8
        guard overlap < utf8.count else { return "" }
        guard let start = utf8.index(utf8.startIndex, offsetBy: overlap, limitedBy: utf8.endIndex) else {
            return ""
        }
        return String(decoding: utf8[start...], as: UTF8.self)
    }

    // MARK: - Live Activity Excerpt Helpers

    private func refreshActivityCommand(inputChanged: Bool = false, statusChanged: Bool = false) {
        let next = ActivityPreview.command(in: liveBlocks)
        let detail = ActivityPreview.detail(for: liveBlocks)
        let compactionStatusChanged = statusChanged && liveBlocks.contains { block in
            if case .toolCall(let tool) = block.kind { return ContextCompaction.matches(tool.title) }
            return false
        }
        guard inputChanged || compactionStatusChanged || next != activityCommand || detail != activityDetail || activityBlockID != liveBlocks.last?.id else { return }
        activityBlockID = liveBlocks.last?.id
        activityDetail = detail
        activityCommand = next
        guard isPrompting, pendingPermission == nil, pendingQuestion == nil, pendingPlanApproval == nil else { return }
        emitActivity(state: CodegActivityState.running, turnId: nil, phaseLabel: currentPhaseLabel(),
                     summaryText: currentSummaryExcerpt(), forceRefresh: true)
    }

    private func currentPhaseLabel() -> String {
        for block in liveBlocks.reversed() {
            switch block.kind {
            case .toolCall(let tool):
                if ContextCompaction.matches(tool.title) {
                    return ContextCompaction.active(tool.status) ? "正在压缩上下文" : "上下文已压缩"
                }
                return "正在执行工具"
            case .text(let text) where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                return "正在回复"
            case .thinking(let text) where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                return "正在思考"
            default:
                continue
            }
        }
        return "正在处理中"
    }

    private func currentSummaryExcerpt() -> String {
        for block in liveBlocks.reversed() {
            switch block.kind {
            case .text(let text), .thinking(let text):
                let line = ActivityPreview.latestLine(text, limit: 140)
                if !line.isEmpty { return line }
            default: continue
            }
        }
        return ""
    }

    private func compactExcerpt(_ raw: String) -> String {
        CodegPlainText.cleanSummary(raw, maxChars: 132)
    }

    // MARK: - Async Tasks & Subagents

    private func applyAsyncTaskDelta(_ delta: AsyncTaskDeltaPayload) {
        var history = taskHistory
        guard history.allows(delta.taskId, running: ["running", "in_progress", "pending"].contains(delta.state ?? ""),
                             revision: delta.revision, connection: connectionId, seq: lastAppliedSeq,
                             spawned: delta.spawned) else { return }
        if let idx = asyncTasks.firstIndex(where: { $0.taskId == delta.taskId }) {
            if let revision = delta.revision { asyncTasks[idx].revision = revision }
            if let name = delta.name, !name.isEmpty { asyncTasks[idx].name = name }
            if let taskType = delta.taskType, !taskType.isEmpty { asyncTasks[idx].taskType = taskType }
            if let description = delta.description, !description.isEmpty { asyncTasks[idx].description = description }
            if let state = delta.state, !state.isEmpty { asyncTasks[idx].state = state }
            if let summary = delta.summary, !summary.isEmpty { asyncTasks[idx].summary = summary }
            if let lastTool = delta.lastToolName, !lastTool.isEmpty { asyncTasks[idx].lastToolName = lastTool }
            if let path = delta.outputFilePath, !path.isEmpty { asyncTasks[idx].outputFilePath = path }
            if let toolCallId = delta.toolCallId { asyncTasks[idx].toolCallId = toolCallId }
            if let phase = delta.phase, !phase.isEmpty { asyncTasks[idx].phase = phase }
            if let currentAgent = delta.currentAgent, !currentAgent.isEmpty { asyncTasks[idx].currentAgent = currentAgent }
            if let exitCode = delta.exitCode { asyncTasks[idx].exitCode = exitCode }
            if let tail = delta.outputTail, !tail.isEmpty { asyncTasks[idx].outputTail = tail }
            if let canStop = delta.canStop { asyncTasks[idx].canStop = canStop }
            if let childSessionId = delta.childSessionId { asyncTasks[idx].childSessionId = childSessionId }
            return
        }
        asyncTasks.append(AsyncTaskRecord(
            revision: delta.revision,
            taskId: delta.taskId,
            name: delta.name ?? delta.description ?? "后台任务",
            taskType: delta.taskType ?? "task",
            description: delta.description ?? delta.summary ?? delta.name ?? "后台任务",
            state: delta.state ?? "running",
            summary: delta.summary,
            lastToolName: delta.lastToolName,
            outputFilePath: delta.outputFilePath,
            toolCallId: delta.toolCallId,
            phase: delta.phase,
            currentAgent: delta.currentAgent,
            exitCode: delta.exitCode,
            outputTail: delta.outputTail,
            canStop: delta.canStop ?? true,
            childSessionId: delta.childSessionId
        ))
    }

    private func mergeCodex(_ info: ToolCallInfo) -> Bool {
        guard agentType == "codex" else { return false }
        var rows = subagents
        guard NativeChildEvent.mergeCodex(call: info.id, name: info.title, input: info.rawInput,
                                          output: info.rawOutput ?? info.content, date: Date(), into: &rows) else { return false }
        if rows != subagents { subagents = rows }
        return true
    }

    private func syncLiveSubagentsFromBlocks() {
        for block in liveBlocks {
            if case .toolCall(let info) = block.kind, !mergeCodex(info),
               info.childSessionId != nil || Self.isSubagentTool(name: info.title, kind: info.kind, input: info.rawInput) {
                upsertInlineSubagent(from: info)
            }
        }
    }

    private func rebuildHistoricalSubagents() {
        var liveRunningIds = Set<String>()
        if isPrompting {
            for block in liveBlocks {
                if case .toolCall(let info) = block.kind {
                    liveRunningIds.insert(info.id)
                }
            }
        }
        var updated = subagents
        var results: [String: (String?, Bool, String?)] = [:]
        for turn in turns {
            for block in turn.blocks {
                if case .toolResult(let id, let output, let isError, let childId) = block, let id, !id.isEmpty {
                    results[id] = (output, isError, childId)
                }
            }
        }
        for turn in turns {
            for (index, block) in turn.blocks.enumerated() {
                guard case .toolUse(let rawId, let name, let input, let status, let nativeId) = block else { continue }
                let childId = nativeId ?? rawId.flatMap { results[$0]?.2 }
                let toolId = rawId ?? "hist-\(turn.id)-\(index)"
                if agentType == "codex", NativeChildEvent.mergeCodex(call: toolId, name: name, input: input,
                    output: results[toolId]?.0, date: ChineseTime.parseDate(turn.timestamp), into: &updated, historical: true) { continue }
                guard childId != nil || Self.isSubagentTool(name: name, kind: nil, input: input) else { continue }
                let itemId = "tool-\(toolId)"
                let matched = rawId.flatMap { results[$0] }
                let parsed = Self.extractSubagentMeta(name: name, input: input)
                let resolvedStatus: String
                if liveRunningIds.contains(toolId) {
                    resolvedStatus = "running"
                } else if let matched {
                    resolvedStatus = matched.1 ? "failed" : "completed"
                } else if let s = status?.lowercased(), s == "failed" || s == "error" {
                    resolvedStatus = "failed"
                } else if let s = status?.lowercased(), s == "completed" {
                    resolvedStatus = "completed"
                } else {
                    // Historical turn without a result was interrupted/cancelled — never spin forever.
                    resolvedStatus = "cancelled"
                }
                let output = matched?.0 ?? ""
                if let idx = updated.firstIndex(where: { $0.id == itemId }) {
                    if let childId { updated[idx].childSessionId = childId }
                    if updated[idx].activityDate == nil { updated[idx].activityDate = ChineseTime.parseDate(turn.timestamp) }
                    updated[idx].title = parsed.title
                    updated[idx].agentName = parsed.agentName
                    if updated[idx].prompt == nil { updated[idx].prompt = parsed.prompt }
                    updated[idx].status = resolvedStatus
                    if !output.isEmpty && (updated[idx].outputText.isEmpty || NativeChildEvent.background(output) != nil) {
                        updated[idx].outputText = output
                    }
                } else {
                    updated.append(SubagentItem(
                        id: itemId,
                        source: .inlineTool(toolCallId: toolId),
                        title: parsed.title,
                        agentName: parsed.agentName,
                        prompt: parsed.prompt,
                        status: resolvedStatus,
                        thinkingText: "",
                        outputText: output,
                        toolCalls: [],
                        childConversationId: nil,
                        childSessionId: childId, activityDate: ChineseTime.parseDate(turn.timestamp)
                    ))
                }
            }
        }
        if updated != subagents { subagents = updated }
    }

    private func upsertInlineSubagent(from info: ToolCallInfo) {
        let itemId = "tool-\(info.id)"
        let meta = Self.extractSubagentMeta(name: info.title, input: info.rawInput)
        let status = info.status.isEmpty ? "running" : info.status
        let out = info.rawOutput ?? info.content ?? ""
        if let idx = subagents.firstIndex(where: { $0.id == itemId }) {
            if let id = info.childSessionId { subagents[idx].childSessionId = id }
            subagents[idx].title = meta.title
            subagents[idx].agentName = meta.agentName
            if let prompt = meta.prompt, !prompt.isEmpty { subagents[idx].prompt = prompt }
            subagents[idx].status = status
            if !out.isEmpty { subagents[idx].outputText = out }
            return
        }
        subagents.append(SubagentItem(
            id: itemId,
            source: .inlineTool(toolCallId: info.id),
            title: meta.title,
            agentName: meta.agentName,
            prompt: meta.prompt,
            status: status,
            thinkingText: "",
            outputText: out,
            toolCalls: [],
            childConversationId: nil,
            childSessionId: info.childSessionId, activityDate: Date()
        ))
    }

    private func updateInlineSubagent(
        toolCallId: String,
        title: String?,
        status: String?,
        content: String?,
        rawInput: String?,
        rawOutput: String?,
        childSessionId: String?,
        append: Bool
    ) {
        let itemId = "tool-\(toolCallId)"
        guard let idx = subagents.firstIndex(where: { $0.id == itemId }) else {
            if childSessionId != nil || Self.isSubagentTool(name: title ?? "", kind: nil, input: rawInput) {
                let info = ToolCallInfo(
                    id: toolCallId,
                    title: title ?? "Subagent",
                    kind: "subagent",
                    status: status ?? "running",
                    content: content,
                    rawInput: rawInput,
                    rawOutput: rawOutput,
                    isError: status == "failed",
                    childSessionId: childSessionId
                )
                upsertInlineSubagent(from: info)
            }
            return
        }
        if let childSessionId { subagents[idx].childSessionId = childSessionId }
        if let rawInput, !rawInput.isEmpty {
            let meta = Self.extractSubagentMeta(name: title ?? subagents[idx].agentName, input: rawInput)
            subagents[idx].title = meta.title
            subagents[idx].agentName = meta.agentName
            if let p = meta.prompt, !p.isEmpty { subagents[idx].prompt = p }
        }
        if let status, !status.isEmpty {
            subagents[idx].status = status
        }
        if let rawOutput, !rawOutput.isEmpty {
            if append {
                subagents[idx].outputText += rawOutput
            } else {
                subagents[idx].outputText = rawOutput
            }
        } else if let content, !content.isEmpty {
            if subagents[idx].outputText.isEmpty || !append {
                subagents[idx].outputText = content
            }
        }
    }

    private func appendSubagentText(toolCallId: String, text: String, thinking: Bool) {
        let itemId = "tool-\(toolCallId)"
        if let idx = subagents.firstIndex(where: { $0.id == itemId }) {
            if thinking {
                subagents[idx].thinkingText += text
            } else {
                subagents[idx].outputText += text
            }
            return
        }
        subagents.append(SubagentItem(
            id: itemId,
            source: .inlineTool(toolCallId: toolCallId),
            title: "子代理",
            agentName: "Agent",
            prompt: nil,
            status: "running",
            thinkingText: thinking ? text : "",
            outputText: thinking ? "" : text,
            toolCalls: [],
            childConversationId: nil, activityDate: Date()
        ))
    }

    private func finalizeRunningInlineSubagents(status: String) {
        for idx in subagents.indices {
            if case .inlineTool = subagents[idx].source, subagents[idx].childSessionId == nil, subagents[idx].isRunning {
                subagents[idx].status = status
            }
        }
    }

    private static func canonicalToolName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Strip MCP / host prefixes: mcp__srv__tool, srv/tool, srv:tool, srv.tool
        var name = trimmed
        if name.hasPrefix("mcp__") {
            let parts = name.components(separatedBy: "__")
            if let last = parts.last, !last.isEmpty { name = last }
        } else if let idx = name.lastIndex(where: { $0 == "/" || $0 == ":" || $0 == "." }) {
            let suffix = String(name[name.index(after: idx)...])
            if !suffix.isEmpty { name = suffix }
        }
        if name.contains("__"), let last = name.components(separatedBy: "__").last, !last.isEmpty {
            name = last
        }
        return name
    }

    private static let nonSubagentTools: Set<String> = [
        "get_command_or_subagent_output",
        "manage_subagents",
        "define_subagent",
        "list_subagents",
        "kill_subagent",
        "get_delegation_status",
        "cancel_delegation",
        "steer_delegation",
        "resume_delegation",
        "send_message",
        "check_user_feedback",
        "run_command",
        "manage_task",
        "bash",
        "shell",
        "terminal",
    ]

    private static let strictSubagentTools: Set<String> = [
        "delegate_to_agent",
        "invoke_subagent",
        "spawn_agent", "spawnagent",
        "spawn_subagent",
        "run_subagent",
        "start_subagent",
        "launch_subagent",
        "create_subagent",
        "dispatch_subagent",
        "agent",
    ]

    private static func isSubagentTool(name: String, kind: String?, input: String?) -> Bool {
        let canonical = canonicalToolName(name)
        if nonSubagentTools.contains(canonical) {
            return false
        }
        if strictSubagentTools.contains(canonical) {
            return true
        }
        let lowerKind = (kind ?? "").lowercased()
        if lowerKind == "subagent" || lowerKind == "delegate" {
            return true
        }
        // Claude Code / ACP `Task` tool is only a subagent when it carries subagent_type or Task variant
        if canonical == "task" {
            if let raw = input,
               raw.contains("\"subagent_type\"") || raw.contains("\"variant\":\"Task\"") || raw.contains("\"prompt\"") {
                return true
            }
            return false
        }
        if let raw = input, raw.contains("\"subagent_type\"") || raw.contains("\"variant\":\"Task\"") {
            return true
        }
        return false
    }

    private static func extractSubagentMeta(name: String, input: String?) -> (title: String, agentName: String, prompt: String?) {
        let fallbackName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Agent" : name
        guard let raw = input?.trimmingCharacters(in: .whitespacesAndNewlines),
              let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (fallbackName, fallbackName, input)
        }
        let desc = (dict["description"] as? String)
            ?? (dict["role"] as? String)
            ?? (dict["toolSummary"] as? String)
            ?? (dict["title"] as? String)
        let prompt = (dict["prompt"] as? String)
            ?? (dict["task"] as? String)
            ?? (dict["instructions"] as? String)
            ?? (dict["message"] as? String)
        let agent = (dict["subagent_type"] as? String)
            ?? (dict["agent_type"] as? String)
            ?? (dict["typeName"] as? String)
            ?? fallbackName
        let cleanTitle: String
        if let desc, !desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cleanTitle = CodegPlainText.cleanSummary(desc, maxChars: 60)
        } else if let prompt, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cleanTitle = CodegPlainText.cleanSummary(prompt, maxChars: 60)
        } else {
            cleanTitle = agent
        }
        return (cleanTitle, agent, prompt)
    }

    private func isRejectOption(_ kind: String) -> Bool {
        let v = kind.lowercased()
        return v.contains("reject") || v.contains("deny") || v.contains("cancel") || v.contains("refuse")
    }

    // MARK: - Live blocks

    /// Streamed text is coalesced to 8–17fps so per-token deltas do not re-render the
    /// transcript (and push a Live Activity update) for every character.
    private func enqueueText(_ text: String, thinking: Bool) {
        guard !text.isEmpty else { return }
        if pendingTextChunks.last?.thinking == thinking {
            pendingTextChunks[pendingTextChunks.count - 1].text.append(text)
        } else {
            pendingTextChunks.append((text: text, thinking: thinking))
        }
        scheduleLiveFlush()
    }

    private static let terminalToolStatuses: Set<String> = [
        "completed", "failed", "cancelled", "canceled", "done", "success", "stopped",
    ]

    private func enqueueToolUpdate(
        id: String,
        title: String?,
        status: String?,
        content: String?,
        rawInput: String?,
        rawOutput: String?,
        childSessionId: String?,
        append: Bool
    ) {
        var entry = pendingToolUpdates[id] ?? PendingToolUpdate()
        if pendingToolUpdates[id] == nil {
            pendingToolOrder.append(id)
        }
        if let title { entry.title = title }
        if let status {
            entry.status = status
            entry.statusChanged = true
        }
        if let content { entry.content = content }
        if let rawInput {
            entry.rawInput = rawInput
            entry.inputChanged = true
        }
        if let rawOutput {
            if append {
                if let existing = entry.rawOutput {
                    entry.rawOutput = existing + rawOutput
                } else {
                    entry.rawOutput = rawOutput
                    entry.appendOutput = true
                }
            } else {
                entry.rawOutput = rawOutput
                entry.appendOutput = false
            }
        }
        if let childSessionId { entry.childSessionId = childSessionId }
        pendingToolUpdates[id] = entry

        let isTerminal = status.map { Self.terminalToolStatuses.contains($0.lowercased()) } ?? false
        if isTerminal || title.map(ContextCompaction.matches) == true {
            flushPendingText()
        } else {
            scheduleLiveFlush()
        }
    }

    private func scheduleLiveFlush() {
        guard textFlushTask == nil else { return }
        let delay: UInt64
        if liveBlocks.count >= 24 {
            delay = 120_000_000
        } else {
            switch liveBlocks.last?.kind {
            case .text(let value), .thinking(let value): delay = value.utf8.count > 4096 ? 120_000_000 : 60_000_000
            default: delay = 60_000_000
            }
        }
        textFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.flushPendingText()
        }
    }

    private func flushPendingText() {
        textFlushTask?.cancel()
        textFlushTask = nil
        let hasText = !pendingTextChunks.isEmpty
        let hasTools = !pendingToolOrder.isEmpty
        guard hasText || hasTools else { return }
        let chunks = pendingTextChunks
        let toolOrder = pendingToolOrder
        let toolUpdates = pendingToolUpdates
        pendingTextChunks.removeAll()
        pendingToolOrder.removeAll()
        pendingToolUpdates.removeAll()

        var blocks = liveBlocks
        for chunk in chunks {
            appendText(chunk.text, thinking: chunk.thinking, to: &blocks)
        }
        var flushedTools: [(id: String, update: PendingToolUpdate, merged: ToolCallInfo?)] = []
        var anyInputChanged = false
        var anyStatusChanged = false
        for id in toolOrder {
            guard let update = toolUpdates[id] else { continue }
            let merged = applyToolUpdate(
                id: id,
                title: update.title,
                status: update.status,
                content: update.content,
                rawInput: update.rawInput,
                rawOutput: update.rawOutput,
                childSessionId: update.childSessionId,
                append: update.appendOutput,
                in: &blocks
            )
            flushedTools.append((id: id, update: update, merged: merged))
            if update.inputChanged { anyInputChanged = true }
            if update.statusChanged { anyStatusChanged = true }
        }
        liveBlocks = blocks

        for item in flushedTools {
            if let merged = item.merged, mergeCodex(merged) {
                continue
            }
            updateInlineSubagent(
                toolCallId: item.id,
                title: item.update.title,
                status: item.update.status,
                content: item.update.content,
                rawInput: item.update.rawInput,
                rawOutput: item.update.rawOutput,
                childSessionId: item.update.childSessionId,
                append: item.update.appendOutput
            )
        }
        if !flushedTools.isEmpty {
            refreshActivityCommand(inputChanged: anyInputChanged, statusChanged: anyStatusChanged)
        }
    }

    private func clearPendingText() {
        cancelTrailingActivity()
        textFlushTask?.cancel()
        textFlushTask = nil
        pendingTextChunks.removeAll()
        pendingToolOrder.removeAll()
        pendingToolUpdates.removeAll()
    }

    private func cancelTrailingActivity() {
        trailingActivity?.cancel()
        trailingActivity = nil
    }

    private func emitTextActivity(thinking: Bool) {
        guard !stopped, pendingPermission == nil, pendingQuestion == nil, pendingPlanApproval == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let remaining = 1 - (now - lastTextActivityAt)
        if lastTextActivityThinking == thinking, remaining > 0 {
            guard trailingActivity == nil else { return }
            trailingActivity = Task { [weak self] in
                try? await Task.sleep(for: .seconds(remaining))
                guard !Task.isCancelled, let self else { return }
                self.trailingActivity = nil
                guard self.isPrompting else { return }
                self.emitTextActivity(thinking: thinking)
            }
            return
        }
        lastTextActivityThinking = thinking
        lastTextActivityAt = now
        flushPendingText()
        emitActivity(
            state: CodegActivityState.running,
            turnId: nil,
            phaseLabel: thinking ? "正在思考" : "正在回复",
            summaryText: currentSummaryExcerpt()
        )
    }

    private func appendText(_ text: String, thinking: Bool, to blocks: inout [LiveBlock]) {
        if let index = blocks.indices.last {
            switch blocks[index].kind {
            case .text(let existing) where !thinking:
                blocks[index].kind = .text(existing + text)
                return
            case .thinking(let existing) where thinking:
                blocks[index].kind = .thinking(existing + text)
                return
            default:
                break
            }
        }
        let prefix = thinking ? "thinking" : "text"
        let kind: LiveBlock.Kind = thinking ? .thinking(text) : .text(text)
        blocks.append(LiveBlock(id: "\(prefix)-\(UUID().uuidString)", kind: kind))
    }

    private func upsertTool(_ info: ToolCallInfo) {
        if let index = liveBlocks.firstIndex(where: { block in
            if case .toolCall(let current) = block.kind { return current.id == info.id }
            return false
        }) {
            liveBlocks[index].kind = .toolCall(info)
            return
        }
        liveBlocks.append(LiveBlock(id: info.id, kind: .toolCall(info)))
    }

    private func applyToolUpdate(
        id: String,
        title: String?,
        status: String?,
        content: String?,
        rawInput: String?,
        rawOutput: String?,
        childSessionId: String?,
        append: Bool,
        in blocks: inout [LiveBlock]
    ) -> ToolCallInfo? {
        let index: Int
        if let existing = blocks.firstIndex(where: { block in
            if case .toolCall(let current) = block.kind { return current.id == id }
            return false
        }) {
            index = existing
        } else {
            guard !id.isEmpty, let title, ContextCompaction.matches(title) else { return nil }
            index = blocks.count
            blocks.append(LiveBlock(id: id, kind: .toolCall(ToolCallInfo(id: id, title: title))))
        }
        guard case .toolCall(var info) = blocks[index].kind else { return nil }
        if let title, !ContextCompaction.matches(info.title) { info.title = title }
        if let childSessionId { info.childSessionId = childSessionId }
        if let status { info.status = status }
        if let content { info.content = content }
        if let rawInput { info.rawInput = rawInput }
        if let rawOutput {
            if append {
                info.rawOutput = (info.rawOutput ?? "") + rawOutput
            } else {
                info.rawOutput = rawOutput
            }
        }
        if let status { info.isError = status == "failed" }
        blocks[index].kind = .toolCall(info)
        return info
    }

    private func replacePlan(_ entries: [PlanEntry], itemId: String? = nil) {
        guard !entries.isEmpty else {
            liveBlocks.removeAll { block in
                if case .plan = block.kind { return true }
                return false
            }
            return
        }
        if let itemId, !itemId.isEmpty,
           let index = liveBlocks.firstIndex(where: { $0.id == itemId }) {
            liveBlocks[index].kind = .plan(entries)
            return
        }
        // 与后端 `SessionState` 与 `items/mod.rs` 保持一致：计划更新后移动到当前回合末尾。
        liveBlocks.removeAll { block in
            if case .plan = block.kind { return true }
            return false
        }
        let blockId = (itemId?.isEmpty == false) ? itemId! : "plan-\(UUID().uuidString)"
        liveBlocks.append(LiveBlock(id: blockId, kind: .plan(entries)))
    }

    private func extractedUserImages(_ message: PendingUserMessage?) -> [PendingUserImage] {
        guard let message else { return [] }
        var images: [PendingUserImage] = []
        for (idx, block) in message.blocks.enumerated() {
            if case .image(let b64, let mime) = block,
               !b64.isEmpty,
               let data = Data(base64Encoded: b64) {
                images.append(PendingUserImage(
                    id: "\(message.messageId)-img-\(idx)",
                    data: data,
                    mimeType: mime
                ))
            }
        }
        return images
    }

    private func joinedUserText(_ message: PendingUserMessage?) -> String? {
        guard let message else { return nil }
        var parts: [String] = []
        for block in message.blocks {
            if case .text(let text) = block, !text.isEmpty {
                parts.append(text)
            }
        }
        let joined = parts.joined(separator: "\n")
        return joined.isEmpty ? nil : joined
    }

    private func emitActivity(
        state: String,
        turnId: String?,
        phaseLabel: String,
        summaryText: String,
        newTurn: Bool = false,
        pendingActionTitle: String? = nil,
        pendingRequestId: String? = nil,
        pendingAllowOptionId: String? = nil,
        pendingDenyOptionId: String? = nil,
        forceRefresh: Bool = false
    ) {
        // A pending excerpt belongs to the previous phase, never to a tool, approval or completion.
        cancelTrailingActivity()
        let session = conversationId.map(String.init) ?? agentSessionId ?? connectionIdValue ?? "0"
        // Provider request IDs are opaque. Only the deep-link turn needs URL token syntax.
        let turn = turnId.flatMap { CodegActivityLink.isSessionToken($0) ? $0 : nil } ?? "turn-\(turnEpoch)"
        guard CodegActivityLink.isSessionToken(session), CodegActivityLink.isSessionToken(turn) else {
            return
        }
        let displayTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? folderName
            ?? "新对话"
        if !CodegActivityState.isTerminal(state), turnStartedAtMs == nil {
            turnEpoch &+= 1
            turnStartedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
            onTurnStartedChanged?(conversationId, turnStartedAtMs)
        }
        var detail: IslandDetail?
        var allowOnce = pendingAllowOptionId
        if state == CodegActivityState.running, let last = liveBlocks.last, case .toolCall = last.kind {
            detail = activityDetail
        } else if state == CodegActivityState.waiting {
            if let permission = pendingPermission, permission.requestId == pendingRequestId {
                let options = permission.options
                allowOnce = options.first(where: { $0.kind == "allow_once" })?.optionId
                let always = options.first(where: { $0.kind == "allow_always" })?.optionId
                detail = IslandDetail(allowAlways: always, openInApp: allowOnce == nil && always == nil)
            } else if let question = pendingQuestion, question.questionId == pendingRequestId,
                      question.questions.count == 1, let spec = question.questions.first,
                      spec.isSecret != true, !spec.multiSelect {
                // AppIntent resolves the original label by index. Only shorten the button caption.
                let choices = spec.options.map { option in
                    let title = option.label.replacingOccurrences(of: #"(?i)\s*[（(](recommended|推荐)[）)]\s*$"#,
                        with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
                    return title.count > 12 ? String(title.prefix(11)) + "…" : title
                }
                let fits = (1...4).contains(choices.count) && Set(choices).count == choices.count &&
                    choices.allSatisfy { !$0.isEmpty && $0.utf8.count <= 96 }
                detail = IslandDetail(choices: fits ? choices : nil, openInApp: !fits)
            } else { detail = IslandDetail(openInApp: true) }
        }
        if state == CodegActivityState.running, !newTurn {
            let steps = ActivityPreview.steps(in: liveBlocks)
            if !steps.isEmpty {
                if detail == nil { detail = IslandDetail() }
                detail?.steps = steps
            }
        }
        onActivity?(ActivitySignal(
            sessionId: session,
            turnId: turn,
            state: state,
            sessionTitle: displayTitle,
            agentName: agentDisplayName,
            phaseLabel: phaseLabel,
            summaryText: summaryText,
            pendingActionTitle: pendingActionTitle,
            pendingRequestId: pendingRequestId,
            detail: detail,
            pendingAllowOptionId: allowOnce,
            pendingDenyOptionId: pendingDenyOptionId,
            connectionId: connectionIdValue,
            startedAtMs: turnStartedAtMs,
            forceRefresh: forceRefresh,
            promptSuggestion: state == CodegActivityState.completed ? promptSuggestion : nil,
            newTurn: newTurn,
            agentType: agentType,
            commandDescription: state == CodegActivityState.running && phaseLabel != "正在回复" && phaseLabel != "正在思考" ? activityCommand : nil
        ))
    }

    func previewWorkspace(in model: AppModel) -> String? {
        let sameServer = serverId == model.activeServerId
        return FilePreviewWorkspace.root(sessionPath: folderPath, folderID: folderId, lookup: { id in
            sameServer ? model.folders.first { $0.id == id }?.path : nil
        }, conversationID: conversationId, draft: sameServer ? model.draftFolder?.path : nil)
    }

    func recoverPreviewWorkspace() async throws -> String? {
        guard let id = conversationId, !stopped else { return nil }
        let fid: Int
        if let folderId { fid = folderId }
        else {
            let detail = try await client.getFolderConversation(conversationId: id, tailTurns: 1)
            guard detail.summary.id == id, conversationId == id, !stopped, !Task.isCancelled else { return nil }
            fid = detail.summary.folderId
        }
        let folders = try await client.listAllFolderDetails()
        guard !stopped, !Task.isCancelled, conversationId == id, folderId == nil || folderId == fid,
              let folder = folders.first(where: { $0.id == fid }),
              let path = Self.workingDirectory(folder.path) else { return nil }
        if folderId == nil { folderId = fid }
        if folderPath == nil { folderPath = path }
        return folderPath
    }

    private static func workingDirectory(_ path: String?) -> String? {
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private func readable(_ error: Error) -> String {
        if let api = error as? CodegAPIError { return api.message }
        let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "请求失败" : text
    }

    private func dictionary(_ value: Any?) -> [String: Any]? {
        if let dict = value as? [String: Any] { return dict }
        guard let dict = value as? NSDictionary else { return nil }
        var out: [String: Any] = [:]
        for (key, item) in dict {
            if let key = key as? String { out[key] = item }
        }
        return out
    }

    private func arrayOfDictionaries(_ value: Any?) -> [[String: Any]] {
        let items: [Any]
        if let list = value as? [Any] {
            items = list
        } else if let list = value as? NSArray {
            items = list.map { $0 }
        } else {
            return []
        }
        return items.compactMap { dictionary($0) }
    }

    private func intValue(_ value: Any?) -> Int? {
        if value is NSNull { return nil }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            return number.intValue
        }
        if let number = value as? Int { return number }
        return nil
    }
}

#if DEBUG && targetEnvironment(simulator)
extension ChatSession {
    static func fixture(long: Bool) -> ChatSession {
        let client = CodegClient(baseURL: "https://example.invalid", token: "")
        let chat = ChatSession(client: client, serverId: UUID(), agentType: "grok", agentDisplayName: "Grok",
                               conversation: nil, folder: nil)
        chat.conversationId = long ? 270 : 110
        if ProcessInfo.processInfo.arguments.contains("-testSideAnswer") {
            let body = String(repeating: "- 长文本与 `inline_code` 混排，检查列表换行和完整阅读。\n", count: 18)
            chat.grokInteractions = [GrokInteractionResult(id: "answer", kind: "btw", status: "completed",
                text: body + "\nANSWER_END")]
        }
        chat.isLoadingHistory = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            var blocks = [[String: String]]()
            if long {
                for i in 0..<81 {
                    blocks.append(["type": "tool_use", "toolName": "Bash", "toolUseId": "t\(i)", "inputPreview": "{}"])
                    blocks.append(["type": "tool_result", "toolUseId": "t\(i)", "outputPreview": String(repeating: "x", count: 2600)])
                }
                blocks.append(["type": "text", "text": String(repeating: "A long paragraph of content.\n\n", count: 46) + "| Test | Status |\n|---|---|\n| layout | ready |\n\nTAILVISIBLE"])
            } else { blocks.append(["type": "text", "text": "SHORTVISIBLE"]) }
            let rows: [[String: Any]] = [
                ["id": "u", "role": "user", "blocks": [["type": "text", "text": "Question"]]],
                ["id": "a", "role": "assistant", "blocks": blocks]
            ]
            chat.historyOffset = long ? 297 : 0
            let data = try JSONSerialization.data(withJSONObject: rows)
            chat.turns = try CodegJSON.decode([MessageTurn].self, from: data)
            chat.isLoadingHistory = false
        }
        return chat
    }
}
#endif
