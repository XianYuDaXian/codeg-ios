import Foundation
import SwiftUI

// MARK: - Resilient Dynamic JSON Value for Personal Agent Cards / Notices

enum PAJsonValue: Decodable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([PAJsonValue])
    case object([String: PAJsonValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([PAJsonValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: PAJsonValue].self) {
            self = .object(obj)
        } else {
            self = .null
        }
    }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var intValue: Int? {
        if case .number(let n) = self { return Int(n) }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    var arrayValue: [PAJsonValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    var objectValue: [String: PAJsonValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    subscript(key: String) -> PAJsonValue? {
        objectValue?[key]
    }
}

// MARK: - Bot Avatar & Roster Models

struct PABotAvatar: Decodable, Equatable {
    let kind: String
    let color: String?
    let shape: String?
    let emoji: String?
    let glyph: String?
    let dataUrl: String?

    init(
        kind: String = "face",
        color: String? = nil,
        shape: String? = nil,
        emoji: String? = nil,
        glyph: String? = nil,
        dataUrl: String? = nil
    ) {
        self.kind = kind
        self.color = color
        self.shape = shape
        self.emoji = emoji
        self.glyph = glyph
        self.dataUrl = dataUrl
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = (try? c.decode(String.self, forKey: .kind)) ?? "face"
        self.color = try? c.decode(String.self, forKey: .color)
        self.shape = try? c.decode(String.self, forKey: .shape)
        self.emoji = try? c.decode(String.self, forKey: .emoji)
        self.glyph = try? c.decode(String.self, forKey: .glyph)
        self.dataUrl = try? c.decode(String.self, forKey: .dataUrl)
    }

    enum CodingKeys: String, CodingKey {
        case kind, color, shape, emoji, glyph
        case dataUrl = "data_url"
    }

    func toPayload() -> [String: Any] {
        switch kind {
        case "face":
            return [
                "kind": "face",
                "shape": shape ?? "terminal",
                "color": color ?? "blue",
            ]
        case "emoji":
            return [
                "kind": "emoji",
                "emoji": emoji ?? "🤖",
                "color": color ?? "blue",
            ]
        case "monogram":
            return [
                "kind": "monogram",
                "color": color ?? "blue",
            ]
        case "image":
            return [
                "kind": "image",
                "data_url": dataUrl ?? "",
            ]
        default:
            return [
                "kind": "face",
                "shape": shape ?? "terminal",
                "color": color ?? "blue",
            ]
        }
    }
}

struct PARosterFlags: Decodable, Equatable {
    let sortOrder: Int
    let pinnedAt: String?
    let section: String?
    let hidden: Bool
    let muted: Bool
    let unreadMark: Bool
    let notify: Bool

    enum CodingKeys: String, CodingKey {
        case sortOrder = "sort_order"
        case pinnedAt = "pinned_at"
        case section, hidden, muted
        case unreadMark = "unread_mark"
        case notify
    }

    init(
        sortOrder: Int = 0,
        pinnedAt: String? = nil,
        section: String? = nil,
        hidden: Bool = false,
        muted: Bool = false,
        unreadMark: Bool = false,
        notify: Bool = true
    ) {
        self.sortOrder = sortOrder
        self.pinnedAt = pinnedAt
        self.section = section
        self.hidden = hidden
        self.muted = muted
        self.unreadMark = unreadMark
        self.notify = notify
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sortOrder = (try? c.decode(Int.self, forKey: .sortOrder)) ?? 0
        pinnedAt = try? c.decode(String.self, forKey: .pinnedAt)
        section = try? c.decode(String.self, forKey: .section)
        hidden = (try? c.decode(Bool.self, forKey: .hidden)) ?? false
        muted = (try? c.decode(Bool.self, forKey: .muted)) ?? false
        unreadMark = (try? c.decode(Bool.self, forKey: .unreadMark)) ?? false
        notify = (try? c.decode(Bool.self, forKey: .notify)) ?? true
    }
}

struct PABotLastLine: Decodable, Equatable {
    let text: String
    let at: String
}

struct PAStepLine: Decodable, Identifiable, Equatable {
    let n: Int
    let kind: String
    let target: String?
    let status: String?
    let awaiting: Bool
    let startedAt: String
    let added: Int?
    let removed: Int?
    let passed: Int?
    let failed: Int?
    let exitCode: Int?
    let hits: Int?
    let dispatchId: Int?
    let workTaskId: Int?
    let workTitle: String?

    var id: Int { n }

    enum CodingKeys: String, CodingKey {
        case n, kind, target, status, awaiting
        case startedAt = "started_at"
        case added, removed, passed, failed
        case exitCode = "exit_code"
        case hits
        case dispatchId = "dispatch_id"
        case workTaskId = "work_task_id"
        case workTitle = "work_title"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        n = (try? c.decode(Int.self, forKey: .n)) ?? 0
        kind = (try? c.decode(String.self, forKey: .kind)) ?? "other"
        target = try? c.decode(String.self, forKey: .target)
        status = try? c.decode(String.self, forKey: .status)
        awaiting = (try? c.decode(Bool.self, forKey: .awaiting)) ?? false
        startedAt = (try? c.decode(String.self, forKey: .startedAt)) ?? ""
        added = try? c.decode(Int.self, forKey: .added)
        removed = try? c.decode(Int.self, forKey: .removed)
        passed = try? c.decode(Int.self, forKey: .passed)
        failed = try? c.decode(Int.self, forKey: .failed)
        exitCode = try? c.decode(Int.self, forKey: .exitCode)
        hits = try? c.decode(Int.self, forKey: .hits)
        dispatchId = try? c.decode(Int.self, forKey: .dispatchId)
        workTaskId = try? c.decode(Int.self, forKey: .workTaskId)
        workTitle = try? c.decode(String.self, forKey: .workTitle)
    }
}

struct PABotActivityWork: Decodable, Equatable {
    let dispatchId: Int
    let workTaskId: Int?
    let title: String

    enum CodingKeys: String, CodingKey {
        case dispatchId = "dispatch_id"
        case workTaskId = "work_task_id"
        case title
    }
}

struct PABotActivity: Decodable, Equatable {
    let step: PAStepLine
    let work: PABotActivityWork?
    let turn: Int?
}

struct PABotLive: Decodable, Equatable {
    let botId: Int
    let work: String
    let unread: Int
    let connected: Bool
    let expiresAt: String?
    let lastLine: PABotLastLine?
    let lastActivityAt: String?
    let activity: PABotActivity?
    struct Flash: Decodable, Equatable { let face: String; let until: String }
    struct Needs: Decodable, Equatable { let since: String }
    var face = "idle"
    var attention = "none"
    var flash: Flash?
    var needs: Needs?
    var workOnHand: [PADispatchInfo] = []

    func look(at now: Date) -> String {
        if let flash, let until = ChineseTime.parseDate(flash.until), until > now { return flash.face }
        if let expiresAt, let expiry = ChineseTime.parseDate(expiresAt), expiry <= now,
           ["working", "thinking"].contains(face) { return "idle" }
        if face == "waiting", let needs, let since = ChineseTime.parseDate(needs.since),
           now.timeIntervalSince(since) >= 120 { return "stuck" }
        return face
    }

    /// Mirrors Web `roster-order.ts`: only `"busy"` (and not past `expires_at`) is actively working.
    var isBusy: Bool {
        guard work == "busy" else { return false }
        if let expiresAt, let expiry = ChineseTime.parseDate(expiresAt), expiry <= Date() {
            return false
        }
        return true
    }

    enum CodingKeys: String, CodingKey {
        case botId = "bot_id"
        case work, unread, connected, face, flash, needs, attention
        case workOnHand = "work_on_hand"
        case expiresAt = "expires_at"
        case lastLine = "last_line"
        case lastActivityAt = "last_activity_at"
        case activity
    }

    init(
        botId: Int = 0,
        work: String = "idle",
        unread: Int = 0,
        connected: Bool = false,
        expiresAt: String? = nil,
        lastLine: PABotLastLine? = nil,
        lastActivityAt: String? = nil,
        activity: PABotActivity? = nil
    ) {
        self.botId = botId
        self.work = work
        self.unread = unread
        self.connected = connected
        self.expiresAt = expiresAt
        self.lastLine = lastLine
        self.lastActivityAt = lastActivityAt
        self.activity = activity
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        botId = (try? c.decode(Int.self, forKey: .botId)) ?? 0
        work = (try? c.decode(String.self, forKey: .work)) ?? "idle"
        unread = (try? c.decode(Int.self, forKey: .unread)) ?? 0
        connected = (try? c.decode(Bool.self, forKey: .connected)) ?? false
        expiresAt = try? c.decode(String.self, forKey: .expiresAt)
        lastLine = try? c.decode(PABotLastLine.self, forKey: .lastLine)
        lastActivityAt = try? c.decode(String.self, forKey: .lastActivityAt)
        activity = try? c.decode(PABotActivity.self, forKey: .activity)
        face = (try? c.decode(String.self, forKey: .face)) ?? (work == "busy" ? "working" : "idle")
        attention = (try? c.decode(String.self, forKey: .attention)) ?? "none"
        needs = try? c.decode(Needs.self, forKey: .needs)
        flash = try? c.decode(Flash.self, forKey: .flash)
        workOnHand = (try? c.decode([PADispatchInfo].self, forKey: .workOnHand)) ?? []
    }
}

struct PersonalAgentRosterEntry: Decodable, Identifiable, Equatable {
    let id: Int
    let kind: String // "primary" | "worker"
    let uid: String?
    let name: String
    let avatar: PABotAvatar
    let hidden: Bool
    let hasBrain: Bool
    let workAgentType: String?
    let createdAt: String
    let roster: PARosterFlags
    let live: PABotLive
    let persona: String
    let personaUnwritten: Bool

    var isPrimary: Bool { kind == "primary" }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "个人助手" : trimmed
    }

    /// API calls pass `nil` for primary bot (or explicit `id` for worker bots).
    var apiBotId: Int? { isPrimary ? nil : id }

    enum CodingKeys: String, CodingKey {
        case id, kind, uid, name, avatar, hidden
        case hasBrain = "has_brain"
        case workAgentType = "work_agent_type"
        case createdAt = "created_at"
        case roster, live, persona
        case personaUnwritten = "persona_unwritten"
    }

    init(
        id: Int,
        kind: String,
        uid: String?,
        name: String,
        avatar: PABotAvatar = PABotAvatar(),
        hidden: Bool = false,
        hasBrain: Bool = true,
        workAgentType: String?,
        createdAt: String = "",
        roster: PARosterFlags,
        live: PABotLive,
        persona: String = "",
        personaUnwritten: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.uid = uid
        self.name = name
        self.avatar = avatar
        self.hidden = hidden
        self.hasBrain = hasBrain
        self.workAgentType = workAgentType
        self.createdAt = createdAt
        self.roster = roster
        self.live = live
        self.persona = persona
        self.personaUnwritten = personaUnwritten
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        kind = (try? c.decode(String.self, forKey: .kind)) ?? "worker"
        uid = try? c.decode(String.self, forKey: .uid)
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        avatar = (try? c.decode(PABotAvatar.self, forKey: .avatar)) ?? PABotAvatar()
        hidden = (try? c.decode(Bool.self, forKey: .hidden)) ?? false
        hasBrain = (try? c.decode(Bool.self, forKey: .hasBrain)) ?? true
        workAgentType = try? c.decode(String.self, forKey: .workAgentType)
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
        roster = try c.decode(PARosterFlags.self, forKey: .roster)
        live = try c.decode(PABotLive.self, forKey: .live)
        persona = (try? c.decode(String.self, forKey: .persona)) ?? ""
        personaUnwritten = (try? c.decode(Bool.self, forKey: .personaUnwritten)) ?? false
    }
}

// MARK: - Snapshot & Status

struct PALabelSnapshot: Decodable, Equatable {
    let modelLabel: String?
    let modeLabel: String?

    enum CodingKeys: String, CodingKey {
        case modelLabel = "model_label"
        case modeLabel = "mode_label"
    }
}

struct PASegmentInfo: Decodable, Equatable {
    let id: Int
    let seq: Int
    let agentType: String
    let labelSnapshot: PALabelSnapshot?
    let conversationId: Int?
    let startReason: String
    let pendingReason: String?
    let startedAt: String
    let compactionsAuto: Int
    let compactionsManual: Int
    let autoCompactPaused: Bool

    enum CodingKeys: String, CodingKey {
        case id, seq
        case agentType = "agent_type"
        case labelSnapshot = "label_snapshot"
        case conversationId = "conversation_id"
        case startReason = "start_reason"
        case pendingReason = "pending_reason"
        case startedAt = "started_at"
        case compactionsAuto = "compactions_auto"
        case compactionsManual = "compactions_manual"
        case autoCompactPaused = "auto_compact_paused"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(Int.self, forKey: .id)) ?? 0
        seq = (try? c.decode(Int.self, forKey: .seq)) ?? 1
        agentType = (try? c.decode(String.self, forKey: .agentType)) ?? ""
        labelSnapshot = try? c.decode(PALabelSnapshot.self, forKey: .labelSnapshot)
        conversationId = try? c.decode(Int.self, forKey: .conversationId)
        startReason = (try? c.decode(String.self, forKey: .startReason)) ?? "first"
        pendingReason = try? c.decode(String.self, forKey: .pendingReason)
        startedAt = (try? c.decode(String.self, forKey: .startedAt)) ?? ""
        compactionsAuto = (try? c.decode(Int.self, forKey: .compactionsAuto)) ?? 0
        compactionsManual = (try? c.decode(Int.self, forKey: .compactionsManual)) ?? 0
        autoCompactPaused = (try? c.decode(Bool.self, forKey: .autoCompactPaused)) ?? false
    }
}

struct PAUsageReading: Decodable, Equatable {
    let percent: Double
    let used: Int?
    let size: Int?
    let source: String?
}

struct PATurnInfo: Decodable, Equatable {
    let batchId: Int
    let kind: String // "delivery" | "compaction"
    let startedAt: String
    let flush: Bool?
    let forOwner: Bool?

    enum CodingKeys: String, CodingKey {
        case batchId = "batch_id"
        case kind
        case startedAt = "started_at"
        case flush
        case forOwner = "for_owner"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        batchId = (try? c.decode(Int.self, forKey: .batchId)) ?? 0
        kind = (try? c.decode(String.self, forKey: .kind)) ?? "delivery"
        startedAt = (try? c.decode(String.self, forKey: .startedAt)) ?? ""
        flush = try? c.decode(Bool.self, forKey: .flush)
        forOwner = try? c.decode(Bool.self, forKey: .forOwner)
    }
}

struct PALiveStep: Decodable, Equatable {
    let t: String?
    let n: Int?
    let id: String?
    let kind: String?
    let title: String?
    let text: String?
    let status: String?
    let awaiting: Bool
    let label: String?
    let detail: String?

    init(
        t: String? = nil,
        n: Int? = nil,
        id: String? = nil,
        kind: String? = nil,
        title: String? = nil,
        text: String? = nil,
        status: String? = nil,
        awaiting: Bool = false,
        label: String? = nil,
        detail: String? = nil
    ) {
        self.t = t
        self.n = n
        self.id = id
        self.kind = kind
        self.title = title
        self.text = text
        self.status = status
        self.awaiting = awaiting
        self.label = label
        self.detail = detail
    }

    enum CodingKeys: String, CodingKey {
        case t, n, id, kind, title, text, status, awaiting, label, detail
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        t = try? c.decode(String.self, forKey: .t)
        n = try? c.decode(Int.self, forKey: .n)
        id = try? c.decode(String.self, forKey: .id)
        kind = try? c.decode(String.self, forKey: .kind)
        title = try? c.decode(String.self, forKey: .title)
        text = try? c.decode(String.self, forKey: .text)
        status = try? c.decode(String.self, forKey: .status)
        awaiting = (try? c.decode(Bool.self, forKey: .awaiting)) ?? false
        label = try? c.decode(String.self, forKey: .label)
        detail = try? c.decode(String.self, forKey: .detail)
    }
}

/// Exact Swift port of Web `src/components/personal-agent/activity-text.ts` & `step-slot.tsx`.
enum PAStepFormatter {
    static func iconName(for kind: String?) -> String {
        switch (kind ?? "").lowercased() {
        case "read", "reading": return "doc.text"
        case "edit", "editing", "write", "delete", "move": return "square.and.pencil"
        case "execute", "command", "run": return "terminal"
        case "test": return "checkmark.shield"
        case "search", "searching", "glob", "find": return "magnifyingglass"
        case "fetch", "web", "websearch", "web_search": return "globe"
        case "commit": return "arrow.triangle.branch"
        case "plan": return "checklist"
        case "compact": return "archivebox"
        case "notes": return "note.text"
        case "dispatch", "followup": return "paperplane"
        case "stop": return "stop.circle"
        case "message": return "bubble.left.and.bubble.right"
        case "question": return "questionmark.circle"
        case "think", "thinking": return "lightbulb"
        case "reply": return "text.bubble"
        default: return "wrench"
        }
    }

    static func verbLabel(for kind: String?) -> String {
        switch (kind ?? "").lowercased() {
        case "read", "reading": return "读取"
        case "edit", "editing": return "编辑"
        case "write": return "写入"
        case "delete": return "删除"
        case "move": return "移动"
        case "execute", "command", "run": return "运行"
        case "test": return "测试"
        case "search", "searching": return "搜索"
        case "fetch", "web": return "查看"
        case "commit": return "提交"
        case "plan": return "计划"
        case "compact": return "整理"
        case "notes": return "记录"
        case "dispatch": return "派发"
        case "followup": return "跟进"
        case "stop": return "停止"
        case "message": return "消息"
        case "question": return "提问"
        case "think", "thinking": return "思考"
        case "reply": return "回复"
        default: return "操作"
        }
    }

    /// Formats a live `PALiveStep` (`ReplyStep`) just like Web `step-slot.tsx`.
    static func formatLiveStep(_ step: PALiveStep) -> String {
        let kind = (step.kind ?? "").lowercased()
        let rawTitle = (step.title ?? step.label ?? step.detail ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = cleanStepTitle(rawTitle)

        if step.t == "text" { return "正在写回复" }
        if step.awaiting {
            if kind == "question" { return "需要你回答" }
            return title.isEmpty ? "需要你批准" : "等待批准：\(title)"
        }
        switch kind {
        case "think", "thinking":
            return title.isEmpty ? "正在思考…" : "思考 · \(title)"
        case "compact":
            return "正在整理上下文…"
        case "plan":
            return title.isEmpty ? "正在拟计划…" : "计划 · \(title)"
        default:
            break
        }
        if let own = formatOwnTool(rawTitle) {
            return own
        }
        if !title.isEmpty {
            let verb = verbLabel(for: kind)
            if kind == "read" || kind == "edit" || kind == "execute" || kind == "search" || kind == "fetch" || kind == "delete" || kind == "move" {
                return "\(verb) \(title)"
            }
            return title
        }
        switch kind {
        case "read", "reading": return "正在读文件…"
        case "edit", "editing": return "正在改文件…"
        case "delete": return "正在删除文件…"
        case "move": return "正在移动文件…"
        case "search", "searching": return "正在搜索…"
        case "execute", "command": return "正在运行命令…"
        case "fetch": return "正在查看资料…"
        case "question": return "需要你回答"
        default: return "正在处理…"
        }
    }

    /// Formats a `PAStepLine` (doing or done) matching Web `activity-text.ts`.
    static func formatStepLine(_ step: PAStepLine) -> String {
        let isDone = step.status == "completed" || step.status == "failed"
        return isDone ? doneText(step) : doingText(step)
    }

    static func doingText(_ step: PAStepLine) -> String {
        if step.awaiting {
            return step.kind == "question" ? "需要你回答" : "需要你批准"
        }
        let target = step.target?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let work = stepWork(step)
        switch step.kind.lowercased() {
        case "think": return "正在思考"
        case "reply": return "正在写回复"
        case "read": return target.isEmpty ? "正在读取文件" : "读取 \(target)"
        case "edit": return target.isEmpty ? "正在编辑文件" : "编辑 \(target)"
        case "search": return target.isEmpty ? "正在搜索" : "搜索「\(target)」"
        case "fetch": return target.isEmpty ? "正在查看资料" : "查看 \(target)"
        case "execute": return target.isEmpty ? "正在运行命令" : "运行 \(target)"
        case "test": return target.isEmpty ? "正在运行测试" : "测试 \(target)"
        case "commit": return target.isEmpty ? "正在提交" : "提交 \(target)"
        case "plan": return "正在拟计划"
        case "compact": return "正在整理上下文"
        case "notes": return "压缩前记要点"
        case "dispatch": return target.isEmpty ? "正在派发任务" : "派发给 \(target)"
        case "followup": return work == nil ? "正在跟进" : "跟进 \(work!)"
        case "stop": return work == nil ? "停掉工作" : "停掉 \(work!)"
        case "message": return target.isEmpty ? "正在发消息" : "询问 \(target)"
        case "question": return "需要你回答"
        default: return target.isEmpty ? "正在处理" : target
        }
    }

    static func doneText(_ step: PAStepLine) -> String {
        let target = step.target?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let failed = step.status == "failed"
        let work = stepWork(step)
        switch step.kind.lowercased() {
        case "edit":
            if target.isEmpty { return "编辑了文件" }
            if let a = step.added, let r = step.removed {
                return "编辑 \(target) +\(a) −\(r)"
            }
            return "编辑 \(target)"
        case "test":
            if let p = step.passed {
                if let f = step.failed, f > 0 { return "测试 \(p) 通过，\(f) 失败" }
                return "测试 \(p) 通过"
            }
            if let code = step.exitCode { return "测试完成（退出码 \(code)）" }
            return failed ? "测试未通过" : "运行了测试"
        case "execute":
            if target.isEmpty { return failed ? "运行命令失败" : "运行了命令" }
            if let code = step.exitCode, code != 0 { return "运行 \(target)（退出码 \(code)）" }
            return failed ? "运行 \(target) 失败" : "运行 \(target)"
        case "read":
            return target.isEmpty ? "读取了文件" : "读取 \(target)"
        case "search":
            if target.isEmpty { return "执行了搜索" }
            if let h = step.hits { return "搜索「\(target)」· \(h) 处" }
            return "搜索「\(target)」"
        case "commit":
            return target.isEmpty ? "提交了改动" : "提交 \(target)"
        case "dispatch":
            if !target.isEmpty, let work { return "派发给 \(target)：\(work)" }
            if let work { return "派出了 \(work)" }
            return "派出了任务"
        case "followup":
            return work == nil ? "跟进了任务" : "跟进 \(work!)"
        case "stop":
            return work == nil ? "停止了工作" : "停止 \(work!)"
        case "message":
            return target.isEmpty ? "发了消息" : "发消息给 \(target)"
        case "think": return "思考"
        case "reply": return "写了回复"
        case "plan": return "拟了计划"
        case "compact": return "整理了上下文"
        case "notes": return "记下了要点"
        case "fetch": return target.isEmpty ? "查看了资料" : "查看 \(target)"
        case "question": return target.isEmpty ? "向你提问" : "提问：\(target)"
        default: return target.isEmpty ? "完成一步" : target
        }
    }

    private static func stepWork(_ step: PAStepLine) -> String? {
        if let id = step.workTaskId { return "#\(id)" }
        let t = step.workTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? nil : t
    }

    private static func formatOwnTool(_ raw: String) -> String? {
        let lower = raw.lowercased()
        if lower.contains("dispatch_followup") { return "正在跟进派出的活" }
        if lower.contains("dispatch_wait") { return "正在等待派出结果" }
        if lower.contains("dispatch_stop") { return "正在停止派出的活" }
        if lower.contains("dispatch") { return "正在派发任务" }
        if lower.contains("item_list") || lower.contains("item_read") || lower.contains("item_update") { return "正在查看事项清单" }
        if lower.contains("timeline_read") { return "正在翻看时间线" }
        if lower.contains("project_list") { return "正在查看项目列表" }
        return nil
    }

    private static func cleanStepTitle(_ raw: String) -> String {
        var t = raw
        if t.hasPrefix("File /") || t.hasPrefix("File \\") {
            t = String(t.dropFirst(6))
        }
        t = t.replacingOccurrences(of: "\\", with: "/")
        // Shorten long file paths inside title
        if t.contains("/") && t.count > 44 {
            let comps = t.split(separator: "/").map(String.init)
            if comps.count > 3 {
                t = "…/" + comps.suffix(3).joined(separator: "/")
            }
        }
        return t.count > 72 ? String(t.prefix(71)) + "…" : t
    }
}

struct PALiveReplyText: Decodable, Equatable {
    let n: Int
    let text: String
}

struct PALiveReply: Decodable, Equatable {
    let rowId: Int
    let texts: [PALiveReplyText]
    let current: PALiveStep?
    let ver: Int

    var joinedText: String {
        texts.sorted { $0.n < $1.n }
            .map(\.text)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
    }

    enum CodingKeys: String, CodingKey {
        case rowId = "row_id"
        case texts, current, ver
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rowId = (try? c.decode(Int.self, forKey: .rowId)) ?? 0
        texts = (try? c.decode([PALiveReplyText].self, forKey: .texts)) ?? []
        current = try? c.decode(PALiveStep.self, forKey: .current)
        ver = (try? c.decode(Int.self, forKey: .ver)) ?? 0
    }
}

struct PersonalAgentInfo: Decodable, Equatable {
    let id: Int
    let name: String
    let avatar: PABotAvatar
    let agentType: String?
    let labelSnapshot: PALabelSnapshot?
    let workInstructions: String
    let workdir: String
    let folderId: Int?
    let kind: String
    let uid: String?

    var displayName: String {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "个人助手" : t
    }

    enum CodingKeys: String, CodingKey {
        case id, name, avatar
        case agentType = "agent_type"
        case labelSnapshot = "label_snapshot"
        case workInstructions = "work_instructions"
        case workdir
        case folderId = "folder_id"
        case kind, uid
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(Int.self, forKey: .id)) ?? 0
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        avatar = (try? c.decode(PABotAvatar.self, forKey: .avatar)) ?? PABotAvatar()
        agentType = try? c.decode(String.self, forKey: .agentType)
        labelSnapshot = try? c.decode(PALabelSnapshot.self, forKey: .labelSnapshot)
        workInstructions = (try? c.decode(String.self, forKey: .workInstructions)) ?? ""
        workdir = (try? c.decode(String.self, forKey: .workdir)) ?? ""
        folderId = try? c.decode(Int.self, forKey: .folderId)
        kind = (try? c.decode(String.self, forKey: .kind)) ?? "primary"
        uid = try? c.decode(String.self, forKey: .uid)
    }
}

struct PersonalAgentStatus: Decodable, Equatable {
    let engine: String // "here" | "elsewhere"
    let configured: Bool
    let segment: PASegmentInfo?
    let connectionId: String?
    let connected: Bool
    let turn: PATurnInfo?
    let usage: PAUsageReading?
    let autoCompactPercent: Int
    let queuedMessages: Int
    let unseen: Int
    let dispatchRunning: Int
    let dispatchQueued: Int
    let pendingPermission: Bool
    let pendingQuestion: Bool
    let lastError: String?
    let workdir: String?
    let liveReply: PALiveReply?

    var statusWord: String {
        if let turn {
            if turn.kind == "compaction" || turn.flush == true { return "整理上下文…" }
            return "回复中…"
        }
        if pendingPermission || pendingQuestion { return "等你确认" }
        if dispatchRunning > 0 { return "执行任务中" }
        if queuedMessages > 0 { return "排队中" }
        return "空闲"
    }

    enum CodingKeys: String, CodingKey {
        case engine, configured, segment
        case connectionId = "connection_id"
        case connected, turn, usage
        case autoCompactPercent = "auto_compact_percent"
        case queuedMessages = "queued_messages"
        case unseen
        case dispatchRunning = "dispatch_running"
        case dispatchQueued = "dispatch_queued"
        case pendingPermission = "pending_permission"
        case pendingQuestion = "pending_question"
        case lastError = "last_error"
        case workdir
        case liveReply = "live_reply"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engine = (try? c.decode(String.self, forKey: .engine)) ?? "here"
        configured = (try? c.decode(Bool.self, forKey: .configured)) ?? false
        segment = try? c.decode(PASegmentInfo.self, forKey: .segment)
        connectionId = try? c.decode(String.self, forKey: .connectionId)
        connected = (try? c.decode(Bool.self, forKey: .connected)) ?? false
        turn = try? c.decode(PATurnInfo.self, forKey: .turn)
        usage = try? c.decode(PAUsageReading.self, forKey: .usage)
        autoCompactPercent = (try? c.decode(Int.self, forKey: .autoCompactPercent)) ?? 50
        queuedMessages = (try? c.decode(Int.self, forKey: .queuedMessages)) ?? 0
        unseen = (try? c.decode(Int.self, forKey: .unseen)) ?? 0
        dispatchRunning = (try? c.decode(Int.self, forKey: .dispatchRunning)) ?? 0
        dispatchQueued = (try? c.decode(Int.self, forKey: .dispatchQueued)) ?? 0
        pendingPermission = (try? c.decode(Bool.self, forKey: .pendingPermission)) ?? false
        pendingQuestion = (try? c.decode(Bool.self, forKey: .pendingQuestion)) ?? false
        lastError = try? c.decode(String.self, forKey: .lastError)
        workdir = try? c.decode(String.self, forKey: .workdir)
        liveReply = try? c.decode(PALiveReply.self, forKey: .liveReply)
    }
}

struct PersonalAgentSnapshot: Decodable, Equatable {
    let agent: PersonalAgentInfo?
    let status: PersonalAgentStatus
}

// MARK: - Timeline Rows

struct PATurnAt: Decodable, Equatable {
    let reply: Int
    let n: Int
}

struct PATimelineRow: Decodable, Identifiable, Equatable {
    let id: Int
    let segmentId: Int?
    let batchId: Int?
    let kind: String // owner, reply, question, permission, dispatch, result, marker, notice, exchange
    let status: String?
    let body: String
    let data: [String: PAJsonValue]?
    let dispatchId: Int?
    let refId: String?
    let replyTo: Int?
    let turnAt: PATurnAt?
    let readAt: String?
    let seenAt: String?
    let createdAt: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case segmentId = "segment_id"
        case batchId = "batch_id"
        case kind, status, body, data
        case dispatchId = "dispatch_id"
        case refId = "ref_id"
        case replyTo = "reply_to"
        case turnAt = "turn_at"
        case readAt = "read_at"
        case seenAt = "seen_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        segmentId = try? c.decode(Int.self, forKey: .segmentId)
        batchId = try? c.decode(Int.self, forKey: .batchId)
        kind = (try? c.decode(String.self, forKey: .kind)) ?? "reply"
        status = try? c.decode(String.self, forKey: .status)
        body = (try? c.decode(String.self, forKey: .body)) ?? ""
        data = try? c.decode([String: PAJsonValue].self, forKey: .data)
        dispatchId = try? c.decode(Int.self, forKey: .dispatchId)
        refId = try? c.decode(String.self, forKey: .refId)
        replyTo = try? c.decode(Int.self, forKey: .replyTo)
        turnAt = try? c.decode(PATurnAt.self, forKey: .turnAt)
        readAt = try? c.decode(String.self, forKey: .readAt)
        seenAt = try? c.decode(String.self, forKey: .seenAt)
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
        updatedAt = (try? c.decode(String.self, forKey: .updatedAt)) ?? ""
    }
}

