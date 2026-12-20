import SwiftUI

// MARK: - Slash Command Panel ("/")

struct SlashCommandPanel: View {
    @Environment(\.codegPalette) private var palette
    let commands: [AvailableCommandInfo]
    let query: String
    var onSelect: (AvailableCommandInfo) -> Void

    private var filtered: [AvailableCommandInfo] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = commands.isEmpty ? Self.fallbackCommands : commands
        guard !needle.isEmpty else { return base }
        return base.filter {
            $0.name.lowercased().contains(needle) || $0.description.lowercased().contains(needle)
        }
    }

    var body: some View {
        if !filtered.isEmpty {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(filtered.prefix(12).enumerated()), id: \.element.id) { idx, cmd in
                        let displayName = cmd.name.hasPrefix("/") ? cmd.name : "/\(cmd.name)"
                        Button {
                            onSelect(cmd)
                        } label: {
                            HStack(spacing: 8) {
                                Text(displayName)
                                    .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(palette.text)
                                    .fixedSize(horizontal: true, vertical: false)
                                if let hint = cmd.inputHint, !hint.isEmpty {
                                    Text(hint)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(palette.textTertiary)
                                        .lineLimit(1)
                                }
                                Text(cmd.description)
                                    .font(CodegTheme.caption)
                                    .foregroundStyle(palette.textSecondary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(CodegButtonStyle())
                        if idx < min(filtered.count, 12) - 1 {
                            Divider().overlay(palette.border.opacity(0.6))
                        }
                    }
                }
            }
            .frame(maxHeight: 220)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(palette.borderStrong, lineWidth: 0.7)
            )
            .shadow(color: .black.opacity(0.25), radius: 12, y: -4)
        }
    }

    static let fallbackCommands: [AvailableCommandInfo] = [
        AvailableCommandInfo(name: "compact", description: "压缩上下文以节省窗口空间"),
        AvailableCommandInfo(name: "context", description: "查看上下文占用与会话状态"),
        AvailableCommandInfo(name: "clear", description: "清空当前会话上下文"),
        AvailableCommandInfo(name: "goal", description: "设置或管理自主目标循环", inputHint: "status|clear"),
        AvailableCommandInfo(name: "btw", description: "发起不打断当前任务的旁问", inputHint: "问题"),
    ]
}

// MARK: - Mention Panel ("@")

enum MentionCategory: String, CaseIterable, Identifiable {
    case agents = "智能体"
    case assistants = "助手"
    case files = "文件"
    case sessions = "会话"
    case commits = "提交"

    var id: String { rawValue }
}

