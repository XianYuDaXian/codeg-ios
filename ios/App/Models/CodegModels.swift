import Foundation

enum CodegJSON {
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    /// Upload results are camelCase (`mimeType`), so this decoder does not convert keys.
    static let plainDecoder: JSONDecoder = JSONDecoder()

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder.decode(type, from: data)
    }
}

struct FolderDetail: Decodable, Identifiable, Equatable {
    let id: Int
    let name: String
    let path: String
    let alias: String?
    let kind: String?
    let defaultAgentType: String?
    let gitBranch: String?

    init(
        id: Int,
        name: String,
        path: String,
        alias: String? = nil,
        kind: String? = nil,
        defaultAgentType: String? = nil,
        gitBranch: String? = nil
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.alias = alias
        self.kind = kind
        self.defaultAgentType = defaultAgentType
        self.gitBranch = gitBranch
    }
}

struct ConversationBackgroundWorkItem: Decodable, Equatable {
    let kind: String?
    let title: String?
    let id: String?

    private enum CodingKeys: String, CodingKey {
        case kind, title, id
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try? c.decodeIfPresent(String.self, forKey: .kind)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        id = try? c.decodeIfPresent(String.self, forKey: .id)
    }
}

struct DbConversationSummary: Decodable, Identifiable, Equatable {
    let id: Int
    let folderId: Int
    let title: String?
    let agentType: String
    var status: String?
    let kind: String?
    let model: String?
    let gitBranch: String?
    let externalId: String?
    let messageCount: Int
    let createdAt: String?
    var updatedAt: String?
    let pinnedAt: String?
    let source: String?
    let parentId: Int?
    let parentToolUseId: String?
    let searchSnippet: String?
    /// 最新回合结束时间戳（毫秒），与 `readThroughAt` 共同决定未读状态。
    var turnEndedAt: Int64?
    /// 已读水位时间戳（毫秒）。
    var readThroughAt: Int64?
    /// 服务异常中断时刻，非空时表示上一轮被中途截断。
    let cutOffAt: String?
    /// 标记已取消会话的上一回合因错误失败。
    let turnFailed: Bool
    /// 当前仍在后台运行的子代理或工作流记录。
    let backgroundWork: [ConversationBackgroundWorkItem]
    /// 当前会话绑定的智能体实例标识。
    let agentInstance: String?
    /// 会话关联的标签 ID 列表。
    let tagIds: [Int]
    /// 委托子会话对应的个人助手标识。
    let botUid: String?

    /// 与服务端 `is_unread` 规则一致：存在未读的已完成回合。
    var isUnread: Bool {
        guard let ended = turnEndedAt else { return false }
        guard let read = readThroughAt else { return true }
        return read < ended
    }

    /// 标记会话虽结束主回复但仍在等待后台子代理或工作流完成。
    var waitsForBackgroundWork: Bool {
        status == "pending_review" && cutOffAt == nil && !backgroundWork.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case id, folderId, title, agentType, status, kind, model, gitBranch
        case externalId, messageCount, createdAt, updatedAt, pinnedAt, source, parentId, parentToolUseId, searchSnippet
        case turnEndedAt, readThroughAt, cutOffAt, turnFailed, backgroundWork, agentInstance, tagIds, botUid
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        folderId = try container.decode(Int.self, forKey: .folderId)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        agentType = try container.decode(String.self, forKey: .agentType)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        kind = try container.decodeIfPresent(String.self, forKey: .kind)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        gitBranch = try container.decodeIfPresent(String.self, forKey: .gitBranch)
        externalId = try container.decodeIfPresent(String.self, forKey: .externalId)
        messageCount = try container.decodeIfPresent(Int.self, forKey: .messageCount) ?? 0
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        pinnedAt = try container.decodeIfPresent(String.self, forKey: .pinnedAt)
        source = try container.decodeIfPresent(String.self, forKey: .source)
        parentId = try container.decodeIfPresent(Int.self, forKey: .parentId)
        parentToolUseId = try container.decodeIfPresent(String.self, forKey: .parentToolUseId)
        searchSnippet = try container.decodeIfPresent(String.self, forKey: .searchSnippet)
        turnEndedAt = try? container.decodeIfPresent(Int64.self, forKey: .turnEndedAt)
        readThroughAt = try? container.decodeIfPresent(Int64.self, forKey: .readThroughAt)
        cutOffAt = try? container.decodeIfPresent(String.self, forKey: .cutOffAt)
        turnFailed = (try? container.decodeIfPresent(Bool.self, forKey: .turnFailed)) ?? false
        backgroundWork = (try? container.decodeIfPresent([ConversationBackgroundWorkItem].self, forKey: .backgroundWork)) ?? []
        agentInstance = try? container.decodeIfPresent(String.self, forKey: .agentInstance)
        tagIds = (try? container.decodeIfPresent([Int].self, forKey: .tagIds)) ?? []
        botUid = try? container.decodeIfPresent(String.self, forKey: .botUid)
    }
}

struct DbConversationDetail: Decodable {
    let summary: DbConversationSummary
    let turns: [MessageTurn]
    /// 与 `turns` 一一对应的智能体类型列表（仅跨智能体切换的会话非空）。
    let turnAgents: [String]
    /// Window metadata: present when the request asked for `tailTurns`.
    let turnsOffset: Int?
    let turnsTotal: Int?
    let userTurnsBeforeOffset: Int?
    let prefixHash: String?
    let inFlightUserTurnId: String?

    private enum CodingKeys: String, CodingKey {
        case summary, turns, turnAgents, turnsOffset, turnsTotal, userTurnsBeforeOffset, prefixHash, inFlightUserTurnId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        summary = try container.decode(DbConversationSummary.self, forKey: .summary)
        turns = try container.decodeIfPresent([MessageTurn].self, forKey: .turns) ?? []
        turnAgents = (try? container.decodeIfPresent([String].self, forKey: .turnAgents)) ?? []
        prefixHash = try container.decodeIfPresent(String.self, forKey: .prefixHash)
        inFlightUserTurnId = try container.decodeIfPresent(String.self, forKey: .inFlightUserTurnId)
        turnsOffset = try container.decodeIfPresent(Int.self, forKey: .turnsOffset)
        turnsTotal = try container.decodeIfPresent(Int.self, forKey: .turnsTotal)
        userTurnsBeforeOffset = try container.decodeIfPresent(Int.self, forKey: .userTurnsBeforeOffset)
    }
}

struct ConversationOutlineResponse: Decodable {
    let turns: [MessageTurn]
    let turnsTotal: Int
    let prefixHash: String
}

struct TurnUsage: Decodable, Equatable {
    let inputTokens: Int
    let outputTokens: Int
    let cacheCreationInputTokens: Int
    let cacheReadInputTokens: Int

    init(
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheCreationInputTokens: Int = 0,
        cacheReadInputTokens: Int = 0
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheCreationInputTokens = cacheCreationInputTokens
        self.cacheReadInputTokens = cacheReadInputTokens
    }

    private enum CodingKeys: String, CodingKey {
        case inputTokens, outputTokens, cacheCreationInputTokens, cacheReadInputTokens
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        inputTokens = (try? c.decode(Int.self, forKey: .inputTokens)) ?? 0
        outputTokens = (try? c.decode(Int.self, forKey: .outputTokens)) ?? 0
        cacheCreationInputTokens = (try? c.decode(Int.self, forKey: .cacheCreationInputTokens)) ?? 0
        cacheReadInputTokens = (try? c.decode(Int.self, forKey: .cacheReadInputTokens)) ?? 0
    }

