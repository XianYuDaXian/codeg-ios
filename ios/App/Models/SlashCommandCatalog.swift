import Foundation
import SwiftUI

// MARK: - Known Invocation Registry & Built-In Command Forms

enum BuiltInCommandCategory: String, Equatable {
    case instantLocal
    case parameterized
    case sessionControl
    case modelPrompt
    case skill
}

struct BuiltInCommandField: Identifiable, Equatable {
    enum Kind: Equatable {
        case text(multiline: Bool, placeholder: String)
        case positiveInteger(placeholder: String)
        case segmented(options: [String])
        case chips(options: [String], placeholder: String)
    }

    let id: String
    let label: String
    let required: Bool
    let kind: Kind
    let defaultValue: String

    init(
        id: String,
        label: String,
        required: Bool = false,
        kind: Kind,
        defaultValue: String = ""
    ) {
        self.id = id
        self.label = label
        self.required = required
        self.kind = kind
        self.defaultValue = defaultValue
    }
}

struct BuiltInCommandQuickAction: Identifiable, Equatable {
    let id: String
    let label: String
    let systemImage: String
    let commandText: String
    let isDestructive: Bool
    let goalActionKind: String?

    init(
        id: String,
        label: String,
        systemImage: String,
        commandText: String,
        isDestructive: Bool = false,
        goalActionKind: String? = nil
    ) {
        self.id = id
        self.label = label
        self.systemImage = systemImage
        self.commandText = commandText
        self.isDestructive = isDestructive
        self.goalActionKind = goalActionKind
    }
}

struct BuiltInCommandFormSpec: Identifiable, Equatable {
    let id: String
    let agentType: String
    let commandName: String
    let title: String
    let subtitle: String
    let submitLabel: String
    let fields: [BuiltInCommandField]
    let quickActions: [BuiltInCommandQuickAction]
    let allowEmptySubmit: Bool
    let usesGrokGoalApi: Bool
    let usesGrokBtwApi: Bool

    init(
        agentType: String,
        commandName: String,
        title: String,
        subtitle: String,
        submitLabel: String = "发送命令",
        fields: [BuiltInCommandField],
        quickActions: [BuiltInCommandQuickAction] = [],
        allowEmptySubmit: Bool = false,
        usesGrokGoalApi: Bool = false,
        usesGrokBtwApi: Bool = false
    ) {
        self.id = "\(agentType):\(commandName)"
        self.agentType = agentType
        self.commandName = commandName
        self.title = title
        self.subtitle = subtitle
        self.submitLabel = submitLabel
        self.fields = fields
        self.quickActions = quickActions
        self.allowEmptySubmit = allowEmptySubmit
        self.usesGrokGoalApi = usesGrokGoalApi
        self.usesGrokBtwApi = usesGrokBtwApi
    }
}

enum BuiltInCommandSubmitPayload: Equatable {
    case promptText(String)
    case grokGoal(actionKind: String, objective: String?, tokenBudget: Int?)
    case grokBtw(question: String)
}

enum BuiltInCommandBuildResult: Equatable {
    case valid(BuiltInCommandSubmitPayload)
    case invalid(String)
}

enum SlashCommandInterceptResult: Equatable {
    case sendAsIs
    case openForm(BuiltInCommandFormSpec, initialValues: [String: String])
}

enum SlashCommandCatalog {
    /// Known built-in command names per agent family based on installed CLI / ACP evidence.
    static func builtinNames(for agentType: String) -> Set<String> {
        switch agentType.lowercased() {
        case "grok":
            return [
                "compact", "always-approve", "yolo", "flush", "dream", "memory", "mem",
                "context", "hooks-trust", "hooks-list", "hooks-add", "hooks-remove", "hooks-untrust",
                "plugins", "plugin", "reload-plugins", "session-info", "status", "info",
                "feedback", "deep-research", "workflow", "goal", "loop", "btw", "plan", "new", "clear",
            ]
        case "codex":
            return [
                "plan", "mcp", "skills", "status", "review", "review-branch", "review-commit",
                "compact", "goal", "rename", "logout",
            ]
        case "antigravity":
            return [
                "compact", "goal", "schedule", "browser", "plan", "grill-me", "teamwork",
                "learn", "boost", "swarm", "btw", "clear", "new", "add-dir", "artifact",
                "agents", "changelog", "permissions", "settings", "config", "help", "fast",
            ]
        default:
            return ["compact", "status", "context", "clear", "goal", "btw"]
        }
    }