struct MentionSuggestionPanel: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette

    let query: String
    let workspaceRoot: String?
    let workspaceFiles: [WorkspaceFileEntry]
    let gitCommits: [GitLogEntry]
    @Binding var selectedCategory: MentionCategory
    var onInsert: (String) -> Void

    private var needle: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var filteredAgents: [AcpAgentInfo] {
        let enabled = model.agents.filter(\.enabled).sorted { $0.sortOrder < $1.sortOrder }
        guard !needle.isEmpty else { return enabled }
        return enabled.filter {
            $0.name.lowercased().contains(needle) || $0.agentType.lowercased().contains(needle)
        }
    }

    private var filteredAssistants: [AssistantInfo] {
        let enabled = model.assistants.filter(\.enabled)
        guard !needle.isEmpty else { return enabled }
        return enabled.filter {
            $0.name.lowercased().contains(needle) || $0.description.lowercased().contains(needle)
        }
    }

    private var filteredFiles: [WorkspaceFileEntry] {
        let files = workspaceFiles.filter { $0.kind != "dir" && $0.kind != "directory" }
        guard !needle.isEmpty else { return Array(files.prefix(50)) }
        return Array(files.filter { $0.path.lowercased().contains(needle) || $0.name.lowercased().contains(needle) }.prefix(50))
    }

    private var filteredSessions: [DbConversationSummary] {
        let list = model.conversations
        guard !needle.isEmpty else { return Array(list.prefix(50)) }
        return Array(list.filter {
            ($0.title ?? "").lowercased().contains(needle) || "#\($0.id)".contains(needle)
        }.prefix(50))
    }

    private var filteredCommits: [GitLogEntry] {
        guard !needle.isEmpty else { return Array(gitCommits.prefix(50)) }
        return Array(gitCommits.filter {
            $0.message.lowercased().contains(needle) || $0.hash.lowercased().contains(needle)
        }.prefix(50))
    }

    private func badgeCount(_ category: MentionCategory) -> Int {
        switch category {
        case .agents: return filteredAgents.count
        case .assistants: return filteredAssistants.count
        case .files: return filteredFiles.count
        case .sessions: return filteredSessions.count
        case .commits: return filteredCommits.count
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(MentionCategory.allCases) { cat in
                        let selected = selectedCategory == cat
                        let count = badgeCount(cat)
                        Button {
                            selectedCategory = cat
                        } label: {
                            HStack(spacing: 4) {
                                Text(cat.rawValue)
                                    .font(CodegTheme.caption.weight(selected ? .semibold : .medium))
                                if count > 0 {
                                    Text("\(count)")
                                        .font(.system(size: 10, weight: .semibold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(palette.elevated, in: Capsule())
                                }
                            }
                            .foregroundStyle(selected ? palette.text : palette.textSecondary)
                            .padding(.horizontal, 9)
                            .frame(height: 28)
                            .background(selected ? palette.elevated : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(CodegButtonStyle())
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            Divider().overlay(palette.border)

            ScrollView {
                VStack(spacing: 0) {
                    switch selectedCategory {
                    case .agents:
                        if filteredAgents.isEmpty {
                            emptyRow("无匹配的已启用智能体")
                        } else {
                            ForEach(filteredAgents) { agent in
                                let label = agent.name.isEmpty ? agent.agentType : agent.name
                                agentMentionRow(
                                    agentType: agent.agentType,
                                    title: label,
                                    subtitle: agent.description ?? agent.agentType
                                ) {
                                    onInsert("[@\(label)](codeg://agent/\(agent.agentType)) ")
                                }
                            }
                        }
                    case .assistants:
                        if filteredAssistants.isEmpty {
                            emptyRow("暂无已启用的助手")
                        } else {
                            ForEach(filteredAssistants) { bot in
                                mentionRow(
                                    icon: "person.crop.circle",
                                    title: bot.name,
                                    subtitle: bot.description.isEmpty ? model.agentDisplayName(bot.agentType) : bot.description
                                ) {
                                    onInsert("[@\(bot.name)](codeg://bot/\(bot.uid)) ")
                                }
                            }
                        }
                    case .files:
                        if filteredFiles.isEmpty {
                            emptyRow(workspaceRoot == nil ? "聊天模式下无工作区文件" : "无匹配文件")
                        } else {
                            ForEach(filteredFiles) { file in
                                mentionRow(
                                    icon: "doc.text",
                                    title: file.name,
                                    subtitle: file.path
                                ) {
                                    if let root = workspaceRoot {
                                        let sep = root.contains("\\") ? "\\" : "/"
                                        let full = root.hasSuffix(sep) ? root + file.path : root + sep + file.path
                                        onInsert("[\(file.name)](\(PromptBlocks.fileURI(full))) ")
                                    } else {
                                        onInsert("`\(file.path)` ")
                                    }
                                }
                            }
                        }
                    case .sessions:
                        if filteredSessions.isEmpty {
                            emptyRow("无匹配会话")
                        } else {
                            ForEach(filteredSessions) { conv in
                                let title = (conv.title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "会话 #\(conv.id)"
                                mentionRow(
                                    icon: "bubble.left.and.bubble.right",
                                    title: title,
                                    subtitle: "#\(conv.id) · \(model.agentDisplayName(conv.agentType))"
                                ) {
                                    onInsert("[\(title)](codeg://session/\(conv.id)) ")
                                }
                            }
                        }
                    case .commits:
                        if filteredCommits.isEmpty {
                            emptyRow(workspaceRoot == nil ? "聊天模式下无 Git 提交" : "无匹配提交")
                        } else {
                            ForEach(filteredCommits) { entry in
                                let short = String(entry.hash.prefix(7))
                                mentionRow(
                                    icon: "clock.arrow.circlepath",
                                    title: entry.message,
                                    subtitle: "\(short) · \(entry.author)"
                                ) {
                                    onInsert("commit `\(short)` (\(entry.message)) ")
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 200)
        }
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(palette.borderStrong, lineWidth: 0.7)
        )
        .shadow(color: .black.opacity(0.25), radius: 12, y: -4)
    }

    private func agentMentionRow(agentType: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                DesktopAgentIcon(agent: agentType, size: 15)
                    .foregroundStyle(palette.text)
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(CodegButtonStyle())
    }

    private func mentionRow(icon: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.accent)
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(CodegButtonStyle())
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(CodegTheme.caption)
            .foregroundStyle(palette.textTertiary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
    }
}

// MARK: - Keysmith Rewrite Hit Preview Panel

struct KeysmithRewritePreviewCard: View {
    @Environment(\.codegPalette) private var palette
    let hits: [KsRewriteHit]
    let skipped: Set<String>
    var onToggleHit: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text("KS 替换命中 \(hits.count - skipped.intersection(Set(hits.map(\.from))).count)/\(hits.count)")
                    .font(CodegTheme.micro.weight(.semibold))
                    .foregroundStyle(palette.accent)
                Spacer()
                Text("点击单项可临时跳过")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textTertiary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(hits) { hit in
                        let isSkipped = skipped.contains(hit.from)
                        Button {
                            onToggleHit(hit.from)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: isSkipped ? "circle" : "checkmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(isSkipped ? palette.textTertiary : palette.accent)
                                Text(hit.from)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .strikethrough(isSkipped)
                                    .foregroundStyle(isSkipped ? palette.textTertiary : palette.textSecondary)
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 9))
                                    .foregroundStyle(palette.textTertiary)
                                Text(hit.to)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(isSkipped ? palette.textTertiary : palette.text)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                isSkipped ? palette.elevated : palette.accentSoft,
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().stroke(isSkipped ? palette.border : palette.accent.opacity(0.35), lineWidth: 0.5)
                            )
                        }
                        .buttonStyle(CodegButtonStyle())
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(palette.accent.opacity(0.3), lineWidth: 0.6)
        )
    }
}

// MARK: - Side Question ("旁问") & Goal Control ("目标") Sheets

struct SideQuestionSheet: View {
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    var onSubmit: (String) -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("向当前智能体快速旁问，不打断主对话流与正在运行的回合。")
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.textSecondary)
                TextEditor(text: $question)
                    .font(.system(size: 15))
                    .foregroundStyle(palette.text)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(minHeight: 110)
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))

                Button {
                    let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    onSubmit(trimmed)
                    dismiss()
                } label: {
                    Text("发送旁问")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.accentForeground)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(
                            question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? palette.elevated : palette.accent,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                }
                .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .buttonStyle(CodegButtonStyle())
                Spacer()
            }
            .padding(16)
            .background(palette.sheetBackground.ignoresSafeArea())
            .navigationTitle("旁问 (/btw)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

struct GoalControlSheet: View {
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var objective = ""
    @State private var tokenBudgetText = ""
    var onAction: (_ kind: String, _ objective: String?, _ budget: Int?) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("设定持续目标后，智能体将围绕目标自主规划推进，直到达成或手动暂停/清除。")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("目标描述")
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.textSecondary)
                        TextEditor(text: $objective)
                            .font(.system(size: 14.5))
                            .foregroundStyle(palette.text)
                            .scrollContentBackground(.hidden)
                            .padding(10)
                            .frame(minHeight: 96)
                            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Token 预算（可选）")
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.textSecondary)
                        TextField("例如 200000（留空不限）", text: $tokenBudgetText)
                            .keyboardType(.numberPad)
                            .font(.system(size: 14, design: .monospaced))
                            .foregroundStyle(palette.text)
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                    }

                    Button {
                        let trimmed = objective.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        let budget = Int(tokenBudgetText.trimmingCharacters(in: .whitespacesAndNewlines))
                        onAction("set", trimmed, budget)
                        dismiss()
                    } label: {
                        Text("设定并启动目标")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.accentForeground)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(
                                objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? palette.elevated : palette.accent,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                    }
                    .disabled(objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .buttonStyle(CodegButtonStyle())

                    Divider().overlay(palette.border)

                    Text("目标控制")
                        .font(CodegTheme.caption.weight(.semibold))
                        .foregroundStyle(palette.textSecondary)

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        goalQuickButton("查看状态", icon: "info.circle", color: palette.text) {
                            onAction("status", nil, nil)
                            dismiss()
                        }
                        goalQuickButton("暂停目标", icon: "pause.circle", color: palette.warning) {
                            onAction("pause", nil, nil)
                            dismiss()
                        }
                        goalQuickButton("恢复目标", icon: "play.circle", color: palette.success) {
                            onAction("resume", nil, nil)
                            dismiss()
                        }
                        goalQuickButton("清除目标", icon: "trash", color: palette.destructive) {
                            onAction("clear", nil, nil)
                            dismiss()
                        }
                    }
                }
                .padding(16)
            }
            .background(palette.sheetBackground.ignoresSafeArea())
            .navigationTitle("目标模式 (/goal)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func goalQuickButton(_ title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(CodegTheme.caption.weight(.semibold))
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, minHeight: 38)
                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.5))
        }
        .buttonStyle(CodegButtonStyle())
    }
}