    var hasCounts: Bool {
        inputTokens + outputTokens + cacheCreationInputTokens + cacheReadInputTokens > 0
    }

    func adding(_ other: TurnUsage) -> TurnUsage {
        TurnUsage(
            inputTokens: inputTokens + other.inputTokens,
            outputTokens: outputTokens + other.outputTokens,
            cacheCreationInputTokens: cacheCreationInputTokens + other.cacheCreationInputTokens,
            cacheReadInputTokens: cacheReadInputTokens + other.cacheReadInputTokens
        )
    }
}

struct MessageTurn: Decodable, Identifiable, Equatable {
    let id: String
    let role: String
    let blocks: [ContentBlock]
    let timestamp: String?
    let model: String?
    let durationMs: Int?
    let completedAt: String?
    let sourceTurnId: String?
    let usage: TurnUsage?
    let keysmithSpans: [[KsRewriteSpan]]?

    init(
        id: String,
        role: String,
        blocks: [ContentBlock],
        timestamp: String? = nil,
        model: String? = nil,
        durationMs: Int? = nil,
        completedAt: String? = nil,
        sourceTurnId: String? = nil,
        usage: TurnUsage? = nil,
        keysmithSpans: [[KsRewriteSpan]]? = nil
    ) {
        self.id = id
        self.role = role
        self.blocks = blocks
        self.timestamp = timestamp
        self.model = model
        self.durationMs = durationMs
        self.completedAt = completedAt
        self.sourceTurnId = sourceTurnId
        self.usage = usage
        self.keysmithSpans = keysmithSpans
    }

    var actionTurnId: String {
        if let s = sourceTurnId, !s.isEmpty { return s }
        return id
    }

    private enum CodingKeys: String, CodingKey {
        case id, role, blocks, timestamp, model, durationMs, completedAt, sourceTurnId, usage, keysmithSpans
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        role = try container.decodeIfPresent(String.self, forKey: .role) ?? "assistant"
        blocks = try container.decodeIfPresent([ContentBlock].self, forKey: .blocks) ?? []
        timestamp = try container.decodeIfPresent(String.self, forKey: .timestamp)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        durationMs = try container.decodeIfPresent(Int.self, forKey: .durationMs)
        completedAt = try container.decodeIfPresent(String.self, forKey: .completedAt)
        sourceTurnId = try container.decodeIfPresent(String.self, forKey: .sourceTurnId)
        usage = try container.decodeIfPresent(TurnUsage.self, forKey: .usage)
        keysmithSpans = try container.decodeIfPresent([[KsRewriteSpan]].self, forKey: .keysmithSpans)
    }
}

struct PlanEntry: Decodable, Equatable {
    let content: String
    let priority: String?
    let status: String?

    private enum CodingKeys: String, CodingKey {
        case content, priority, status
    }

    init(content: String, priority: String? = nil, status: String? = nil) {
        self.content = content
        self.priority = priority
        self.status = status
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
        priority = try container.decodeIfPresent(String.self, forKey: .priority)
        status = try container.decodeIfPresent(String.self, forKey: .status)
    }
}

enum ContentBlock: Equatable, Decodable {
    case text(String)
    case thinking(String)
    case toolUse(id: String?, name: String, inputPreview: String?, status: String?, childSessionId: String? = nil)
    case toolResult(id: String?, outputPreview: String?, isError: Bool, childSessionId: String? = nil)
    case image(data: String?, mimeType: String?, uri: String?)
    case turnError(String)
    case plan([PlanEntry])
    case other(String)

    private enum CodingKeys: String, CodingKey {
        case type
        case text
        case toolUseId
        case toolName
        case meta, agentStats
        case inputPreview
        case status
        case outputPreview
        case isError
        case data
        case mimeType
        case uri
        case message
        case entries
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = (try? container.decodeIfPresent(String.self, forKey: .type)).flatMap { $0 } ?? ""
        switch type {
        case "text":
            self = .text(Self.optional(container, .text) ?? "")
        case "thinking":
            self = .thinking(Self.optional(container, .text) ?? "")
        case "tool_use":
            self = .toolUse(
                id: Self.optional(container, .toolUseId),
                name: (try? container.decode(CompactionMarker.self, forKey: .meta))?.marked == true
                    ? "context_compaction" : (Self.optional(container, .toolName) ?? ""),
                inputPreview: Self.optional(container, .inputPreview),
                status: Self.optional(container, .status),
                childSessionId: (try? container.decode(GrokChildMeta.self, forKey: .meta))?.grokSubagentSession.id
            )
        case "tool_result":
            self = .toolResult(
                id: Self.optional(container, .toolUseId),
                outputPreview: Self.optional(container, .outputPreview),
                isError: Self.optional(container, .isError) ?? false,
                childSessionId: (try? container.decode(GrokChildReference.self, forKey: .agentStats))?.id
            )
        case "image":
            self = .image(
                data: Self.optional(container, .data),
                mimeType: Self.optional(container, .mimeType),
                uri: Self.optional(container, .uri)
            )
        case "turn_error", "error":
            self = .turnError(Self.optional(container, .message) ?? Self.optional(container, .text) ?? "")
        case "system_notice", "notice", "system":
            self = .text(Self.optional(container, .message) ?? Self.optional(container, .text) ?? "")
        case "plan":
            if let entries: [PlanEntry] = Self.optional(container, .entries) {
                self = .plan(entries)
            } else {
                self = .other(type)
            }
        default:
            self = .other(type)
        }
    }

    /// `decodeIfPresent` throws on a present but wrong-typed value; a bad block must not fail the turn.
    private static func optional<T: Decodable, Key: CodingKey>(
        _ container: KeyedDecodingContainer<Key>,
        _ key: Key
    ) -> T? {
        try? container.decode(T.self, forKey: key)
    }
}

struct AcpAgentInfo: Decodable, Equatable, Identifiable {
    let agentType: String
    let name: String
    let description: String?
    let available: Bool
    let enabled: Bool
    let sortOrder: Int
    var id: String { agentType }

    private enum CodingKeys: String, CodingKey {
        case agentType, name, description, available, enabled, sortOrder
    }

    init(
        agentType: String,
        name: String,
        description: String? = nil,
        available: Bool = true,
        enabled: Bool = true,
        sortOrder: Int = 0
    ) {
        self.agentType = agentType
        self.name = name
        self.description = description
        self.available = available
        self.enabled = enabled
        self.sortOrder = sortOrder
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agentType = try container.decodeIfPresent(String.self, forKey: .agentType) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? agentType
        description = try container.decodeIfPresent(String.self, forKey: .description)
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? false
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        sortOrder = try container.decodeIfPresent(Int.self, forKey: .sortOrder) ?? 0
    }
}

struct CreateChatConversationResult: Decodable {
    let conversationId: Int
    let folderId: Int
    let folder: FolderDetail
}

struct CodegAttachmentResult: Decodable, Equatable {
    let path: String
    let name: String
    let size: Int
    let mimeType: String?
}

struct PromptAttachment: Identifiable, Equatable {
    let id: UUID
    let name: String
    let mimeType: String?
    let path: String
    let isImage: Bool
    var previewData: Data?