    /// Known invocation tokens (`"/name"` or `"$skill"`) for styling in composer and message bubbles.
    static func knownInvocationTokens(
        agentType: String,
        advertised: [AvailableCommandInfo],
        cachedNames: Set<String> = []
    ) -> Set<String> {
        var tokens = Set<String>()
        for name in builtinNames(for: agentType) {
            tokens.insert(normalizedToken(for: name))
        }
        for cmd in advertised {
            let trimmed = cmd.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            tokens.insert(normalizedToken(for: trimmed))
        }
        for name in cachedNames {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            tokens.insert(normalizedToken(for: trimmed))
        }
        return tokens
    }

    static func normalizedToken(for rawName: String) -> String {
        if rawName.hasPrefix("/") || rawName.hasPrefix("$") {
            return rawName
        }
        return "/\(rawName)"
    }

    static func bareCommandName(_ rawName: String) -> String {
        if rawName.hasPrefix("/") || rawName.hasPrefix("$") {
            return String(rawName.dropFirst())
        }
        return rawName
    }

    static func fallbackCommands(for agentType: String) -> [AvailableCommandInfo] {
        switch agentType.lowercased() {
        case "grok":
            return [
                AvailableCommandInfo(name: "session-info", description: "查看当前会话详情（模型、轮次、上下文）"),
                AvailableCommandInfo(name: "context", description: "查看上下文窗口拆分与使用统计"),
                AvailableCommandInfo(name: "compact", description: "压缩对话历史释放上下文空间"),
                AvailableCommandInfo(name: "goal", description: "设定或管理自主目标循环", inputHint: "<objective> [--budget <tokens>] | status | pause | resume | clear"),
                AvailableCommandInfo(name: "btw", description: "发起不打断当前任务的旁问", inputHint: "<question>"),
                AvailableCommandInfo(name: "feedback", description: "发送当前会话反馈", inputHint: "<text>"),
                AvailableCommandInfo(name: "loop", description: "按周期定时执行提示词", inputHint: "[interval] <prompt>"),
                AvailableCommandInfo(name: "deep-research", description: "启动并行深度调研工作流", inputHint: "<query>"),
                AvailableCommandInfo(name: "workflow", description: "运行或管理工作流", inputHint: "<name> [args] | runs | stop <name>"),
                AvailableCommandInfo(name: "plugins", description: "管理插件", inputHint: "list | reload | add <path>"),
                AvailableCommandInfo(name: "hooks-list", description: "查看当前会话已加载的 hooks"),
                AvailableCommandInfo(name: "flush", description: "立即将记忆刷盘"),
                AvailableCommandInfo(name: "dream", description: "执行记忆整理归并"),
            ]
        case "codex":
            return [
                AvailableCommandInfo(name: "status", description: "查看会话配置、Token 与限额状态"),
                AvailableCommandInfo(name: "compact", description: "总结压缩上下文"),
                AvailableCommandInfo(name: "goal", description: "设定或管理自主目标", inputHint: "[<objective>|clear|pause|resume]"),
                AvailableCommandInfo(name: "review", description: "审查未提交改动或自定义审查", inputHint: "optional review instructions"),
                AvailableCommandInfo(name: "review-branch", description: "相对目标分支审查变更", inputHint: "branch name"),
                AvailableCommandInfo(name: "review-commit", description: "审查指定提交", inputHint: "commit sha"),
                AvailableCommandInfo(name: "rename", description: "重命名当前会话", inputHint: "new name"),
                AvailableCommandInfo(name: "mcp", description: "查看 MCP 服务状态或重连", inputHint: "[reconnect]"),
                AvailableCommandInfo(name: "skills", description: "列出可用技能"),
            ]
        case "antigravity":
            return [
                AvailableCommandInfo(name: "compact", description: "压缩总结当前会话上下文", inputHint: "[message]"),
                AvailableCommandInfo(name: "goal", description: "开启持续目标模式直至完成验证", inputHint: "<objective>"),
                AvailableCommandInfo(name: "plan", description: "先制定分步实现方案再动手", inputHint: "[task]"),
                AvailableCommandInfo(name: "grill-me", description: "通过问答对齐设计决策", inputHint: "[task]"),
                AvailableCommandInfo(name: "boost", description: "启用多视角深度思考与严格校验", inputHint: "<task>"),
                AvailableCommandInfo(name: "schedule", description: "设置定时或周期触发任务", inputHint: "<when> <task>"),
                AvailableCommandInfo(name: "browser", description: "委派浏览器子代理执行网页任务", inputHint: "<task>"),
                AvailableCommandInfo(name: "btw", description: "发起不打断主流程的旁问", inputHint: "<query>"),
                AvailableCommandInfo(name: "learn", description: "将本轮纠偏与经验沉淀为规则或技能"),
                AvailableCommandInfo(name: "teamwork", description: "启动多智能体协作团队", inputHint: "<task>"),
                AvailableCommandInfo(name: "swarm", description: "启动 Swarm 协作编排", inputHint: "<task>"),
            ]
        default:
            return [
                AvailableCommandInfo(name: "compact", description: "压缩上下文以节省窗口空间"),
                AvailableCommandInfo(name: "context", description: "查看上下文占用与会话状态"),
                AvailableCommandInfo(name: "status", description: "查看当前会话状态"),
                AvailableCommandInfo(name: "goal", description: "设置或管理自主目标循环", inputHint: "<objective>"),
                AvailableCommandInfo(name: "btw", description: "发起不打断当前任务的旁问", inputHint: "<query>"),
            ]
        }
    }