struct PATimelinePage: Decodable {
    let rows: [PATimelineRow]
    let hasOlder: Bool
    let tooFar: Bool

    enum CodingKeys: String, CodingKey {
        case rows
        case hasOlder = "has_older"
        case tooFar = "too_far"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rows = (try? c.decode([PATimelineRow].self, forKey: .rows)) ?? []
        hasOlder = (try? c.decode(Bool.self, forKey: .hasOlder)) ?? false
        tooFar = (try? c.decode(Bool.self, forKey: .tooFar)) ?? false
    }
}

struct PATimelineCursor: Codable, Equatable {
    let updatedAt: String
    let id: Int

    enum CodingKeys: String, CodingKey {
        case updatedAt = "updated_at"
        case id
    }
}

struct PATimelineChanges: Decodable {
    let rows: [PATimelineRow]
    let next: PATimelineCursor?
}

// MARK: - Bot Create Response, Activity, Outputs, Files, Stats & Routines

struct PABotSummaryLite: Decodable, Equatable {
    let id: Int
    let kind: String
    let name: String
}

struct PABotMade: Decodable {
    let bot: PABotSummaryLite?
}

struct PATodayRow: Decodable, Equatable {
    let key: String
    let kind: String
    let title: String
    let text: String?
    let at: String
    let state: String?
    let rowId: Int?
    let dispatchId: Int?