    init(
        id: UUID = UUID(),
        name: String,
        mimeType: String?,
        path: String,
        isImage: Bool,
        previewData: Data? = nil
    ) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.path = path
        self.isImage = isImage
        self.previewData = previewData
    }
}

enum PromptBlocks {
    /// Port of `buildFileUri`: `\` → `/`, RFC 3986-encode each component, then `file://` or `file:///`.
    static func fileURI(_ path: String) -> String {
        var normalized = path.replacingOccurrences(of: "\\", with: "/")
        if normalized.lowercased().hasPrefix("//?/unc/") {
            normalized = "//" + normalized.dropFirst(8)
        } else if normalized.hasPrefix("//?/"), normalized.dropFirst(4).dropFirst().hasPrefix(":/") {
            normalized = String(normalized.dropFirst(4))
        }
        if normalized.hasPrefix("//") {
            let encoded = encodePath(String(normalized.dropFirst(2)))
            return "file://\(encoded)"
        }
        let encoded = encodePath(normalized)
        if normalized.hasPrefix("/") {
            return "file://\(encoded)"
        }
        return "file:///\(encoded)"
    }

    // Match the Web composer: file references are inline prose, images travel separately.
    static func message(text: String, attachments: [PromptAttachment]) -> String {
        let links = attachments.filter { !$0.isImage }.map {
            MentionMarkdown.referenceLink(label: $0.name, uri: fileURI($0.path), prefixAt: false)
        }
        return (links + [text]).filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func images(_ attachments: [PromptAttachment]) -> [[String: Any]] {
        attachments.filter(\.isImage).map {
            ["type": "image", "data": "", "mime_type": $0.mimeType ?? "", "uri": fileURI($0.path)]
        }
    }

    static func blocks(text: String, attachments: [PromptAttachment]) -> [[String: Any]] {
        let body = message(text: text, attachments: attachments)
        var blocks = images(attachments)
        if !body.isEmpty { blocks.insert(["type": "text", "text": body], at: 0) }
        return blocks
    }

    private static func encodePath(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).map { segment in
            percentEncode(String(segment))
        }.joined(separator: "/")
    }