    /// Returns an interactive parameter form spec when a known built-in command requires structured input.
    /// Unknown commands and user skills always return `nil` so they are never swallowed.
    static func formSpec(
        forCommand rawName: String,
        agentType: String,
        isSkill: Bool = false
    ) -> BuiltInCommandFormSpec? {
        guard !isSkill else { return nil }
        guard !rawName.hasPrefix("$") else { return nil }
        let name = bareCommandName(rawName).lowercased()
        let agent = agentType.lowercased()

        switch (agent, name) {
        case ("grok", "goal"):
            return BuiltInCommandFormSpec(
                agentType: "grok",
                commandName: "goal",
                title: "Grok 目标模式 (/goal)",
                subtitle: "设定持续推进的自主目标与可选 Token 预算，或控制已有目标状态。",
                submitLabel: "设定并启动目标",
                fields: [
                    BuiltInCommandField(
                        id: "objective",
                        label: "目标描述",
                        required: true,
                        kind: .text(multiline: true, placeholder: "例如：修复全部回归测试并确保零警告通过")
                    ),
                    BuiltInCommandField(
                        id: "budget",
                        label: "Token 预算（可选）",
                        required: false,
                        kind: .positiveInteger(placeholder: "例如 200000（留空表示不限）")
                    ),
                ],
                quickActions: [
                    BuiltInCommandQuickAction(id: "status", label: "查看状态", systemImage: "info.circle", commandText: "/goal status", goalActionKind: "status"),
                    BuiltInCommandQuickAction(id: "pause", label: "暂停", systemImage: "pause.circle", commandText: "/goal pause", goalActionKind: "pause"),
                    BuiltInCommandQuickAction(id: "resume", label: "继续", systemImage: "play.circle", commandText: "/goal resume", goalActionKind: "resume"),
                    BuiltInCommandQuickAction(id: "clear", label: "清除目标", systemImage: "trash", commandText: "/goal clear", isDestructive: true, goalActionKind: "clear"),
                ],
                usesGrokGoalApi: true
            )

        case ("grok", "feedback"):
            return BuiltInCommandFormSpec(
                agentType: "grok",
                commandName: "feedback",
                title: "发送反馈 (/feedback)",
                subtitle: "提交关于当前会话的问题说明或建议。",
                submitLabel: "提交反馈",
                fields: [
                    BuiltInCommandField(
                        id: "text",
                        label: "反馈内容",
                        required: true,
                        kind: .text(multiline: true, placeholder: "描述遇到的问题或改进建议…")
                    ),
                ]
            )

        case ("grok", "loop"):
            return BuiltInCommandFormSpec(
                agentType: "grok",
                commandName: "loop",
                title: "定时循环 (/loop)",
                subtitle: "按指定间隔周期性执行提示词（最低 60s，如 10m、30m、1h、1d）。",
                submitLabel: "启动定时循环",
                fields: [
                    BuiltInCommandField(
                        id: "interval",
                        label: "执行间隔（可选）",
                        required: false,
                        kind: .chips(options: ["10m", "30m", "1h", "1d"], placeholder: "例如 30m 或 every 2 hours")
                    ),
                    BuiltInCommandField(
                        id: "prompt",
                        label: "要执行的任务提示",
                        required: true,
                        kind: .text(multiline: true, placeholder: "例如：检查部署状态并汇报异常")
                    ),
                ]
            )

        case ("grok", "deep-research"):
            return BuiltInCommandFormSpec(
                agentType: "grok",
                commandName: "deep-research",
                title: "深度调研 (/deep-research)",
                subtitle: "启动并行子代理交叉核验信息并产出带引用的调研报告。",
                submitLabel: "开始深度调研",
                fields: [
                    BuiltInCommandField(
                        id: "query",
                        label: "调研主题",
                        required: true,
                        kind: .text(multiline: true, placeholder: "输入需要调研的问题或对比主题…")
                    ),
                ]
            )

        case ("grok", "workflow"):
            return BuiltInCommandFormSpec(
                agentType: "grok",
                commandName: "workflow",
                title: "工作流 (/workflow)",
                subtitle: "运行指定工作流，或直接查看/管理当前会话的工作流运行记录。",
                submitLabel: "执行工作流",
                fields: [
                    BuiltInCommandField(
                        id: "name",
                        label: "工作流名称",
                        required: true,
                        kind: .text(multiline: false, placeholder: "例如 review-changes")
                    ),
                    BuiltInCommandField(
                        id: "agentBudget",
                        label: "子代理配额 --agent-budget（可选）",
                        required: false,
                        kind: .positiveInteger(placeholder: "1 ~ 1024，留空使用默认")
                    ),
                    BuiltInCommandField(
                        id: "args",
                        label: "参数（可选，文本或 JSON）",
                        required: false,
                        kind: .text(multiline: true, placeholder: "例如 {\"target\":\"origin/main...HEAD\"}")
                    ),
                ],
                quickActions: [
                    BuiltInCommandQuickAction(id: "runs", label: "查看运行列表", systemImage: "list.bullet.rectangle", commandText: "/workflow runs"),
                ]
            )

        case ("grok", "hooks-add"):
            return BuiltInCommandFormSpec(
                agentType: "grok",
                commandName: "hooks-add",
                title: "添加 Hook (/hooks-add)",
                subtitle: "指定要加载的 hook JSON 文件或目录路径。",
                submitLabel: "添加 Hook",
                fields: [
                    BuiltInCommandField(
                        id: "path",
                        label: "Hook 路径",
                        required: true,
                        kind: .text(multiline: false, placeholder: "~/.grok/hooks/my-hook.json")
                    ),
                ]
            )

        case ("grok", "hooks-remove"):
            return BuiltInCommandFormSpec(
                agentType: "grok",
                commandName: "hooks-remove",
                title: "移除 Hook (/hooks-remove)",
                subtitle: "输入要从当前配置移除的 hook 路径。",
                submitLabel: "移除 Hook",
                fields: [
                    BuiltInCommandField(
                        id: "path",
                        label: "Hook 路径",
                        required: true,
                        kind: .text(multiline: false, placeholder: "~/.grok/hooks/my-hook.json")
                    ),
                ]
            )

        case ("grok", "btw"):
            return BuiltInCommandFormSpec(
                agentType: "grok",
                commandName: "btw",
                title: "旁问 (/btw)",
                subtitle: "不打断当前任务，向 Grok 提出一个支线问题。",
                submitLabel: "发送旁问",
                fields: [
                    BuiltInCommandField(
                        id: "question",
                        label: "旁问内容",
                        required: true,
                        kind: .text(multiline: true, placeholder: "输入想顺便确认的问题…")
                    ),
                ],
                usesGrokBtwApi: true
            )

        case ("codex", "goal"):
            return BuiltInCommandFormSpec(
                agentType: "codex",
                commandName: "goal",
                title: "Codex 目标模式 (/goal)",
                subtitle: "设定持续推进的目标（最多 4000 字），或暂停/继续/清除当前目标。",
                submitLabel: "设定目标",
                fields: [
                    BuiltInCommandField(
                        id: "objective",
                        label: "目标描述",
                        required: true,
                        kind: .text(multiline: true, placeholder: "输入明确的完成目标与验收标准…")
                    ),
                ],
                quickActions: [
                    BuiltInCommandQuickAction(id: "pause", label: "暂停", systemImage: "pause.circle", commandText: "/goal pause"),
                    BuiltInCommandQuickAction(id: "resume", label: "继续", systemImage: "play.circle", commandText: "/goal resume"),
                    BuiltInCommandQuickAction(id: "clear", label: "清除", systemImage: "trash", commandText: "/goal clear", isDestructive: true),
                ]
            )

        case ("codex", "rename"):
            return BuiltInCommandFormSpec(
                agentType: "codex",
                commandName: "rename",
                title: "重命名会话 (/rename)",
                subtitle: "为当前 Codex 会话设置一个新的标题。",
                submitLabel: "保存标题",
                fields: [
                    BuiltInCommandField(
                        id: "name",
                        label: "新会话名称",
                        required: true,
                        kind: .text(multiline: false, placeholder: "输入新标题…")
                    ),
                ]
            )

        case ("codex", "review-branch"):
            return BuiltInCommandFormSpec(
                agentType: "codex",
                commandName: "review-branch",
                title: "按分支代码审查 (/review-branch)",
                subtitle: "相对指定的基线分支审查当前改动。",
                submitLabel: "开始分支审查",
                fields: [
                    BuiltInCommandField(
                        id: "branch",
                        label: "基线分支名",
                        required: true,
                        kind: .text(multiline: false, placeholder: "例如 main 或 origin/main")
                    ),
                ]
            )

        case ("codex", "review-commit"):
            return BuiltInCommandFormSpec(
                agentType: "codex",
                commandName: "review-commit",
                title: "按提交代码审查 (/review-commit)",
                subtitle: "审查指定的 Git Commit SHA。",
                submitLabel: "开始提交审查",
                fields: [
                    BuiltInCommandField(
                        id: "sha",
                        label: "Commit SHA",
                        required: true,
                        kind: .text(multiline: false, placeholder: "例如 HEAD 或 7 位提交哈希")
                    ),
                ]
            )

        case ("codex", "mcp"):
            return BuiltInCommandFormSpec(
                agentType: "codex",
                commandName: "mcp",
                title: "MCP 服务状态 (/mcp)",
                subtitle: "查看当前连接的 MCP 服务状态，或重新加载并重连所有 MCP 服务。",
                submitLabel: "查看 MCP 状态",
                fields: [],
                quickActions: [
                    BuiltInCommandQuickAction(id: "status", label: "查看状态", systemImage: "antenna.radiowaves.left.and.right", commandText: "/mcp"),
                    BuiltInCommandQuickAction(id: "reconnect", label: "重新连接", systemImage: "arrow.clockwise", commandText: "/mcp reconnect"),
                ],
                allowEmptySubmit: true
            )

        case ("antigravity", "goal"):
            return BuiltInCommandFormSpec(
                agentType: "antigravity",
                commandName: "goal",
                title: "Antigravity 目标模式 (/goal)",
                subtitle: "让智能体持续自主推进并完成验证，直到目标达成。",
                submitLabel: "启动目标任务",
                fields: [
                    BuiltInCommandField(
                        id: "objective",
                        label: "目标与验收要求",
                        required: true,
                        kind: .text(multiline: true, placeholder: "描述需要彻底完成的目标及验证方式…")
                    ),
                ]
            )

        case ("antigravity", "schedule"):
            return BuiltInCommandFormSpec(
                agentType: "antigravity",
                commandName: "schedule",
                title: "定时任务 (/schedule)",
                subtitle: "设定一次性提醒或周期计划任务。",
                submitLabel: "创建计划",
                fields: [
                    BuiltInCommandField(
                        id: "when",
                        label: "触发时间 / 周期",
                        required: true,
                        kind: .chips(options: ["10分钟后", "每30分钟", "每天 09:00"], placeholder: "例如 每30分钟 或 10m")
                    ),
                    BuiltInCommandField(
                        id: "task",
                        label: "执行内容",
                        required: true,
                        kind: .text(multiline: true, placeholder: "输入到点后要执行的指令…")
                    ),
                ]
            )

        case ("antigravity", "btw"):
            return BuiltInCommandFormSpec(
                agentType: "antigravity",
                commandName: "btw",
                title: "旁问 (/btw)",
                subtitle: "提出一个不打断主线任务的支线问题。",
                submitLabel: "发送旁问",
                fields: [
                    BuiltInCommandField(
                        id: "query",
                        label: "问题内容",
                        required: true,
                        kind: .text(multiline: true, placeholder: "输入支线问题…")
                    ),
                ]
            )

        case ("antigravity", "add-dir"):
            return BuiltInCommandFormSpec(
                agentType: "antigravity",
                commandName: "add-dir",
                title: "添加工作区目录 (/add-dir)",
                subtitle: "将额外目录路径加入当前工作区上下文。",
                submitLabel: "添加目录",
                fields: [
                    BuiltInCommandField(
                        id: "path",
                        label: "目录路径",
                        required: true,
                        kind: .text(multiline: false, placeholder: "输入绝对或相对目录路径…")
                    ),
                ]
            )

        case ("antigravity", "boost"), ("antigravity", "browser"), ("antigravity", "swarm"), ("antigravity", "teamwork"):
            let titles: [String: (String, String)] = [
                "boost": ("深度思考模式 (/boost)", "启用多视角规划与严格验证来处理复杂任务。"),
                "browser": ("浏览器代理 (/browser)", "委派浏览器子代理执行网页访问与交互验证。"),
                "swarm": ("Swarm 编排 (/swarm)", "拆分并行子任务并由多代理协作完成。"),
                "teamwork": ("团队协作 (/teamwork)", "组建自主协作团队推进大型工程任务。"),
            ]
            let meta = titles[name] ?? ("/\(name)", "输入任务说明后执行。")
            return BuiltInCommandFormSpec(
                agentType: "antigravity",
                commandName: name,
                title: meta.0,
                subtitle: meta.1,
                submitLabel: "发送指令",
                fields: [
                    BuiltInCommandField(
                        id: "task",
                        label: "任务说明",
                        required: true,
                        kind: .text(multiline: true, placeholder: "输入要执行的任务内容…")
                    ),
                ]
            )

        default:
            return nil
        }
    }