    enum CodingKeys: String, CodingKey {
        case key, kind, title, text, at, state
        case rowId = "row_id"
        case dispatchId = "dispatch_id"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = (try? c.decode(String.self, forKey: .key)) ?? UUID().uuidString
        kind = (try? c.decode(String.self, forKey: .kind)) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        text = try? c.decode(String.self, forKey: .text)
        at = (try? c.decode(String.self, forKey: .at)) ?? ""
        state = try? c.decode(String.self, forKey: .state)
        rowId = try? c.decode(Int.self, forKey: .rowId)
        dispatchId = try? c.decode(Int.self, forKey: .dispatchId)
    }
}

struct PAActivityRow: Decodable, Identifiable, Equatable {
    let thing: String
    let today: PATodayRow?
    let routine: PARoutine?

    var id: String { thing }
}

struct PAActivityGroups: Decodable, Equatable {
    let needs: [PAActivityRow]
    let suggestions: [PAActivityRow]
    let running: [PAActivityRow]
    let watch: [PAActivityRow]
    let next: [PAActivityRow]
    let done: [PAActivityRow]
    let waiting: Int
}

struct PADispatchInfo: Decodable, Identifiable, Equatable {
    let id: Int
    let title: String
    let mode: String
    let state: String
    let conversationId: Int?
    let agentType: String
    let createdAt: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id, title, mode, state
        case dispatchId = "dispatch_id"
        case conversationId = "conversation_id"
        case agentType = "agent_type"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id) ?? c.decode(Int.self, forKey: .dispatchId)
        title = (try? c.decode(String.self, forKey: .title)) ?? "任务 #\(id)"
        mode = (try? c.decode(String.self, forKey: .mode)) ?? "task"
        state = (try? c.decode(String.self, forKey: .state)) ?? "running"
        conversationId = try? c.decode(Int.self, forKey: .conversationId)
        agentType = (try? c.decode(String.self, forKey: .agentType)) ?? ""
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
        updatedAt = (try? c.decode(String.self, forKey: .updatedAt)) ?? ""
    }
}