    private static func percentEncode(_ value: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

struct PromptPermissionOption: Decodable, Equatable {
    let optionId: String
    let name: String
    let kind: String

    private enum CodingKeys: String, CodingKey {
        case optionId, name, kind
    }

    init(optionId: String, name: String, kind: String) {
        self.optionId = optionId
        self.name = name
        self.kind = kind
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        optionId = try container.decodeIfPresent(String.self, forKey: .optionId) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? ""
    }
}

struct PendingPermission: Equatable {
    let requestId: String
    let toolCallTitle: String?
    let options: [PromptPermissionOption]
    let queued: Int?
}

struct QuestionOption: Decodable, Equatable {
    let label: String
    let description: String?

    private enum CodingKeys: String, CodingKey {
        case label, description
    }

    init(label: String, description: String? = nil) {
        self.label = label
        self.description = description
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        description = try container.decodeIfPresent(String.self, forKey: .description)
    }
}

struct QuestionSpec: Decodable, Equatable {
    let id: String
    let question: String
    let header: String?
    let multiSelect: Bool
    let options: [QuestionOption]
    let isSecret: Bool?

    private enum CodingKeys: String, CodingKey {
        case id, question, header, multiSelect, options, isSecret
    }

    init(
        id: String,
        question: String,
        header: String?,
        multiSelect: Bool,
        options: [QuestionOption],
        isSecret: Bool?
    ) {
        self.id = id
        self.question = question
        self.header = header
        self.multiSelect = multiSelect
        self.options = options
        self.isSecret = isSecret
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        question = try container.decodeIfPresent(String.self, forKey: .question) ?? ""
        header = try container.decodeIfPresent(String.self, forKey: .header)
        multiSelect = try container.decodeIfPresent(Bool.self, forKey: .multiSelect) ?? false
        options = try container.decodeIfPresent([QuestionOption].self, forKey: .options) ?? []
        isSecret = try container.decodeIfPresent(Bool.self, forKey: .isSecret)
    }
}

struct PendingQuestion: Equatable {
    let questionId: String
    let questions: [QuestionSpec]
}

struct PendingPlanApproval: Equatable {
    let approvalId: String
    let toolCallId: String?
    let planMarkdown: String
}

struct ToolCallInfo: Identifiable, Equatable {
    let id: String
    var title: String
    var kind: String
    var status: String
    var content: String?
    var rawInput: String?
    var rawOutput: String?
    var childSessionId: String?
    var isError: Bool

    init(
        id: String,
        title: String = "",
        kind: String = "",
        status: String = "",
        content: String? = nil,
        rawInput: String? = nil,
        rawOutput: String? = nil,
        isError: Bool = false,
        childSessionId: String? = nil
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.status = status
        self.content = content
        self.rawInput = rawInput
        self.rawOutput = rawOutput
        self.childSessionId = childSessionId
        self.isError = isError
    }
}

struct LiveBlock: Identifiable, Equatable {
    enum Kind: Equatable {
        case steering(LiveFeedbackBubble)
        case text(String)
        case thinking(String)
        case toolCall(ToolCallInfo)
        case plan([PlanEntry])
    }

    let id: String
    var kind: Kind
}

enum PendingUserBlock: Equatable {
    case text(String)
    case image(data: String, mimeType: String)
}

struct PendingUserMessage: Equatable {
    let messageId: String
    let blocks: [PendingUserBlock]

    func isInterjection(promptId: String?, hasLiveOutput: Bool, isPrompting: Bool) -> Bool {
        guard !messageId.isEmpty, messageId != promptId else { return false }
        return hasLiveOutput || (isPrompting && promptId != nil)
    }
}

struct LiveSnapshotState: Equatable {
    let conversationId: Int?
    let folderId: Int?
    let status: String?
    let liveBlocks: [LiveBlock]
    let liveStartedAtMs: Int64?
    let pendingPermission: PendingPermission?
    let pendingQuestion: PendingQuestion?
    let pendingPlanApproval: PendingPlanApproval?
    let pendingUserMessage: PendingUserMessage?
    let eventSeq: Int
    let modes: SessionModeStateInfo?
    let configOptions: [SessionConfigOptionInfo]
    let asyncTasks: [AsyncTaskRecord]
    let availableCommands: [AvailableCommandInfo]
    let supportsFork: Bool
    let supportsRewind: Bool
    let nativeSideAvailable: Bool
    let grokInteractions: [GrokInteractionResult]
    let grokUnavailableInteractions: [String]
}

struct ForkResult: Decodable, Equatable {
    let forkedSessionId: String
    let originalSessionId: String
    let siblingConversationId: Int
}

struct GrokRewindResult: Decodable, Equatable {
    let success: Bool
    let pointFingerprint: String
    let promptText: String?
    let revertedFiles: [String]
    let cleanFiles: [String]
    let conflicts: [String]
    let error: String?

    private enum CodingKeys: String, CodingKey {
        case success, pointFingerprint, promptText, revertedFiles, cleanFiles, conflicts, error
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        success = (try? c.decode(Bool.self, forKey: .success)) ?? false
        pointFingerprint = (try? c.decode(String.self, forKey: .pointFingerprint)) ?? ""
        promptText = try? c.decode(String.self, forKey: .promptText)
        revertedFiles = (try? c.decode([String].self, forKey: .revertedFiles)) ?? []
        cleanFiles = (try? c.decode([String].self, forKey: .cleanFiles)) ?? []
        conflicts = (try? c.decode([String].self, forKey: .conflicts)) ?? []
        error = try? c.decode(String.self, forKey: .error)
    }
}

// MARK: - v0.61 全局全文搜索、停止处理与任务日志追尾模型

/// 全局搜索单条最佳命中摘录，摘录中以 `\u{2}` 与 `\u{3}` 标注高亮片段。
struct ConversationSearchMatch: Decodable, Equatable {
    let matchId: Int64
    let role: String
    let excerpt: String
    let at: String?
}

/// 全局全文搜索的单个会话命中结果。
struct ConversationSearchHit: Decodable, Identifiable, Equatable {
    let conversation: DbConversationSummary
    let titleMatched: Bool
    let best: ConversationSearchMatch?
    let matches: Int

    var id: Int { conversation.id }
}

/// 服务端全文检索索引状态。
struct ConversationSearchStatus: Decodable, Equatable {
    let enabled: Bool
    let building: Bool
    let done: Int
    let total: Int

    init(enabled: Bool = true, building: Bool = false, done: Int = 0, total: Int = 0) {
        self.enabled = enabled
        self.building = building
        self.done = done
        self.total = total
    }
}

/// `conversation_search` 接口响应体。
struct ConversationSearchResults: Decodable, Equatable {
    let hits: [ConversationSearchHit]
    let more: Bool
    let status: ConversationSearchStatus
}

/// 命中消息在会话记录中的定位坐标。
struct ConversationPlace: Decodable, Equatable {
    let turnIndex: Int
    let itemId: String
}

/// `conversation_find` 会话内全文查找单条命中。
struct ConversationFindMatch: Decodable, Identifiable, Equatable {
    let place: ConversationPlace
    let role: String
    let count: Int

    var id: String { "\(place.turnIndex):\(place.itemId)" }
}

/// 已停止会话可切换的候选智能体源。
struct ConversationStopOffer: Decodable, Identifiable, Equatable {
    let instance: String
    let model: String?

    var id: String { "\(instance):\(model ?? "")" }

    private enum CodingKeys: String, CodingKey {
        case instance, model
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        instance = (try? c.decode(String.self, forKey: .instance)) ?? ""
        model = try? c.decodeIfPresent(String.self, forKey: .model)
    }
}

/// 已停止会话的失败摘要信息。
struct ConversationStopFailure: Decodable, Equatable {
    let summary: String?
    let detail: String?
    let message: String?

    var displayMessage: String? {
        for candidate in [summary, message, detail] {
            if let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
        }
        return nil
    }
}

/// v0.61 会话因配额、限流或异常停止时的状态卡片数据。
struct ConversationStopInfo: Decodable, Equatable {
    let conversationId: Int
    let attemptId: String
    let instance: String
    let reason: String
    let until: String?
    let phase: String
    let failure: ConversationStopFailure?
    let error: String?
    let offers: [ConversationStopOffer]
    let runningTasks: [String]

    private enum CodingKeys: String, CodingKey {
        case conversationId, attemptId, instance, reason, until, phase, failure, error, offers, runningTasks
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        conversationId = (try? c.decode(Int.self, forKey: .conversationId)) ?? 0
        attemptId = (try? c.decode(String.self, forKey: .attemptId)) ?? ""
        instance = (try? c.decode(String.self, forKey: .instance)) ?? ""
        reason = (try? c.decode(String.self, forKey: .reason)) ?? "other"
        until = try? c.decodeIfPresent(String.self, forKey: .until)
        phase = (try? c.decode(String.self, forKey: .phase)) ?? "asking"
        failure = try? c.decodeIfPresent(ConversationStopFailure.self, forKey: .failure)
        error = try? c.decodeIfPresent(String.self, forKey: .error)
        offers = (try? c.decodeIfPresent([ConversationStopOffer].self, forKey: .offers)) ?? []
        runningTasks = (try? c.decodeIfPresent([String].self, forKey: .runningTasks)) ?? []
    }
}

/// `acp_read_task_output` 尾部日志分片响应。
struct TaskOutputChunk: Decodable, Equatable {
    let text: String
    let offset: UInt64
    let size: UInt64
    let running: Bool
    let path: String?
}

/// v0.61 编辑消息回溯参数，随 `acp_send_prompt` 原子提交。
struct RewindTargetPayload {
    let itemId: String
    let text: String
    let restoreFiles: Bool

    var jsonObject: [String: Any] {
        [
            "itemId": itemId,
            "text": text,
            "restoreFiles": restoreFiles,
        ]
    }
}

/// Grok 原生三模式回溯（`acp_rewind`）的预览与执行结果。
struct GrokRewindResult: Decodable, Equatable {
    let success: Bool
    let revertedFiles: [String]
    let cleanFiles: [String]
    let conflicts: [String]
    let promptText: String?
    let error: String?
    let pointFingerprint: String?

    private enum CodingKeys: String, CodingKey {
        case success
        case revertedFiles
        case reverted_files
        case cleanFiles
        case clean_files
        case conflicts
        case promptText
        case prompt_text
        case error
        case pointFingerprint
        case point_fingerprint
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        success = (try? c.decode(Bool.self, forKey: .success)) ?? false
        revertedFiles = (try? c.decode([String].self, forKey: .revertedFiles))
            ?? (try? c.decode([String].self, forKey: .reverted_files))
            ?? []
        cleanFiles = (try? c.decode([String].self, forKey: .cleanFiles))
            ?? (try? c.decode([String].self, forKey: .clean_files))
            ?? []
        conflicts = (try? c.decode([String].self, forKey: .conflicts)) ?? []
        promptText = (try? c.decodeIfPresent(String.self, forKey: .promptText))
            ?? (try? c.decodeIfPresent(String.self, forKey: .prompt_text))
        error = try? c.decodeIfPresent(String.self, forKey: .error)
        pointFingerprint = (try? c.decodeIfPresent(String.self, forKey: .pointFingerprint))
            ?? (try? c.decodeIfPresent(String.self, forKey: .point_fingerprint))
    }
}

// MARK: - Background Async Tasks & Subagents

struct AsyncTaskRecord: Identifiable, Equatable {
    var revision: Int? = nil
    let taskId: String
    var name: String
    var taskType: String
    var description: String
    var state: String // running, completed, failed, stopped
    var summary: String?
    var lastToolName: String?
    var outputFilePath: String?
    var toolCallId: String?
    var phase: String?
    var currentAgent: String?
    var exitCode: Int?
    var outputTail: String?
    var canStop: Bool
    var childSessionId: String?

    var id: String { taskId }

    var isRunning: Bool {
        state == "running" || state == "in_progress" || state == "pending"
    }

    var typeBadge: String {
        switch taskType.lowercased() {
        case "shell": return "终端"
        case "workflow": return "工作流"
        case "monitor": return "监控"
        default: return "后台任务"
        }
    }
}

struct AsyncTaskDeltaPayload: Equatable {
    var revision: Int? = nil
    let taskId: String
    let spawned: Bool
    let name: String?
    let taskType: String?
    let description: String?
    let canStop: Bool?
    let state: String?
    let summary: String?
    let lastToolName: String?
    let outputFilePath: String?
    let toolCallId: String?
    let phase: String?
    let currentAgent: String?
    let exitCode: Int?
    let outputTail: String?
    let childSessionId: String?
}

struct SubagentItem: Identifiable, Equatable {
    enum Source: Equatable {
        case inlineTool(toolCallId: String)
        case childConversation(conversationId: Int)
        case nativeSession(String)
    }

    let id: String
    let source: Source
    var title: String
    var agentName: String
    var prompt: String?
    var status: String // running, completed, failed
    var thinkingText: String
    var outputText: String
    var toolCalls: [ToolCallInfo]
    var childConversationId: Int?
    var childSessionId: String? = nil
    var stopTaskId: String? = nil
    var parentToolUseId: String? = nil
    var activityDate: Date? = nil

    var isRunning: Bool {
        status == "running" || status == "in_progress" || status == "pending" || status == "queued"
    }
}

struct FilePreviewContent: Decodable, Equatable {
    let path: String
    let content: String
}

struct GitStatusEntry: Decodable, Equatable, Identifiable {
    let status: String
    let file: String
    var id: String { "\(status)|\(file)" }

    var shortBadge: String {
        let trimmed = status.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("?") { return "?" }
        if let first = trimmed.first { return String(first).uppercased() }
        return "M"
    }
}

struct GitLogEntry: Decodable, Equatable, Identifiable {
    let hash: String
    let fullHash: String
    let author: String
    let date: String
    let message: String
    var id: String { fullHash.isEmpty ? hash : fullHash }

    private enum CodingKeys: String, CodingKey {
        case hash, fullHash = "full_hash", author, date, message
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hash = try c.decodeIfPresent(String.self, forKey: .hash) ?? ""
        fullHash = try c.decodeIfPresent(String.self, forKey: .fullHash) ?? hash
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        date = try c.decodeIfPresent(String.self, forKey: .date) ?? ""
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
    }
}

struct GitLogResult: Decodable, Equatable {
    let entries: [GitLogEntry]
    let hasMore: Bool

    private enum CodingKeys: String, CodingKey {
        case entries, hasMore = "has_more"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decodeIfPresent([GitLogEntry].self, forKey: .entries) ?? []
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
    }
}

struct GitCommitResult: Decodable, Equatable {
    let committedFiles: Int

    private enum CodingKeys: String, CodingKey {
        case committedFiles = "committed_files"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        committedFiles = try c.decodeIfPresent(Int.self, forKey: .committedFiles) ?? 0
    }
}

// MARK: - Agent Options (Models, Thinking Effort, Modes, Commands)

struct SessionModeInfo: Decodable, Equatable, Identifiable {
    let id: String
    let name: String
    let description: String?
}

struct SessionModeStateInfo: Decodable, Equatable {
    let currentModeId: String
    let availableModes: [SessionModeInfo]

    private enum CodingKeys: String, CodingKey {
        case currentModeId, availableModes
    }

    init(currentModeId: String, availableModes: [SessionModeInfo]) {
        self.currentModeId = currentModeId
        self.availableModes = availableModes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        currentModeId = try c.decodeIfPresent(String.self, forKey: .currentModeId) ?? ""
        availableModes = try c.decodeIfPresent([SessionModeInfo].self, forKey: .availableModes) ?? []
    }
}

struct SessionConfigSelectOptionInfo: Decodable, Equatable, Identifiable {
    let value: String
    let name: String
    let description: String?
    var id: String { value }
}

struct SessionConfigSelectGroupInfo: Decodable, Equatable, Identifiable {
    let group: String
    let name: String
    let options: [SessionConfigSelectOptionInfo]
    var id: String { group }
}

struct SessionConfigSelectInfo: Decodable, Equatable {
    let currentValue: String
    let options: [SessionConfigSelectOptionInfo]
    let groups: [SessionConfigSelectGroupInfo]

    var allOptions: [SessionConfigSelectOptionInfo] {
        if !options.isEmpty { return options }
        return groups.flatMap(\.options)
    }

    private enum CodingKeys: String, CodingKey {
        case currentValue, options, groups
    }

    init(currentValue: String, options: [SessionConfigSelectOptionInfo], groups: [SessionConfigSelectGroupInfo] = []) {
        self.currentValue = currentValue
        self.options = options
        self.groups = groups
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        currentValue = try c.decodeIfPresent(String.self, forKey: .currentValue) ?? ""
        options = try c.decodeIfPresent([SessionConfigSelectOptionInfo].self, forKey: .options) ?? []
        groups = try c.decodeIfPresent([SessionConfigSelectGroupInfo].self, forKey: .groups) ?? []
    }
}

struct SessionConfigBooleanInfo: Decodable, Equatable {
    let currentValue: Bool
}

enum SessionConfigKindInfo: Decodable, Equatable {
    case select(SessionConfigSelectInfo)
    case boolean(SessionConfigBooleanInfo)

    private enum CodingKeys: String, CodingKey {
        case type, currentValue, options, groups
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decodeIfPresent(String.self, forKey: .type) ?? "select"
        if type == "boolean" {
            let val = try c.decodeIfPresent(Bool.self, forKey: .currentValue) ?? false
            self = .boolean(SessionConfigBooleanInfo(currentValue: val))
        } else {
            let cur = try c.decodeIfPresent(String.self, forKey: .currentValue) ?? ""
            let opts = try c.decodeIfPresent([SessionConfigSelectOptionInfo].self, forKey: .options) ?? []
            let grps = try c.decodeIfPresent([SessionConfigSelectGroupInfo].self, forKey: .groups) ?? []
            self = .select(SessionConfigSelectInfo(currentValue: cur, options: opts, groups: grps))
        }
    }
}

struct SessionConfigOptionInfo: Decodable, Equatable, Identifiable {
    let id: String
    let name: String
    let description: String?
    let category: String?
    let kind: SessionConfigKindInfo
    let recommendedValue: String?

    var isModelOption: Bool {
        let cat = (category ?? "").lowercased()
        let key = id.lowercased()
        return cat == "model" || key == "model"
    }

    var isThinkingOption: Bool {
        let cat = (category ?? "").lowercased()
        let key = id.lowercased()
        return cat == "thought_level" || cat == "reasoning_effort" || cat == "thinking"
            || key.contains("think") || key.contains("reason") || key.contains("effort")
    }

    var currentDisplayLabel: String {
        switch kind {
        case .select(let info):
            return info.allOptions.first(where: { $0.value == info.currentValue })?.name ?? info.currentValue
        case .boolean(let info):
            return info.currentValue ? "开启" : "关闭"
        }
    }
}

struct AvailableCommandInfo: Decodable, Equatable, Identifiable {
    let name: String
    let description: String
    let inputHint: String?
    let skill: Bool
    let skillPath: String?
    var id: String { name }

    private enum CodingKeys: String, CodingKey {
        case name, description, inputHint, skill, skillPath
    }

    init(
        name: String,
        description: String,
        inputHint: String? = nil,
        skill: Bool = false,
        skillPath: String? = nil
    ) {
        self.name = name
        self.description = description
        self.inputHint = inputHint
        self.skill = skill
        self.skillPath = skillPath
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        inputHint = try c.decodeIfPresent(String.self, forKey: .inputHint)
        skill = try c.decodeIfPresent(Bool.self, forKey: .skill) ?? false
        skillPath = try c.decodeIfPresent(String.self, forKey: .skillPath)
    }
}

struct AgentOptionsSnapshot: Decodable, Equatable {
    let modes: SessionModeStateInfo?
    let configOptions: [SessionConfigOptionInfo]
    let availableCommands: [AvailableCommandInfo]

    private enum CodingKeys: String, CodingKey {
        case modes, configOptions, availableCommands
    }

    init(modes: SessionModeStateInfo? = nil, configOptions: [SessionConfigOptionInfo] = [], availableCommands: [AvailableCommandInfo] = []) {
        self.modes = modes
        self.configOptions = configOptions
        self.availableCommands = availableCommands
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        modes = try c.decodeIfPresent(SessionModeStateInfo.self, forKey: .modes)
        configOptions = try c.decodeIfPresent([SessionConfigOptionInfo].self, forKey: .configOptions) ?? []
        availableCommands = try c.decodeIfPresent([AvailableCommandInfo].self, forKey: .availableCommands) ?? []
    }
}

// MARK: - Keysmith (KS) Session Switches

struct KeysmithSessionStatus: Decodable, Equatable {
    let inject: Bool
    let rewrite: Bool
}

// MARK: - Workspace Directories & Files

struct DirectoryEntry: Decodable, Equatable, Identifiable {
    let name: String
    let path: String
    let hasChildren: Bool
    var id: String { path }

    private enum CodingKeys: String, CodingKey {
        case name, path, hasChildren
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        hasChildren = try c.decodeIfPresent(Bool.self, forKey: .hasChildren) ?? false
    }
}

struct WorkspaceFileEntry: Decodable, Equatable, Identifiable {
    let name: String
    let path: String
    let kind: String
    var id: String { path }

    private enum CodingKeys: String, CodingKey {
        case name, path, kind
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "file"
    }
}

// MARK: - Server Settings Models

struct ServerHealthInfo: Decodable, Equatable {
    let status: String
    let version: String?
}

struct CodegMcpToolGroup: Decodable, Equatable, Identifiable {
    let key: String
    let enabled: Bool
    let requires: String?
    var id: String { key }
}

struct CodegMcpServiceStatus: Decodable, Equatable {
    let state: String
    let listening: Bool
    let toolGroups: [CodegMcpToolGroup]
    let companionCount: Int
    let sessionCount: Int

    private enum CodingKeys: String, CodingKey {
        case state, listening, toolGroups, companionCount, sessionCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? "unknown"
        listening = try c.decodeIfPresent(Bool.self, forKey: .listening) ?? false
        toolGroups = try c.decodeIfPresent([CodegMcpToolGroup].self, forKey: .toolGroups) ?? []
        companionCount = try c.decodeIfPresent(Int.self, forKey: .companionCount) ?? 0
        sessionCount = try c.decodeIfPresent(Int.self, forKey: .sessionCount) ?? 0
    }
}

struct ModelProviderInfo: Decodable, Equatable, Identifiable {
    let id: Int
    let name: String
    let apiUrl: String
    let apiKeyMasked: String
    let agentType: String
    let model: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, apiUrl, apiKeyMasked, agentType, model
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        apiUrl = try c.decodeIfPresent(String.self, forKey: .apiUrl) ?? ""
        apiKeyMasked = try c.decodeIfPresent(String.self, forKey: .apiKeyMasked) ?? ""
        agentType = try c.decodeIfPresent(String.self, forKey: .agentType) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model)
    }
}