    /// Determines whether submitting `rawText` directly should open a parameter form
    /// (ONLY for known parameterized built-in commands sent bare without required args).
    /// Unknown commands, user skills, and commands with args already supplied ALWAYS pass through as-is.
    static func interceptBeforeSend(
        rawText: String,
        agentType: String,
        availableCommands: [AvailableCommandInfo] = []
    ) -> SlashCommandInterceptResult {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return .sendAsIs }
        guard !trimmed.contains("\n") else { return .sendAsIs }
        let parts = trimmed.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
        guard let first = parts.first else { return .sendAsIs }
        let bare = bareCommandName(String(first)).lowercased()
        let rest = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""

        // If args were already typed (e.g., `/goal Fix tests --budget 100000` or `/goal status`), send verbatim!
        guard rest.isEmpty else { return .sendAsIs }

        // If the advertised entry is explicitly marked as a skill, NEVER intercept it.
        if let advertised = availableCommands.first(where: { bareCommandName($0.name).lowercased() == bare }),
           advertised.skill {
            return .sendAsIs
        }

        // Only open the form automatically on bare send when the command requires parameters.
        guard let spec = formSpec(forCommand: bare, agentType: agentType, isSkill: false),
              !spec.allowEmptySubmit,
              spec.fields.contains(where: \.required) else {
            return .sendAsIs
        }
        return .openForm(spec, initialValues: [:])
    }

    /// Validates and builds the command submission payload from form field values.
    static func buildSubmission(
        spec: BuiltInCommandFormSpec,
        values: [String: String]
    ) -> BuiltInCommandBuildResult {
        let value: (String) -> String = { key in
            (values[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        switch (spec.agentType, spec.commandName) {
        case ("grok", "goal"):
            let objective = value("objective")
            if objective.isEmpty {
                return .invalid("请填写目标描述。")
            }
            if objective.count > 4096 {
                return .invalid("目标描述不能超过 4096 个字符。")
            }
            if objective.contains("\n") || objective.contains("\r") {
                return .invalid("Grok 目标描述仅支持单行文本，请移除换行。")
            }
            if ["status", "pause", "resume", "clear"].contains(objective.lowercased()) {
                return .invalid("请使用下方快捷按钮执行 status / pause / resume / clear。")
            }
            if objective.contains("--budget") {
                return .invalid("请在「Token 预算」输入框中填写预算，勿在目标文本中包含 --budget。")
            }
            let budgetRaw = value("budget")
            var parsedBudget: Int? = nil
            if !budgetRaw.isEmpty {
                guard let n = Int(budgetRaw), n > 0 else {
                    return .invalid("Token 预算必须为正整数。")
                }
                parsedBudget = n
            }
            return .valid(.grokGoal(actionKind: "set", objective: objective, tokenBudget: parsedBudget))

        case ("grok", "btw"):
            let question = value("question")
            guard !question.isEmpty else { return .invalid("请输入旁问内容。") }
            return .valid(.grokBtw(question: question))

        case ("grok", "feedback"):
            let text = value("text")
            guard !text.isEmpty else { return .invalid("请输入反馈内容。") }
            return .valid(.promptText("/feedback \(text)"))

        case ("grok", "loop"):
            let prompt = value("prompt")
            guard !prompt.isEmpty else { return .invalid("请输入定时执行的任务提示。") }
            let interval = value("interval")
            if interval.isEmpty {
                return .valid(.promptText("/loop \(prompt)"))
            }
            return .valid(.promptText("/loop \(interval) \(prompt)"))

        case ("grok", "deep-research"):
            let query = value("query")
            guard !query.isEmpty else { return .invalid("请输入调研主题。") }
            return .valid(.promptText("/deep-research \(query)"))

        case ("grok", "workflow"):
            let name = value("name")
            guard !name.isEmpty else { return .invalid("请输入工作流名称。") }
            var tokens = ["/workflow", name]
            let budgetRaw = value("agentBudget")
            if !budgetRaw.isEmpty {
                guard let n = Int(budgetRaw), (1...1024).contains(n) else {
                    return .invalid("子代理配额必须在 1 ~ 1024 之间。")
                }
                tokens.append("--agent-budget")
                tokens.append("\(n)")
            }
            let args = value("args")
            if !args.isEmpty {
                tokens.append(args)
            }
            return .valid(.promptText(tokens.joined(separator: " ")))

        case ("grok", "hooks-add"), ("grok", "hooks-remove"):
            let path = value("path")
            guard !path.isEmpty else { return .invalid("请输入 Hook 文件或目录路径。") }
            return .valid(.promptText("/\(spec.commandName) \(path)"))

        case ("codex", "goal"):
            let objective = value("objective")
            guard !objective.isEmpty else { return .invalid("请填写目标描述。") }
            if objective.count > 4000 {
                return .invalid("Codex 目标描述不能超过 4000 个字符。")
            }
            return .valid(.promptText("/goal \(objective)"))

        case ("codex", "rename"):
            let name = value("name")
            guard !name.isEmpty else { return .invalid("请输入新的会话名称。") }
            return .valid(.promptText("/rename \(name)"))

        case ("codex", "review-branch"):
            let branch = value("branch")
            guard !branch.isEmpty else { return .invalid("请输入基线分支名称。") }
            return .valid(.promptText("/review-branch \(branch)"))

        case ("codex", "review-commit"):
            let sha = value("sha")
            guard !sha.isEmpty else { return .invalid("请输入 Commit SHA。") }
            return .valid(.promptText("/review-commit \(sha)"))

        case ("codex", "mcp"):
            return .valid(.promptText("/mcp"))

        case ("antigravity", "goal"):
            let objective = value("objective")
            guard !objective.isEmpty else { return .invalid("请填写目标描述。") }
            return .valid(.promptText("/goal \(objective)"))

        case ("antigravity", "schedule"):
            let when = value("when")
            let task = value("task")
            guard !when.isEmpty else { return .invalid("请填写触发时间或周期。") }
            guard !task.isEmpty else { return .invalid("请填写要执行的任务内容。") }
            return .valid(.promptText("/schedule \(when) \(task)"))

        case ("antigravity", "btw"):
            let query = value("query")
            guard !query.isEmpty else { return .invalid("请输入旁问内容。") }
            return .valid(.promptText("/btw \(query)"))

        case ("antigravity", "add-dir"):
            let path = value("path")
            guard !path.isEmpty else { return .invalid("请输入要添加的目录路径。") }
            return .valid(.promptText("/add-dir \(path)"))

        case ("antigravity", "boost"), ("antigravity", "browser"), ("antigravity", "swarm"), ("antigravity", "teamwork"):
            let task = value("task")
            guard !task.isEmpty else { return .invalid("请输入任务说明。") }
            return .valid(.promptText("/\(spec.commandName) \(task)"))

        default:
            return .valid(.promptText("/\(spec.commandName)"))
        }
    }
}

// MARK: - Interactive Parameterized Command Sheet

struct BuiltInCommandFormSheet: View {
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    let spec: BuiltInCommandFormSpec
    @State private var fieldValues: [String: String]
    @State private var validationError: String?
    var onSubmit: (BuiltInCommandSubmitPayload) -> Void

    init(
        spec: BuiltInCommandFormSpec,
        initialValues: [String: String] = [:],
        onSubmit: @escaping (BuiltInCommandSubmitPayload) -> Void
    ) {
        self.spec = spec
        var seeded: [String: String] = [:]
        for field in spec.fields {
            seeded[field.id] = initialValues[field.id] ?? field.defaultValue
        }
        self._fieldValues = State(initialValue: seeded)
        self.onSubmit = onSubmit
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: "command")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(MentionStyle.swiftUIColor(for: .invocation(prefix: "/", slug: spec.commandName), isDark: palette.appearance != .paper))
                        Text("/\(spec.commandName)")
                            .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(MentionStyle.swiftUIColor(for: .invocation(prefix: "/", slug: spec.commandName), isDark: palette.appearance != .paper))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(palette.elevated, in: Capsule())

                    Text(spec.subtitle)
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)

                    ForEach(spec.fields) { field in
                        fieldView(field)
                    }

                    if let error = validationError {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 12))
                            Text(error)
                                .font(CodegTheme.caption)
                        }
                        .foregroundStyle(palette.destructive)
                    }

                    if !spec.fields.isEmpty || spec.allowEmptySubmit {
                        Button {
                            submitPrimary()
                        } label: {
                            Text(spec.submitLabel)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(palette.accentForeground)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(palette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(CodegButtonStyle())
                    }

                    if !spec.quickActions.isEmpty {
                        Divider().overlay(palette.border)
                        Text("快捷控制")
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.textSecondary)
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            ForEach(spec.quickActions) { action in
                                Button {
                                    if spec.usesGrokGoalApi, let kind = action.goalActionKind {
                                        onSubmit(.grokGoal(actionKind: kind, objective: nil, tokenBudget: nil))
                                    } else {
                                        onSubmit(.promptText(action.commandText))
                                    }
                                    dismiss()
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: action.systemImage)
                                            .font(.system(size: 13, weight: .medium))
                                        Text(action.label)
                                            .font(CodegTheme.caption.weight(.semibold))
                                    }
                                    .foregroundStyle(action.isDestructive ? palette.destructive : palette.text)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(
                                        action.isDestructive ? palette.destructive.opacity(0.12) : palette.elevated,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(action.isDestructive ? palette.destructive.opacity(0.32) : palette.border, lineWidth: 0.5)
                                    )
                                }
                                .buttonStyle(CodegButtonStyle())
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(palette.sheetBackground.ignoresSafeArea())
            .navigationTitle(spec.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private func fieldView(_ field: BuiltInCommandField) -> some View {
        let binding = Binding<String>(
            get: { fieldValues[field.id] ?? "" },
            set: { next in
                fieldValues[field.id] = next
                if validationError != nil { validationError = nil }
            }
        )
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(field.label)
                    .font(CodegTheme.caption.weight(.semibold))
                    .foregroundStyle(palette.textSecondary)
                if field.required {
                    Text("*")
                        .font(CodegTheme.caption.weight(.bold))
                        .foregroundStyle(palette.destructive)
                }
            }

            switch field.kind {
            case .text(let multiline, let placeholder):
                if multiline {
                    ZStack(alignment: .topLeading) {
                        if binding.wrappedValue.isEmpty {
                            Text(placeholder)
                                .font(.system(size: 14.5))
                                .foregroundStyle(palette.textTertiary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 16)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: binding)
                            .font(.system(size: 14.5))
                            .foregroundStyle(palette.text)
                            .scrollContentBackground(.hidden)
                            .padding(8)
                            .frame(minHeight: 92)
                    }
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                } else {
                    TextField(placeholder, text: binding)
                        .font(.system(size: 14.5))
                        .foregroundStyle(palette.text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12)
                        .frame(height: 42)
                        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                }

            case .positiveInteger(let placeholder):
                TextField(placeholder, text: binding)
                    .keyboardType(.numberPad)
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundStyle(palette.text)
                    .padding(.horizontal, 12)
                    .frame(height: 42)
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.5))

            case .segmented(let options):
                HStack(spacing: 6) {
                    ForEach(options, id: \.self) { opt in
                        let selected = binding.wrappedValue == opt
                        Button {
                            binding.wrappedValue = opt
                        } label: {
                            Text(opt)
                                .font(CodegTheme.caption.weight(selected ? .semibold : .medium))
                                .foregroundStyle(selected ? palette.accent : palette.textSecondary)
                                .padding(.horizontal, 10)
                                .frame(height: 32)
                                .background(selected ? palette.accentSoft : palette.elevated, in: Capsule())
                        }
                        .buttonStyle(CodegButtonStyle())
                    }
                }

            case .chips(let options, let placeholder):
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(options, id: \.self) { opt in
                            let selected = binding.wrappedValue == opt
                            Button {
                                binding.wrappedValue = opt
                            } label: {
                                Text(opt)
                                    .font(CodegTheme.micro.weight(selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? palette.accent : palette.textSecondary)
                                    .padding(.horizontal, 10)
                                    .frame(height: 28)
                                    .background(selected ? palette.accentSoft : palette.elevated, in: Capsule())
                                    .overlay(Capsule().stroke(selected ? palette.accent.opacity(0.4) : palette.border, lineWidth: 0.5))
                            }
                            .buttonStyle(CodegButtonStyle())
                        }
                    }
                }
                TextField(placeholder, text: binding)
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundStyle(palette.text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.5))
            }
        }
    }

    private func submitPrimary() {
        switch SlashCommandCatalog.buildSubmission(spec: spec, values: fieldValues) {
        case .valid(let payload):
            onSubmit(payload)
            dismiss()
        case .invalid(let message):
            validationError = message
        }
    }
}