struct PAActivityResponse: Decodable, Equatable {
    let groups: PAActivityGroups?
    let needs: [PAActivityRow]
    let watching: [PAActivityRow]
    let next: [PAActivityRow]
    let done: [PAActivityRow]
    let waiting: Int
    let dispatches: [PADispatchInfo]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        groups = try? c.decode(PAActivityGroups.self, forKey: .groups)
        needs = (try? c.decode([PAActivityRow].self, forKey: .needs)) ?? []
        watching = (try? c.decode([PAActivityRow].self, forKey: .watching)) ?? []
        next = (try? c.decode([PAActivityRow].self, forKey: .next)) ?? []
        done = (try? c.decode([PAActivityRow].self, forKey: .done)) ?? []
        waiting = (try? c.decode(Int.self, forKey: .waiting)) ?? 0
        dispatches = (try? c.decode([PADispatchInfo].self, forKey: .dispatches)) ?? []
    }

    enum CodingKeys: String, CodingKey {
        case groups, needs, watching, next, done, waiting, dispatches
    }
}

struct PAOutputDoc: Decodable, Identifiable, Equatable {
    let path: String
    let modifiedAt: String
    let size: Int

    var id: String { path }

    enum CodingKeys: String, CodingKey {
        case path
        case modifiedAt = "modified_at"
        case size
    }
}