struct ServerLogRecord: Decodable, Equatable, Identifiable {
    let id: String
    let timestamp: String
    let level: String
    let target: String
    let message: String

    private enum CodingKeys: String, CodingKey {
        case seq, timestamp, ts, level, target, message
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let seq = try c.decodeIfPresent(Int.self, forKey: .seq)
        let ts1 = try c.decodeIfPresent(String.self, forKey: .timestamp)
        let ts2 = try c.decodeIfPresent(String.self, forKey: .ts)
        timestamp = ts1 ?? ts2 ?? ""
        level = try c.decodeIfPresent(String.self, forKey: .level) ?? "INFO"
        target = try c.decodeIfPresent(String.self, forKey: .target) ?? ""
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        id = seq.map(String.init) ?? "\(timestamp)-\(message.prefix(24))"
    }
}

struct ServerIosSettings: Codable, Equatable {
    var barkEnabled: Bool
    var barkUrl: String
    var serverId: String
    var notifyOnRunning: Bool
    var notifyOnWaiting: Bool
    var notifyOnCompleted: Bool
    var notifyOnFailed: Bool
    var ttsEnabled: Bool
    var ttsUrl: String
    var ttsHasApiKey: Bool
    var ttsConfigured: Bool
    var barkConfigured: Bool

    private enum CodingKeys: String, CodingKey {
        case barkEnabled, barkUrl, serverId
        case notifyOnRunning, notifyOnWaiting, notifyOnCompleted, notifyOnFailed
        case ttsEnabled, ttsUrl, ttsHasApiKey, ttsConfigured
        case barkConfigured
    }

