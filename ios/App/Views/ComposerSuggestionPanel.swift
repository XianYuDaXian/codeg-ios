import SwiftUI

// MARK: - Dynamic Layout Budget for Suggestion Panels ("@" / "/")

/// Computes non-crushing heights for the suggestion panel and composer input under
/// keyboard + long text + attachments so the suggestion list always stays usable and scrollable.
struct ComposerSuggestionLayout: Equatable {
    static let defaultMaxInputHeight: CGFloat = 132
    static let minInputHeight: CGFloat = 34
    static let mentionHeaderHeight: CGFloat = 42

    let panelListMinHeight: CGFloat
    let panelListMaxHeight: CGFloat
    let maxInputHeight: CGFloat
    let compactAttachments: Bool
    let hideSecondaryRows: Bool
    let hideAttachments: Bool

    static func compute(
        viewportHeight: CGFloat,
        suggestionActive: Bool,
        hasAttachments: Bool,
        hasQuote: Bool,
        hasBackgroundTasks: Bool,
        hasAuxiliaryBanners: Bool = false
    ) -> ComposerSuggestionLayout {
        guard suggestionActive else {
            return ComposerSuggestionLayout(
                panelListMinHeight: 0,
                panelListMaxHeight: 200,
                maxInputHeight: defaultMaxInputHeight,
                compactAttachments: false,
                hideSecondaryRows: false,
                hideAttachments: false
            )
        }

        // Fallback if viewport hasn't been measured yet
        let usableViewport = viewportHeight > 120 ? viewportHeight : 380

        // Non-input chrome: bottomBar padding + parameterStrip + inputCard padding + action row + context usage bar
        var fixedChrome: CGFloat = 136
        if hasQuote { fixedChrome += 48 }
        if hasBackgroundTasks { fixedChrome += 34 }
        if hasAuxiliaryBanners { fixedChrome += 28 }

        // Check whether normal attachments + full input still leave comfortable room (>= 156pt list)
        let normalAttachHeight: CGFloat = hasAttachments ? 72 : 0
        let compactAttachHeight: CGFloat = hasAttachments ? 34 : 0
        // While picking a reference, give its list priority over the parameter and preview rows.
        let hideSecondaryRows = usableViewport - fixedChrome - compactAttachHeight - mentionHeaderHeight - 10 < 176
        if hideSecondaryRows { fixedChrome = 98 + (hasAuxiliaryBanners ? 28 : 0) }
        let spaceWithNormalChrome = usableViewport - fixedChrome - normalAttachHeight - mentionHeaderHeight - 10
        let compactAttachments = hasAttachments && (spaceWithNormalChrome - defaultMaxInputHeight < 156)
        let hideAttachments = hasAttachments && usableViewport - fixedChrome - compactAttachHeight - mentionHeaderHeight - 10 < 120
        let attachHeight = hideAttachments ? 0 : (compactAttachments ? compactAttachHeight : normalAttachHeight)

        let availableForInputAndList = max(120, usableViewport - fixedChrome - attachHeight - mentionHeaderHeight - 10)

        // Guarantee at least ~3 rows of scrollable suggestion list (120pt when possible, >= 84pt on very small screens)
        let desiredMinList = min(128, availableForInputAndList - minInputHeight)
        let maxInputBudget = max(minInputHeight, min(defaultMaxInputHeight, availableForInputAndList - desiredMinList))
        let listMax = max(desiredMinList, min(220, availableForInputAndList - maxInputBudget))
        let listMin = min(desiredMinList, listMax)

        return ComposerSuggestionLayout(
            panelListMinHeight: listMin,
            panelListMaxHeight: listMax,
            maxInputHeight: maxInputBudget,
            compactAttachments: compactAttachments,
            hideSecondaryRows: hideSecondaryRows,
            hideAttachments: hideAttachments
        )
    }
}

// MARK: - Slash Command Panel ("/")

struct SlashCommandPanel: View {
    @Environment(\.codegPalette) private var palette
    let commands: [AvailableCommandInfo]
    let query: String
    var agentType: String = "grok"
    var trigger: Character = "/"
    var listMinHeight: CGFloat = 0
    var listMaxHeight: CGFloat = 220
    var onSelect: (AvailableCommandInfo) -> Void