struct PAWorkspaceFile: Decodable, Identifiable, Equatable {
    let name: String
    let content: String
    let exists: Bool

    var id: String { name }
}

struct PADayStat: Decodable, Equatable {
    let date: String
    let ownerMessages: Int
    let replies: Int
    let dispatchesTask: Int
    let dispatchesCompleted: Int
    let dispatchesFailed: Int
    let agentTokens: Int
    let dispatchTokens: Int

    enum CodingKeys: String, CodingKey {
        case date
        case ownerMessages = "owner_messages"
        case replies
        case dispatchesTask = "dispatches_task"
        case dispatchesCompleted = "dispatches_completed"
        case dispatchesFailed = "dispatches_failed"
        case agentTokens = "agent_tokens"
        case dispatchTokens = "dispatch_tokens"
    }
}

struct PAStatsResponse: Decodable, Equatable {
    let days: [PADayStat]
    let tokensSyncedAt: String?

    enum CodingKeys: String, CodingKey {
        case days
        case tokensSyncedAt = "tokens_synced_at"
    }

    var totalOwnerMessages: Int { days.reduce(0) { $0 + $1.ownerMessages } }
    var totalReplies: Int { days.reduce(0) { $0 + $1.replies } }
    var totalDispatches: Int { days.reduce(0) { $0 + $1.dispatchesTask } }
    var totalCompletedDispatches: Int { days.reduce(0) { $0 + $1.dispatchesCompleted } }
    var totalTokens: Int { days.reduce(0) { $0 + $1.agentTokens + $1.dispatchTokens } }
}