    init(
        barkEnabled: Bool,
        barkUrl: String,
        serverId: String,
        notifyOnRunning: Bool,
        notifyOnWaiting: Bool,
        notifyOnCompleted: Bool,
        notifyOnFailed: Bool,
        ttsEnabled: Bool = true,
        ttsUrl: String = "",
        ttsHasApiKey: Bool = false,
        ttsConfigured: Bool = false,
        barkConfigured: Bool = false
    ) {
        self.barkEnabled = barkEnabled
        self.barkUrl = barkUrl
        self.serverId = serverId
        self.notifyOnRunning = notifyOnRunning
        self.notifyOnWaiting = notifyOnWaiting
        self.notifyOnCompleted = notifyOnCompleted
        self.notifyOnFailed = notifyOnFailed
        self.ttsEnabled = ttsEnabled
        self.ttsUrl = ttsUrl
        self.ttsHasApiKey = ttsHasApiKey
        self.ttsConfigured = ttsConfigured
        self.barkConfigured = barkConfigured
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        barkEnabled = try c.decodeIfPresent(Bool.self, forKey: .barkEnabled) ?? true
        barkUrl = try c.decodeIfPresent(String.self, forKey: .barkUrl) ?? ""
        serverId = try c.decodeIfPresent(String.self, forKey: .serverId) ?? ""
        notifyOnRunning = try c.decodeIfPresent(Bool.self, forKey: .notifyOnRunning) ?? false
        notifyOnWaiting = try c.decodeIfPresent(Bool.self, forKey: .notifyOnWaiting) ?? true
        notifyOnCompleted = try c.decodeIfPresent(Bool.self, forKey: .notifyOnCompleted) ?? true
        notifyOnFailed = try c.decodeIfPresent(Bool.self, forKey: .notifyOnFailed) ?? true
        ttsEnabled = try c.decodeIfPresent(Bool.self, forKey: .ttsEnabled) ?? true
        ttsUrl = try c.decodeIfPresent(String.self, forKey: .ttsUrl) ?? ""
        ttsHasApiKey = try c.decodeIfPresent(Bool.self, forKey: .ttsHasApiKey) ?? false
        ttsConfigured = try c.decodeIfPresent(Bool.self, forKey: .ttsConfigured) ?? false
        barkConfigured = try c.decodeIfPresent(Bool.self, forKey: .barkConfigured) ?? false
    }

    static let empty = ServerIosSettings(
        barkEnabled: true,
        barkUrl: "",
        serverId: "",
        notifyOnRunning: false,
        notifyOnWaiting: true,
        notifyOnCompleted: true,
        notifyOnFailed: true
    )
}

// MARK: - Assistants, Tags, Grok Interactions & Keysmith Rules