    private var isDark: Bool { palette.appearance != .paper }

    private var invocationAccent: Color {
        MentionStyle.swiftUIColor(for: .invocation(prefix: String(trigger), slug: ""), isDark: isDark)
    }

    private var filtered: [AvailableCommandInfo] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = commands.isEmpty ? SlashCommandCatalog.fallbackCommands(for: agentType) : commands
        let scoped: [AvailableCommandInfo]
        if trigger == "$" {
            let dollarOnly = base.filter { $0.name.hasPrefix("$") || $0.skill }
            scoped = dollarOnly.isEmpty ? base : dollarOnly
        } else {
            scoped = base
        }
        guard !needle.isEmpty else { return scoped }
        return scoped.filter {
            SlashCommandCatalog.bareCommandName($0.name).lowercased().contains(needle)
                || $0.name.lowercased().contains(needle)
                || $0.description.lowercased().contains(needle)
        }
    }

    var body: some View {
        if !filtered.isEmpty {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(filtered.prefix(20).enumerated()), id: \.element.id) { idx, cmd in
                        let slug = SlashCommandCatalog.bareCommandName(cmd.name)
                        let hasForm = SlashCommandCatalog.formSpec(forCommand: cmd.name, agentType: agentType, isSkill: cmd.skill) != nil
                        let isSkillItem = cmd.skill || cmd.name.hasPrefix("$")
                        Button {
                            onSelect(cmd)
                        } label: {
                            HStack(spacing: 8) {
                                HStack(spacing: 4) {
                                    Image(systemName: "command")
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(slug)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .foregroundStyle(invocationAccent)

                                if let hint = cmd.inputHint, !hint.isEmpty {
                                    Text(hint)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(palette.textTertiary)
                                        .lineLimit(1)
                                }

                                Text(cmd.description)
                                    .font(CodegTheme.caption)
                                    .foregroundStyle(palette.textSecondary)
                                    .lineLimit(1)

                                Spacer(minLength: 4)

                                if isSkillItem {
                                    Text("技能")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(invocationAccent)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(invocationAccent.opacity(isDark ? 0.16 : 0.11), in: Capsule())
                                } else if hasForm {
                                    Text("填参")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(palette.accent)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(palette.accentSoft, in: Capsule())
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(CodegButtonStyle())
                        if idx < min(filtered.count, 20) - 1 {
                            Divider().overlay(palette.border.opacity(0.6))
                        }
                    }
                }
            }
            .frame(minHeight: listMinHeight, maxHeight: max(listMinHeight, listMaxHeight))
            .layoutPriority(1)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(palette.borderStrong, lineWidth: 0.7)
            )
            .shadow(color: .black.opacity(0.25), radius: 12, y: -4)
        }
    }

    static let fallbackCommands: [AvailableCommandInfo] = SlashCommandCatalog.fallbackCommands(for: "grok")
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

/// Canonical markdown escaping for inline reference mentions (mirrors Web `composer/reference-text.ts`).
enum MentionMarkdown {
    private static let escapableChars = CharacterSet(charactersIn: "\\`*_~[]()<>")

    static func collapseNewlines(_ text: String) -> String {
        text.replacingOccurrences(of: "\\s*[\\r\\n]+\\s*", with: " ", options: .regularExpression)
    }

    static func escapeLabel(_ text: String) -> String {
        let flat = collapseNewlines(text)
        var out = ""
        out.reserveCapacity(flat.count)
        for scalar in flat.unicodeScalars {
            if escapableChars.contains(scalar) {
                out.append("\\")
            }
            out.unicodeScalars.append(scalar)
        }
        return out
    }

    static func escapeLinkDestination(_ uri: String) -> String {
        let cleaned = uri.replacingOccurrences(of: "[\\r\\n]+", with: "", options: .regularExpression)
        let needsAngles = cleaned.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "()<>\\"))) != nil
        guard needsAngles else { return cleaned }
        var out = "<"
        for ch in cleaned {
            if ch == "\\" || ch == "<" || ch == ">" {
                out.append("\\")
            }
            out.append(ch)
        }
        out.append(">")
        return out
    }

    static func referenceLink(label: String, uri: String, prefixAt: Bool) -> String {
        let escapedLabel = escapeLabel(label)
        let escapedURI = escapeLinkDestination(uri)
        return prefixAt ? "[@\(escapedLabel)](\(escapedURI))" : "[\(escapedLabel)](\(escapedURI))"
    }
}