struct PARoutine: Decodable, Identifiable, Equatable {
    let id: Int
    let botId: Int
    let title: String
    let what: String
    let kind: String
    let cron: String?
    let enabled: Bool
    let nextRunAt: String?
    let lastRunAt: String?
    let runs: Int
    let failures: Int

    enum CodingKeys: String, CodingKey {
        case id
        case botId = "bot_id"
        case title, what, kind, cron, enabled
        case nextRunAt = "next_run_at"
        case lastRunAt = "last_run_at"
        case runs, failures
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        botId = (try? c.decode(Int.self, forKey: .botId)) ?? 0
        title = (try? c.decode(String.self, forKey: .title)) ?? "未命名例程"
        what = (try? c.decode(String.self, forKey: .what)) ?? ""
        kind = (try? c.decode(String.self, forKey: .kind)) ?? "check"
        cron = try? c.decode(String.self, forKey: .cron)
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        nextRunAt = try? c.decode(String.self, forKey: .nextRunAt)
        lastRunAt = try? c.decode(String.self, forKey: .lastRunAt)
        runs = (try? c.decode(Int.self, forKey: .runs)) ?? 0
        failures = (try? c.decode(Int.self, forKey: .failures)) ?? 0
    }
}

struct PAHistoryHit: Decodable, Identifiable, Equatable {
    let rowId: Int
    let kind: String
    let snippet: String
    let createdAt: String

