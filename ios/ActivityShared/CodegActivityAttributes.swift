import ActivityKit
import Foundation

/// Live Activity content shared by the host app and the widget extension.
struct CodegActivityAttributes: ActivityAttributes {
    struct LabStyle: Codable, Hashable {
        let fontSize: Double?
        let iconSize: Double?
        let fadeStart: Double?
        var font: CGFloat { CGFloat(min(16, max(10, fontSize ?? 12))) }
        var icon: CGFloat { CGFloat(min(24, max(14, iconSize ?? 19))) }
        var fade: CGFloat { CGFloat(min(1, max(0.25, fadeStart ?? 0.8))) }
    }
    static func badgeName(_ name: String) -> String {
        let compact = name.lowercased().filter { $0.isLetter }
        return compact.contains("antigravity") || compact == "agy" ? "AGY" : name
    }

    struct ContentState: Codable, Hashable {
        var labStyle: LabStyle?
        var detail: IslandDetail?

        var displayText: String {
            if activityState == CodegActivityState.completed {
                return summaryText.isEmpty ? "回复已完成，点按查看会话" : summaryText
            }
            if activityState == CodegActivityState.waiting, let title = pendingActionTitle, !title.isEmpty { return title }
            if activityState == CodegActivityState.running {
                if let tool = detail?.tool, !tool.isEmpty { return tool }
                if let commandDescription, !commandDescription.isEmpty { return commandDescription }
            }
            return summaryText.isEmpty ? phaseLabel : summaryText
        }
        var turnId: String
        var activityState: String
        var startedAt: Double
        var updatedAt: Double
        var sessionTitle: String
        var agentName: String
        var phaseLabel: String
        var summaryText: String
        var agentType: String?
        var commandDescription: String?
        var promptSuggestion: String?
        var pendingActionTitle: String?
        var pendingRequestId: String?
        var pendingAllowOptionId: String?
        var pendingDenyOptionId: String?
        var connectionId: String?
        // Widget 230 requires this key; 231 omitted it. New activities never request recording.
        private var isRecordingVoice: Bool? = false

        var usableSuggestion: String? {
            guard activityState == CodegActivityState.completed, connectionId?.isEmpty == false,
                  let promptSuggestion, !promptSuggestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return promptSuggestion
        }

        var compactPhase: String {
            if let label = detail?.phase, activityState == CodegActivityState.running { return label }
            if activityState == CodegActivityState.waiting {
                if phaseLabel.contains("询问") || phaseLabel.contains("提问") { return "提问" }
                if phaseLabel.contains("计划") { return "计划" }
                return "权限"
            }
            guard activityState == CodegActivityState.running else { return CodegActivityState.compact(for: activityState) }
            if phaseLabel.contains("压缩") { return "压缩" }
            if commandDescription != nil { return "命令" }
            if phaseLabel.contains("思考") { return "思考" }
            if phaseLabel.contains("回复") { return "回复" }
            return "执行"
        }

        init(
            turnId: String,
            activityState: String,
            startedAt: Double = 0,
            updatedAt: Double,
            sessionTitle: String = "Codeg",
            agentName: String = "",
            phaseLabel: String = "",
            summaryText: String = "",
            agentType: String? = nil,
            commandDescription: String? = nil,
            promptSuggestion: String? = nil,
            pendingActionTitle: String? = nil,
            pendingRequestId: String? = nil,
            pendingAllowOptionId: String? = nil,
            pendingDenyOptionId: String? = nil,
            connectionId: String? = nil
        ) {
            self.turnId = turnId
            self.activityState = activityState
            self.startedAt = startedAt > 0 ? startedAt : updatedAt
            self.updatedAt = updatedAt
            self.sessionTitle = sessionTitle
            self.agentName = CodegActivityAttributes.badgeName(agentName)
            self.phaseLabel = phaseLabel
            self.summaryText = summaryText
            self.agentType = agentType
            self.commandDescription = commandDescription
            self.promptSuggestion = promptSuggestion
            self.pendingActionTitle = pendingActionTitle
            self.pendingRequestId = pendingRequestId
            self.pendingAllowOptionId = pendingAllowOptionId
            self.pendingDenyOptionId = pendingDenyOptionId
            self.connectionId = connectionId
        }
    }

    var sessionId: String
    var serverId: String