/// Adapted personal assistant row for the `@` mention panel (mirrors Web `use-reference-search.ts:167-199` & `adapters.ts:88-112`).
struct MentionAssistantSuggestion: Identifiable, Equatable {
    let uid: String
    let botId: Int
    let isPrimary: Bool
    let label: String
    let subtitle: String
    let uri: String
    let workAgentType: String
    let searchableKeywords: String

    var id: String { uid }

    var markdownInsertion: String {
        "\(MentionMarkdown.referenceLink(label: label, uri: uri, prefixAt: true)) "
    }
}

/// Pure resolver for mentionable personal assistants: filters by `uid`, `!roster.hidden`,
/// `excludeAssistantUid`, and enabled `work_agent_type`, sorts primary first then `roster.sortOrder` then `id`,
/// and emits `codeg://bot/<uid>` routing URIs.
enum MentionAssistantResolver {
    static func resolve(
        roster: [PersonalAgentRosterEntry],
        agents: [AcpAgentInfo],
        query: String,
        excludeAssistantUid: String? = nil,
        primaryFallbackName: String = "个人助手",
        agentDisplayName: (String) -> String
    ) -> [MentionAssistantSuggestion] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let enabledAgents = Set(agents.filter(\.enabled).map(\.agentType))

        let eligible = roster.filter { entry in
            guard let uid = entry.uid?.trimmingCharacters(in: .whitespacesAndNewlines), !uid.isEmpty else {
                return false
            }
            if let exclude = excludeAssistantUid, !exclude.isEmpty, uid == exclude {
                return false
            }
            guard !entry.roster.hidden else { return false }
            guard let workAgent = entry.workAgentType?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !workAgent.isEmpty else {
                return false
            }
            return enabledAgents.contains(workAgent)
        }

        let sorted = eligible.sorted { lhs, rhs in
            if lhs.isPrimary != rhs.isPrimary {
                return lhs.isPrimary && !rhs.isPrimary
            }
            if lhs.roster.sortOrder != rhs.roster.sortOrder {
                return lhs.roster.sortOrder < rhs.roster.sortOrder
            }
            return lhs.id < rhs.id
        }

        let adapted: [MentionAssistantSuggestion] = sorted.compactMap { entry in
            guard let uid = entry.uid?.trimmingCharacters(in: .whitespacesAndNewlines), !uid.isEmpty,
                  let workAgent = entry.workAgentType?.trimmingCharacters(in: .whitespacesAndNewlines), !workAgent.isEmpty else {
                return nil
            }
            let trimmedName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = trimmedName.isEmpty ? (entry.isPrimary ? primaryFallbackName : "#\(entry.id)") : trimmedName
            let agentLabel = agentDisplayName(workAgent)
            let cleanedPersona: String = {
                guard !entry.personaUnwritten else { return "" }
                return entry.persona
                    .replacingOccurrences(of: "^\\s*#+\\s*", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }()
            let subtitle = cleanedPersona.isEmpty ? agentLabel : cleanedPersona
            let keywords = "\(agentLabel) \(workAgent)"
            return MentionAssistantSuggestion(
                uid: uid,
                botId: entry.id,
                isPrimary: entry.isPrimary,
                label: label,
                subtitle: subtitle,
                uri: "codeg://bot/\(uid)",
                workAgentType: workAgent,
                searchableKeywords: keywords
            )
        }

        guard !needle.isEmpty else { return Array(adapted.prefix(50)) }
        return Array(adapted.filter { item in
            item.label.lowercased().contains(needle)
                || item.uid.lowercased().contains(needle)
                || item.subtitle.lowercased().contains(needle)
                || item.searchableKeywords.lowercased().contains(needle)
        }.prefix(50))
    }
}