    var id: Int { rowId }

    enum CodingKeys: String, CodingKey {
        case rowId = "row_id"
        case kind, snippet
        case createdAt = "created_at"
    }
}

struct PAHistoryResults: Decodable {
    let hits: [PAHistoryHit]
}

// MARK: - Message Fact-Check ("让助手核查", Web MessageCheckView parity)

struct MessageCheckView: Decodable, Identifiable, Equatable {
    let id: Int
    let botId: Int
    let conversationId: Int
    let messageFp: String
    let quoteFp: String
    let quote: String?
    let state: String // "checking" | "done" | "failed"
    let verdict: String? // "true" | "false" | "partly" | "unsure"
    let evidence: String?
    let note: String?
    let dispatchId: Int?
    let checkConversationId: Int?
    let noticeId: Int?
    let rowId: Int?
    let createdAt: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case botId = "bot_id"
        case conversationId = "conversation_id"
        case messageFp = "message_fp"
        case quoteFp = "quote_fp"
        case quote, state, verdict, evidence, note
        case dispatchId = "dispatch_id"
        case checkConversationId = "check_conversation_id"
        case noticeId = "notice_id"
        case rowId = "row_id"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(Int.self, forKey: .id)) ?? 0
        botId = (try? c.decode(Int.self, forKey: .botId)) ?? 0
        conversationId = (try? c.decode(Int.self, forKey: .conversationId)) ?? 0
        messageFp = (try? c.decode(String.self, forKey: .messageFp)) ?? ""
        quoteFp = (try? c.decode(String.self, forKey: .quoteFp)) ?? ""
        quote = try? c.decode(String.self, forKey: .quote)
        state = (try? c.decode(String.self, forKey: .state)) ?? "checking"
        verdict = try? c.decode(String.self, forKey: .verdict)
        evidence = try? c.decode(String.self, forKey: .evidence)
        note = try? c.decode(String.self, forKey: .note)
        dispatchId = try? c.decode(Int.self, forKey: .dispatchId)
        checkConversationId = try? c.decode(Int.self, forKey: .checkConversationId)
        noticeId = try? c.decode(Int.self, forKey: .noticeId)
        rowId = try? c.decode(Int.self, forKey: .rowId)
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
        updatedAt = (try? c.decode(String.self, forKey: .updatedAt)) ?? ""
    }
}