struct AssistantInfo: Decodable, Equatable, Identifiable {
    let id: Int
    let uid: String
    let name: String
    let description: String
    let agentType: String
    let instructions: String
    let enabled: Bool
    let sortOrder: Int

    private enum CodingKeys: String, CodingKey {
        case id, uid, name, description, agentType, instructions, enabled, sortOrder
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id) ?? 0
        uid = try c.decodeIfPresent(String.self, forKey: .uid) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        agentType = try c.decodeIfPresent(String.self, forKey: .agentType) ?? ""
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder) ?? 0
    }
}

struct ConversationTagInfo: Decodable, Equatable, Identifiable {
    let id: Int
    let name: String
    let color: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, color
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        color = try c.decodeIfPresent(String.self, forKey: .color)
    }
}

struct GrokInteractionResult: Decodable, Equatable, Identifiable {
    static func interjectCommand(text: String, blocks: [[String: Any]]?) -> [String: Any] {
        var command: [String: Any] = ["kind": "interject", "text": text]
        if let blocks, !blocks.isEmpty { command["blocks"] = blocks }
        return command
    }

    var isInterjection: Bool {
        kind == "interject"
    }

    var isAcceptedInterjection: Bool {
        kind == "interject" && ["queued", "submitted", "delivered", "completed"].contains(status)
    }

    let id: String
    let kind: String
    let status: String
    let text: String?
    let reason: String?

    private enum CodingKeys: String, CodingKey {
        case id, kind, status, text, reason
    }

    init(id: String, kind: String, status: String, text: String? = nil, reason: String? = nil) {
        self.id = id
        self.kind = kind
        self.status = status
        self.text = text
        self.reason = reason
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "pending"
        text = try c.decodeIfPresent(String.self, forKey: .text)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
    }
}

struct KsOfficialRule: Decodable, Equatable {
    let packId: String
    let from: String
    let to: String

    private enum CodingKeys: String, CodingKey {
        case packId, from, to
    }

    init(packId: String = "", from: String, to: String) {
        self.packId = packId
        self.from = from
        self.to = to
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        packId = try c.decodeIfPresent(String.self, forKey: .packId) ?? ""
        from = try c.decodeIfPresent(String.self, forKey: .from) ?? ""
        to = try c.decodeIfPresent(String.self, forKey: .to) ?? ""
    }
}

struct KsUserRule: Decodable, Equatable {
    let id: String
    let anchorFrom: String
    let to: String?
    let toSnapshot: String
    let officialTo: String?
    let variants: [String]
    let enabled: Bool

    var effectiveTarget: String {
        if let to, !to.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return to }
        if let officialTo, !officialTo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return officialTo }
        return toSnapshot
    }

    private enum CodingKeys: String, CodingKey {
        case id, anchorFrom, to, toSnapshot, officialTo, variants, enabled
    }

    init(
        id: String = "",
        anchorFrom: String = "",
        to: String? = nil,
        toSnapshot: String = "",
        officialTo: String? = nil,
        variants: [String] = [],
        enabled: Bool = true
    ) {
        self.id = id
        self.anchorFrom = anchorFrom
        self.to = to
        self.toSnapshot = toSnapshot
        self.officialTo = officialTo
        self.variants = variants
        self.enabled = enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        anchorFrom = try c.decodeIfPresent(String.self, forKey: .anchorFrom) ?? ""
        to = try c.decodeIfPresent(String.self, forKey: .to)
        toSnapshot = try c.decodeIfPresent(String.self, forKey: .toSnapshot) ?? ""
        officialTo = try c.decodeIfPresent(String.self, forKey: .officialTo)
        variants = try c.decodeIfPresent([String].self, forKey: .variants) ?? []
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

struct KsRulesResponse: Decodable, Equatable {
    let entries: [KsUserRule]
    let official: [KsOfficialRule]

    private enum CodingKeys: String, CodingKey {
        case entries, official
    }

    init(entries: [KsUserRule] = [], official: [KsOfficialRule] = []) {
        self.entries = entries
        self.official = official
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decodeIfPresent([KsUserRule].self, forKey: .entries) ?? []
        official = try c.decodeIfPresent([KsOfficialRule].self, forKey: .official) ?? []
    }
}

// MARK: - 跨智能体切换与连接跟随模型

extension String {
    /// 从实例标识（如 `codex@work` 或 `grok`）中提取智能体类型前缀。
    var agentTypeFromInstance: String {
        if let at = firstIndex(of: "@") {
            return String(self[..<at])
        }
        return self
    }
}

/// 跨智能体接续时的上下文携带方式。
enum Carried: String, Codable, Equatable {
    case native
    case recent
    case sinceThen = "since_then"

    /// 供配置面板展示的完整中文说明。
    var displaySummary: String {
        switch self {
        case .native:
            return "接续原有会话，保留完整上下文"
        case .recent:
            return "开启新会话并带入近期对话上下文"
        case .sinceThen:
            return "回到此前会话并补齐之后的对话记录"
        }
    }

    /// 供横幅展示的简短中文标签。
    var shortBadge: String {
        switch self {
        case .native: return "完整接续"
        case .recent: return "带入近期上下文"
        case .sinceThen: return "补齐后续记录"
        }
    }
}

/// 会话不可切换智能体的原因。
enum CannotSwitch: String, Decodable, Equatable {
    case subAgent = "sub_agent"
    case assistant
    case other

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = CannotSwitch(rawValue: raw) ?? .other
    }

    var localizedReason: String {
        switch self {
        case .subAgent: return "子智能体会话跟随父会话，不支持单独切换"
        case .assistant: return "固定助手会话已绑定智能体，不支持切换"
        case .other: return "当前会话暂不支持切换智能体"
        }
    }
}

/// 会话上次运行使用的参数快照（保留动态选项原始键名）。
struct ConversationSettings: Decodable, Equatable {
    let mode: String?
    let nextMode: String?
    let options: [String: String]

    private enum CodingKeys: String, CodingKey {
        case mode
        case nextMode = "next_mode"
        case options
    }

    init(mode: String? = nil, nextMode: String? = nil, options: [String: String] = [:]) {
        self.mode = mode
        self.nextMode = nextMode
        self.options = options
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        nextMode = try c.decodeIfPresent(String.self, forKey: .nextMode)
        options = try c.decodeIfPresent([String: String].self, forKey: .options) ?? [:]
    }
}

/// 切换目标智能体时的初始配置（模型之外的权限模式与动态选项）。
struct SwitchStart: Codable, Equatable {
    var mode: String?
    var unlistedOk: Bool
    var options: [String: String]

    private enum CodingKeys: String, CodingKey {
        case mode
        case unlistedOk = "unlisted_ok"
        case options
    }

    init(mode: String? = nil, unlistedOk: Bool = false, options: [String: String] = [:]) {
        self.mode = mode
        self.unlistedOk = unlistedOk
        self.options = options
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        unlistedOk = try c.decodeIfPresent(Bool.self, forKey: .unlistedOk) ?? false
        options = try c.decodeIfPresent([String: String].self, forKey: .options) ?? [:]
    }

    var isEmpty: Bool {
        (mode?.isEmpty ?? true) && !unlistedOk && options.isEmpty
    }

    /// 序列化为后端期望的 snake_case JSON 对象。
    func toJSONDictionary() -> [String: Any] {
        var dict: [String: Any] = [:]
        if let mode, !mode.isEmpty { dict["mode"] = mode }
        if unlistedOk { dict["unlisted_ok"] = true }
        if !options.isEmpty { dict["options"] = options }
        return dict
    }
}