struct MentionSuggestionPanel: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette

    let query: String
    let workspaceRoot: String?
    let workspaceFiles: [WorkspaceFileEntry]
    let gitCommits: [GitLogEntry]
    var excludeAssistantUid: String? = nil
    var listMaxHeight: CGFloat = 200
    var listMinHeight: CGFloat = 0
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

    private var filteredAssistants: [MentionAssistantSuggestion] {
        MentionAssistantResolver.resolve(
            roster: model.personalBots,
            agents: model.agents,
            query: query,
            excludeAssistantUid: excludeAssistantUid,
            agentDisplayName: { model.agentDisplayName($0) }
        )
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
                                    let md = MentionMarkdown.referenceLink(
                                        label: label,
                                        uri: "codeg://agent/\(agent.agentType)",
                                        prefixAt: true
                                    )
                                    onInsert("\(md) ")
                                }
                            }
                        }
                    case .assistants:
                        if filteredAssistants.isEmpty {
                            emptyRow(needle.isEmpty ? "暂无已启用的助手" : "无匹配的助手")
                        } else {
                            ForEach(filteredAssistants) { bot in
                                mentionRow(
                                    icon: bot.isPrimary ? "person.crop.circle.badge.checkmark" : "person.crop.circle",
                                    title: bot.label,
                                    subtitle: bot.subtitle
                                ) {
                                    onInsert(bot.markdownInsertion)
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
            .frame(minHeight: listMinHeight, maxHeight: max(listMinHeight, listMaxHeight))
            .layoutPriority(1)
        }
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(palette.borderStrong, lineWidth: 0.7)
        )
        .shadow(color: .black.opacity(0.25), radius: 12, y: -4)
        .task {
            await model.refreshPersonalBots()
        }
        .onChange(of: selectedCategory) { _, next in
            if next == .assistants {
                Task { await model.refreshPersonalBots() }
            }
        }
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
    let selected: Set<String>
    var onToggleHit: (String) -> Void
    var onInspectHit: (KsRewriteHit) -> Void

    private var candidates: [KsRewriteCandidate] {
        KeysmithRewriteEngine.candidates(from: hits)
    }

    private var selectedCount: Int {
        candidates.filter { selected.contains($0.from) }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(selectedCount > 0 ? palette.accent : palette.textSecondary)
                Text(selectedCount > 0
                     ? "KS 替换已启用 \(selectedCount)/\(candidates.count)"
                     : "KS 命中 \(candidates.count) 项 · 点选启用替换")
                    .font(CodegTheme.micro.weight(.semibold))
                    .foregroundStyle(selectedCount > 0 ? palette.accent : palette.textSecondary)
                Spacer()
                Text("未选保持原文")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textTertiary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(candidates) { item in
                        let isSelected = selected.contains(item.from)
                        HStack(spacing: 0) {
                            Button {
                                onToggleHit(item.from)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(isSelected ? palette.accent : palette.textTertiary)
                                    Text(item.from)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .underline(isSelected, pattern: .dash, color: palette.accent)
                                        .foregroundStyle(isSelected ? palette.text : palette.textSecondary)
                                    if item.count > 1 {
                                        Text("×\(item.count)")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(palette.textTertiary)
                                    }
                                    Image(systemName: "arrow.right")
                                        .font(.system(size: 9))
                                        .foregroundStyle(palette.textTertiary)
                                    Text(isSelected ? item.to : "保持原文")
                                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? palette.text : palette.textTertiary)
                                        .lineLimit(1)
                                        .frame(maxWidth: 150, alignment: .leading)
                                }
                                .padding(.leading, 9)
                                .padding(.trailing, 6)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(CodegButtonStyle())

                            Button {
                                onInspectHit(item.firstHit)
                            } label: {
                                Image(systemName: "info.circle")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(isSelected ? palette.accent : palette.textTertiary)
                                    .frame(width: 24, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(CodegButtonStyle())
                            .accessibilityLabel("查看 \(item.from) 的替换内容")
                        }
                        .background(
                            isSelected ? palette.accentSoft : palette.elevated,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(isSelected ? palette.accent.opacity(0.45) : palette.border, lineWidth: 0.6)
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke((selectedCount > 0 ? palette.accent.opacity(0.35) : palette.border), lineWidth: 0.6)
        )
    }
}

// MARK: - Side Question ("旁问") & Goal Control ("目标") Sheets

struct SideQuestionSheet: View {
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    var title: String = "旁问"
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
            .navigationTitle(title)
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