/// Exact port of `src/lib/message-check.ts` (`fact_check::fingerprint` in Rust):
/// FNV-1a 64-bit over UTF-8 of `\r\n -> \n` and ASCII-trimmed text, formatted as 16 lowercase hex digits.
enum MessageCheckFingerprint {
    static func normalize(_ text: String) -> String {
        let lf = text.replacingOccurrences(of: "\r\n", with: "\n")
        let bytes = Array(lf.utf8)
        var start = 0
        var end = bytes.count
        while start < end && isAsciiSpace(bytes[start]) { start += 1 }
        while end > start && isAsciiSpace(bytes[end - 1]) { end -= 1 }
        guard start < end else { return "" }
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }

    static func compute(_ text: String) -> String {
        let normalized = normalize(text)
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x00000100000001b3
        for byte in normalized.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* prime
        }
        return String(format: "%016llx", hash)
    }

    private static func isAsciiSpace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
    }
}

/// Shared localized labels for message fact-checks (matches `zh-CN.json` `MessageCheck`).
enum MessageCheckFormatter {
    static func verdictLabel(state: String, verdict: String?) -> String {
        if state == "checking" { return "核查中…" }
        if state == "failed" { return "没核查完" }
        switch verdict {
        case "true": return "属实"
        case "false": return "不属实"
        case "partly": return "部分属实"
        case "unsure": return "无法判断"
        default: return "没核查完"
        }
    }

    static func markLabel(state: String, verdict: String?, quote: String?) -> String {
        let word = verdictLabel(state: state, verdict: verdict)
        if let quote, !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let oneLine = quote.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let clipped = oneLine.count <= 18 ? oneLine : String(oneLine.prefix(18)) + "…"
            return "核查「\(clipped)」：\(word)"
        }
        return "助手核查：\(word)"
    }

    static func headingLabel(state: String) -> String {
        switch state {
        case "checking": return "正在核查"
        case "done": return "核查结论"
        default: return "没核查完"
        }
    }

    static func noteText(_ note: String?) -> String? {
        guard let note, !note.isEmpty else { return nil }
        if note.hasPrefix("failed:") {
            let err = String(note.dropFirst("failed:".count))
            return "它失败了：\(err.isEmpty ? "—" : err)"
        }
        switch note {
        case "no_verdict": return "核查没给出结论。"
        case "no_evidence": return "核查给了结论却没给证据，按无法判断算。"
        case "restarted": return "codeg 重启时打断了它。"
        case "stopped": return "它被停掉了。"
        case "taken_over": return "你接手了它的会话。"
        default: return note
        }
    }
}