/// 预约在下一条消息生效的目标实例与启动参数。
struct NextPick: Decodable, Equatable {
    let instance: String
    let model: String?
    let start: SwitchStart

    private enum CodingKeys: String, CodingKey {
        case instance, model, start
    }

    init(instance: String, model: String? = nil, start: SwitchStart = SwitchStart()) {
        self.instance = instance
        self.model = model
        self.start = start
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        instance = try c.decode(String.self, forKey: .instance)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        start = try c.decodeIfPresent(SwitchStart.self, forKey: .start) ?? SwitchStart()
    }

    var agentType: String { instance.agentTypeFromInstance }
}

/// 会话当前绑定的来源与待切换状态。
struct ConversationSource: Decodable, Equatable {
    let conversationId: Int
    let instance: String
    let next: NextPick?
    let stays: Bool
    let gone: String?
    let settings: ConversationSettings?
    let unsettled: String?

    private enum CodingKeys: String, CodingKey {
        case conversationId = "conversation_id"
        case instance, next, stays, gone, settings, unsettled
    }

    init(
        conversationId: Int,
        instance: String,
        next: NextPick? = nil,
        stays: Bool = false,
        gone: String? = nil,
        settings: ConversationSettings? = nil,
        unsettled: String? = nil
    ) {
        self.conversationId = conversationId
        self.instance = instance
        self.next = next
        self.stays = stays
        self.gone = gone
        self.settings = settings
        self.unsettled = unsettled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        conversationId = try c.decode(Int.self, forKey: .conversationId)
        instance = try c.decode(String.self, forKey: .instance)
        next = try c.decodeIfPresent(NextPick.self, forKey: .next)
        stays = try c.decodeIfPresent(Bool.self, forKey: .stays) ?? false
        gone = try c.decodeIfPresent(String.self, forKey: .gone)
        settings = try c.decodeIfPresent(ConversationSettings.self, forKey: .settings)
        unsettled = try c.decodeIfPresent(String.self, forKey: .unsettled)
    }

    var agentType: String { instance.agentTypeFromInstance }
}

/// 可用于下一条消息接续的候选智能体信息。
struct AgentOption: Decodable, Equatable, Identifiable {
    let agent: String
    let instance: String?
    let carried: Carried?
    let start: SwitchStart
    let model: String?
    let asksMode: Bool

    var id: String { agent }

    private enum CodingKeys: String, CodingKey {
        case agent, instance, carried, start, model
        case asksMode = "asks_mode"
    }

    init(
        agent: String,
        instance: String? = nil,
        carried: Carried? = nil,
        start: SwitchStart = SwitchStart(),
        model: String? = nil,
        asksMode: Bool = false
    ) {
        self.agent = agent
        self.instance = instance
        self.carried = carried
        self.start = start
        self.model = model
        self.asksMode = asksMode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        agent = try c.decode(String.self, forKey: .agent)
        instance = try c.decodeIfPresent(String.self, forKey: .instance)
        carried = try c.decodeIfPresent(Carried.self, forKey: .carried)
        start = try c.decodeIfPresent(SwitchStart.self, forKey: .start) ?? SwitchStart()
        model = try c.decodeIfPresent(String.self, forKey: .model)
        asksMode = try c.decodeIfPresent(Bool.self, forKey: .asksMode) ?? false
    }
}

/// `agent_switch_options` 接口返回值。
struct AgentSwitchOptions: Decodable, Equatable {
    let refused: CannotSwitch?
    let agents: [AgentOption]

    private enum CodingKeys: String, CodingKey {
        case refused, agents
    }

    init(refused: CannotSwitch? = nil, agents: [AgentOption] = []) {
        self.refused = refused
        self.agents = agents
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        refused = try c.decodeIfPresent(CannotSwitch.self, forKey: .refused)
        agents = try c.decodeIfPresent([AgentOption].self, forKey: .agents) ?? []
    }
}

/// 未决切换撤回后带回的用户原消息。
struct SettledMessage: Decodable, Equatable {
    let id: String
    let text: String
}

/// `agent_switch_settle` 接口返回值。
struct AgentSwitchSettled: Decodable, Equatable {
    let source: ConversationSource
    let message: SettledMessage?
}

/// `acp_find_connection_for_conversation` 在 `follow: true` 时的返回结构。
struct ConversationConnectionInfo: Decodable, Equatable {
    let connectionId: String?
    let eventSeq: Int
    let agentType: String
    let agentInstance: String

    private enum CodingKeys: String, CodingKey {
        case connectionId = "connection_id"
        case eventSeq = "event_seq"
        case agentType = "agent_type"
        case agentInstance = "agent_instance"
    }

    init(connectionId: String?, eventSeq: Int = 0, agentType: String, agentInstance: String) {
        self.connectionId = connectionId
        self.eventSeq = eventSeq
        self.agentType = agentType
        self.agentInstance = agentInstance
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connectionId = try c.decodeIfPresent(String.self, forKey: .connectionId)
        eventSeq = try c.decodeIfPresent(Int.self, forKey: .eventSeq) ?? 0
        agentType = try c.decodeIfPresent(String.self, forKey: .agentType) ?? ""
        agentInstance = try c.decodeIfPresent(String.self, forKey: .agentInstance) ?? agentType
    }
}

/// `acp_connect` 在 `follow: true` 时的返回结构（camelCase）。
struct ConnectedInfo: Decodable, Equatable {
    let connectionId: String
    let started: Bool
    let agentType: String
    let agentInstance: String
}

/// 后端 `source_*` 系列错误的结构化解析结果。
enum SourceErrorInfo: Equatable {
    case sourceGone(instance: String?, because: String)
    case sourceAsk(candidates: [String])
    case noSource(whyType: String)
    case sourceNotSwitched(to: String, message: String, why: String?, mode: String?)
    case sourceBusy(tasks: [String])

    static func parse(code: String?, message: String, params: [String: Any]) -> SourceErrorInfo? {
        switch code {
        case "source_gone":
            return .sourceGone(
                instance: params["instance"] as? String,
                because: (params["because"] as? String) ?? "other"
            )
        case "source_ask":
            return .sourceAsk(candidates: params["candidates"] as? [String] ?? [])
        case "no_source":
            let why = (params["why"] as? [String: Any])?["type"] as? String ?? "other"
            return .noSource(whyType: why)
        case "source_not_switched":
            guard let to = params["to"] as? String, !to.isEmpty else { return nil }
            let detail = (params["message"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? message
            let why = params["why"] as? String
            let mode = params["mode"] as? String
            return .sourceNotSwitched(to: to, message: detail, why: why, mode: mode)
        case "source_busy":
            return .sourceBusy(tasks: params["tasks"] as? [String] ?? [])
        default:
            return nil
        }
    }
}

/// 模型提供方模型配置项（用于修正上下文窗口上限）。
struct ModelProviderModelInfo: Decodable, Equatable {
    let id: String
    let name: String?
    let contextWindow: Int?
}

/// 模型提供方绑定的来源实例。
struct ModelProviderSourceInfo: Decodable, Equatable {
    let instance: String
    let name: String?
}

/// `list_model_providers` 返回的模型提供方摘要。
struct ModelProviderConfig: Decodable, Equatable {
    let id: Int
    let name: String
    let models: [ModelProviderModelInfo]
    let sources: [ModelProviderSourceInfo]
}
