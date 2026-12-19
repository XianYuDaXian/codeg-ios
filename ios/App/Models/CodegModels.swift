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

struct DbConversationSummary: Decodable, Identifiable, Equatable {
    let id: Int
    let folderId: Int
    let title: String?
    let agentType: String
    let status: String?
    let kind: String?
    let model: String?
    let gitBranch: String?
    let externalId: String?
    let messageCount: Int
    let createdAt: String?
    let updatedAt: String?
    let pinnedAt: String?
    let parentId: Int?

    private enum CodingKeys: String, CodingKey {
        case id, folderId, title, agentType, status, kind, model, gitBranch
        case externalId, messageCount, createdAt, updatedAt, pinnedAt, parentId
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
        parentId = try container.decodeIfPresent(Int.self, forKey: .parentId)
    }
}

struct DbConversationDetail: Decodable {
    let summary: DbConversationSummary
    let turns: [MessageTurn]

    private enum CodingKeys: String, CodingKey {
        case summary, turns
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        summary = try container.decode(DbConversationSummary.self, forKey: .summary)
        turns = try container.decodeIfPresent([MessageTurn].self, forKey: .turns) ?? []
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

    private enum CodingKeys: String, CodingKey {
        case id, role, blocks, timestamp, model, durationMs, completedAt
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
    case toolUse(id: String?, name: String, inputPreview: String?, status: String?)
    case toolResult(id: String?, outputPreview: String?, isError: Bool)
    case image(data: String?, mimeType: String?, uri: String?)
    case turnError(String)
    case plan([PlanEntry])
    case other(String)

    private enum CodingKeys: String, CodingKey {
        case type
        case text
        case toolUseId
        case toolName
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
                name: Self.optional(container, .toolName) ?? "",
                inputPreview: Self.optional(container, .inputPreview),
                status: Self.optional(container, .status)
            )
        case "tool_result":
            self = .toolResult(
                id: Self.optional(container, .toolUseId),
                outputPreview: Self.optional(container, .outputPreview),
                isError: Self.optional(container, .isError) ?? false
            )
        case "image":
            self = .image(
                data: Self.optional(container, .data),
                mimeType: Self.optional(container, .mimeType),
                uri: Self.optional(container, .uri)
            )
        case "turn_error":
            self = .turnError(Self.optional(container, .message) ?? "")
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
    var id: String { agentType }

    private enum CodingKeys: String, CodingKey {
        case agentType, name, description, available
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agentType = try container.decodeIfPresent(String.self, forKey: .agentType) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? agentType
        description = try container.decodeIfPresent(String.self, forKey: .description)
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? false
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

    init(id: UUID = UUID(), name: String, mimeType: String?, path: String, isImage: Bool) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.path = path
        self.isImage = isImage
    }
}

enum PromptBlocks {
    /// Port of `buildFileUri`: `\` → `/`, RFC 3986-encode each component, then `file://` or `file:///`.
    static func fileURI(_ path: String) -> String {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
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

    static func blocks(text: String, attachments: [PromptAttachment]) -> [[String: Any]] {
        var result: [[String: Any]] = []
        if !text.isEmpty {
            result.append(["type": "text", "text": text])
        }
        for attachment in attachments {
            let uri = fileURI(attachment.path)
            let mime = attachment.mimeType ?? ""
            if attachment.isImage {
                result.append([
                    "type": "image",
                    "data": "",
                    "mime_type": mime,
                    "uri": uri,
                ])
            } else {
                result.append([
                    "type": "resource_link",
                    "uri": uri,
                    "name": attachment.name,
                    "mime_type": mime,
                ])
            }
        }
        return result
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
    var isError: Bool

    init(
        id: String,
        title: String = "",
        kind: String = "",
        status: String = "",
        content: String? = nil,
        rawInput: String? = nil,
        rawOutput: String? = nil,
        isError: Bool = false
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.status = status
        self.content = content
        self.rawInput = rawInput
        self.rawOutput = rawOutput
        self.isError = isError
    }
}

struct LiveBlock: Identifiable, Equatable {
    enum Kind: Equatable {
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
}

struct LiveSnapshotState: Equatable {
    let conversationId: Int?
    let folderId: Int?
    let status: String?
    let liveBlocks: [LiveBlock]
    let pendingPermission: PendingPermission?
    let pendingQuestion: PendingQuestion?
    let pendingPlanApproval: PendingPlanApproval?
    let pendingUserMessage: PendingUserMessage?
    let eventSeq: Int
}