    func destination(for state: ContentState) -> URL? {
        guard sessionId != "island-lab" else { return nil }
        return CodegActivityLink.url(sessionId: sessionId, serverId: serverId, turnId: state.turnId)
    }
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

/// Strips Markdown formatting and unwraps common JSON tool payloads for clean Dynamic Island & notification previews.
enum CodegPlainText {
    private static let fencedCodeRegex = try? NSRegularExpression(pattern: #"```[a-zA-Z0-9_-]*"#, options: [])
    private static let imageRegex = try? NSRegularExpression(pattern: #"!\[([^\]]*)\]\([^\)]+\)"#, options: [])
    private static let linkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\([^\)]+\)"#, options: [])
    private static let headingRegex = try? NSRegularExpression(pattern: #"(?m)^\s{0,3}#{1,6}\s+"#, options: [])
    private static let quoteRegex = try? NSRegularExpression(pattern: #"(?m)^\s*>\s?"#, options: [])
    private static let bulletRegex = try? NSRegularExpression(pattern: #"(?m)^\s*[-*+]\s+"#, options: [])
    private static let numberedRegex = try? NSRegularExpression(pattern: #"(?m)^\s*\d+\.\s+"#, options: [])
    private static let ruleRegex = try? NSRegularExpression(pattern: #"(?m)^\s*([-*_]){3,}\s*$"#, options: [])
    private static let starEmRegex = try? NSRegularExpression(pattern: #"(?<!\w)\*([^\*\n]+)\*(?!\w)"#, options: [])
    private static let underscoreEmRegex = try? NSRegularExpression(pattern: #"(?<!\w)_([^_\n]+)_(?!\w)"#, options: [])

    static func cleanSummary(_ raw: String, maxChars: Int = 140) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // Unwrap JSON tool input payloads such as {"query":"...","limit":5}
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["description", "toolSummary", "query", "CommandLine", "command", "cmd", "Path", "path", "file_path", "prompt"] {
                if let val = dict[key] as? String, !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let bounded = val.count > max(maxChars * 4, 512) ? String(val.prefix(max(maxChars * 4, 512))) : val
                    return truncate(stripMarkdown(bounded), maxChars: maxChars)
                }
            }
        }
        let sampleLimit = max(maxChars * 4, 512)
        let sample = trimmed.count > sampleLimit ? String(trimmed.prefix(sampleLimit)) : trimmed
        return truncate(stripMarkdown(sample), maxChars: maxChars)
    }

    static func stripMarkdown(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // Remove fenced code block delimiters ```lang
        text = replacing(text, regex: fencedCodeRegex, with: " ")
        // Markdown images ![alt](url) -> alt
        text = replacing(text, regex: imageRegex, with: "$1")
        // Markdown links [label](url) -> label
        text = replacing(text, regex: linkRegex, with: "$1")
        // Line-start headings, blockquotes, bullet/numbered list markers
        text = replacing(text, regex: headingRegex, with: "")
        text = replacing(text, regex: quoteRegex, with: "")
        text = replacing(text, regex: bulletRegex, with: "")
        text = replacing(text, regex: numberedRegex, with: "")
        // Horizontal rules
        text = replacing(text, regex: ruleRegex, with: "")
        // Inline emphasis, strikethrough, inline code backticks, table pipes
        text = text.replacingOccurrences(of: "**", with: "")
        text = text.replacingOccurrences(of: "__", with: "")
        text = text.replacingOccurrences(of: "~~", with: "")
        text = text.replacingOccurrences(of: "`", with: "")
        text = replacing(text, regex: starEmRegex, with: "$1")
        text = replacing(text, regex: underscoreEmRegex, with: "$1")
        text = text.replacingOccurrences(of: "|", with: " ")

        // Collapse whitespace & newlines into crisp single-line/clean prose
        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed
    }

    private static func replacing(_ text: String, regex: NSRegularExpression?, with template: String) -> String {
        guard let regex else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }

    private static func truncate(_ text: String, maxChars: Int) -> String {
        guard text.count > maxChars else { return text }
        return String(text.prefix(maxChars - 1)) + "…"
    }
}

struct IslandDetail: Codable, Hashable {
    var phase: String?
    var tool: String?
    var additions: Int?
    var deletions: Int?
    var allowAlways: String?
    var choices: [String]?
    var openInApp: Bool?
    var steps: [IslandStep]?
}


enum IslandAction: Equatable {
    case permission(String, String)
    case choice(String, Int)
}

extension CodegActivityAttributes.ContentState {
    var actions: [IslandAction] {
        guard activityState == CodegActivityState.waiting, pendingRequestId?.isEmpty == false,
              detail?.openInApp != true else { return [] }
        if compactPhase == "提问", let choices = detail?.choices, (1...4).contains(choices.count) {
            return choices.enumerated().map { .choice($0.element, $0.offset) }
        }
        guard compactPhase == "权限", connectionId?.isEmpty == false else { return [] }
        var result: [IslandAction] = []
        if let id = pendingDenyOptionId, !id.isEmpty { result.append(.permission("拒绝", id)) }
        if let id = detail?.allowAlways, !id.isEmpty { result.append(.permission("一直允许", id)) }
        if let id = pendingAllowOptionId, !id.isEmpty { result.append(.permission("允许这一次", id)) }
        return result
    }
}

struct IslandStep: Identifiable, Codable, Hashable {
    let id: Int
    let label: String
    let text: String
    let commandPreview: String?
    let additions: Int?
    let deletions: Int?
    static let limit = 6

    var hasDiff: Bool {
        (additions ?? 0) > 0 || (deletions ?? 0) > 0
    }

    func prefersSingleLine(expanded: Bool) -> Bool {
        hasDiff || label == "编辑" || (expanded && commandPreview != nil)
    }

    func display(expanded: Bool) -> String {
        expanded ? (commandPreview ?? text) : text
    }

    init(id: Int, label: String, text: String, commandPreview: String? = nil,
         additions: Int? = nil, deletions: Int? = nil) {
        self.commandPreview = commandPreview
        self.additions = additions
        self.deletions = deletions
        self.id = id
        self.label = label
        let clean = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // Bound the encoded payload even for emoji and long tool names.
        let tail = label == "回复" || label == "思考"
        var count = 0
        var part = ""
        for character in (tail ? Array(clean.reversed()) : Array(clean)) {
            count += character.utf8.count
            guard count <= 180 else { break }
            part.append(character)
        }
        self.text = tail ? String(part.reversed()) : part
    }

    static func capacity(height: CGFloat, fontSize: CGFloat) -> Int {
        guard height.isFinite, height > 0, fontSize.isFinite else { return 1 }
        return Int(min(CGFloat(limit), max(1, height / max(19, fontSize + 6))))
    }

    static func opacity(age: Int) -> Double { max(0.48, 1 - 0.105 * Double(age)) }
}
