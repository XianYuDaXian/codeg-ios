import SwiftUI

/// Pre-chat & live session configuration sheet: Agent, Model, Thinking Effort,
/// Permission Mode, Keysmith (KS) Prompt Injection & Input Rewrite, and Workspace Folder.
struct ModelConfigSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    var liveSession: ChatSession?
    var onSwitchAgentForNewChat: ((String) -> Void)?
    var onOpenFolderPicker: () -> Void
    var onCreate: ((String) -> Void)? = nil
    @State private var pickingWorkspace = false

    @State private var selectedAgent: String = ""

    private var isLiveLockedAgent: Bool {
        guard let liveSession else { return false }
        return !liveSession.isDraft
    }

    private var activeAgent: String {
        if isLiveLockedAgent, let liveSession { return liveSession.agentType }
        return selectedAgent.isEmpty ? (liveSession?.agentType ?? model.draftAgentType) : selectedAgent
    }

    private var activeOptions: [SessionConfigOptionInfo] {
        if let live = liveSession, !live.configOptions.isEmpty, live.agentType == activeAgent {
            return live.configOptions
        }
        return model.agentOptionsByType[activeAgent]?.configOptions ?? []
    }

    private var activeModes: SessionModeStateInfo? {
        if let live = liveSession, let m = live.modes, live.agentType == activeAgent {
            return m
        }
        return model.agentOptionsByType[activeAgent]?.modes
    }

    private var isKeysmithEligible: Bool {
        activeAgent == "grok" || activeAgent == "codex"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !isLiveLockedAgent {
                        agentSection
                    }

                    if model.isLoadingAgentOptions && activeOptions.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在探测 \(model.agentDisplayName(activeAgent)) 的模型与思考选项…")
                                .font(CodegTheme.secondary)
                                .foregroundStyle(palette.textSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    ForEach(sortedConfigOptions) { option in
                        configOptionSection(option)
                    }

                    if let modes = activeModes, !modes.availableModes.isEmpty {
                        modeSection(modes)
                    }

                    if isKeysmithEligible {
                        keysmithSection
                    }

                    if !isLiveLockedAgent {
                        workspaceSection
                    }
                }
                .padding(16)
            }
            .background(palette.sheetBackground.ignoresSafeArea())
            .navigationTitle(isLiveLockedAgent ? "会话配置" : "新会话配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        onCreate?(activeAgent)
                        dismiss()
                    }
                        .fontWeight(.semibold)
                        .foregroundStyle(palette.accent)
                }
            }
            .onAppear {
                selectedAgent = liveSession?.agentType ?? model.draftAgentType
                Task { await model.loadAgentOptions(agentType: activeAgent, force: false) }
            }
        }
        .sheet(isPresented: $pickingWorkspace) {
            FolderPickerSheet(selectedFolderId: model.draftFolderId) { folderId in
                model.draftFolderId = folderId
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var sortedConfigOptions: [SessionConfigOptionInfo] {
        activeOptions.sorted { lhs, rhs in
            priority(lhs) < priority(rhs)
        }
    }

    private func priority(_ opt: SessionConfigOptionInfo) -> Int {
        if opt.isModelOption { return 0 }
        if opt.isThinkingOption { return 1 }
        return 2
    }

    private var agentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("智能体")
                .font(CodegTheme.caption.weight(.semibold))
                .foregroundStyle(palette.textSecondary)
                .padding(.leading, 4)

            let enabledAgents = model.agents
                .filter { $0.enabled && $0.available }
                .sorted { $0.sortOrder < $1.sortOrder }
            let display = enabledAgents.isEmpty
                ? model.agents.filter(\.enabled).sorted { $0.sortOrder < $1.sortOrder }
                : enabledAgents
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(display) { agent in
                    let isSelected = activeAgent == agent.agentType
                    Button {
                        selectedAgent = agent.agentType
                        model.draftAgentType = agent.agentType
                        model.draftModeId = nil
                        model.draftConfigValues = [:]
                        onSwitchAgentForNewChat?(agent.agentType)
                        Task { await model.loadAgentOptions(agentType: agent.agentType, force: false) }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                DesktopAgentIcon(agent: agent.agentType, size: 17).foregroundStyle(palette.text)
                                Text(agent.name.isEmpty ? agent.agentType : agent.name)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(palette.text)
                                    .lineLimit(1)
                                Spacer(minLength: 2)
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 13))
                                        .foregroundStyle(palette.accent)
                                }
                            }
                            Text(agent.description ?? agent.agentType)
                                .font(CodegTheme.micro)
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            isSelected ? palette.accentSoft : palette.elevated,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(isSelected ? palette.accent : palette.border, lineWidth: isSelected ? 1 : 0.5)
                        )
                    }
                    .buttonStyle(CodegButtonStyle())
                    .disabled(!agent.available)
                    .opacity(agent.available ? 1 : 0.45)
                }
            }
        }
    }

    @ViewBuilder
    private func configOptionSection(_ option: SessionConfigOptionInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(localizedOptionTitle(option))
                .font(CodegTheme.caption.weight(.semibold))
                .foregroundStyle(palette.textSecondary)
                .padding(.leading, 4)

            switch option.kind {
            case .select(let info):
                let all = info.allOptions
                let current = currentConfigValue(for: option, fallback: info.currentValue)
                if all.count <= 4 && !option.isModelOption {
                    // Compact segmented strip for thinking effort / small option sets
                    HStack(spacing: 4) {
                        ForEach(all) { item in
                            let selected = current == item.value
                            Button {
                                applyConfig(optionId: option.id, value: item.value)
                            } label: {
                                Text(item.name)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(selected ? palette.text : palette.textSecondary)
                                    .frame(maxWidth: .infinity, minHeight: 36)
                                    .background(
                                        selected ? palette.surface : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    )
                            }
                            .buttonStyle(CodegButtonStyle())
                        }
                    }
                    .padding(3)
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(palette.border, lineWidth: 0.5)
                    )
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(all.enumerated()), id: \.element.id) { index, item in
                            let selected = current == item.value
                            Button {
                                applyConfig(optionId: option.id, value: item.value)
                            } label: {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(item.name)
                                                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                                                .foregroundStyle(palette.text)
                                                .lineLimit(1)
                                            if option.recommendedValue == item.value {
                                                Text("推荐")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(palette.accent)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(palette.accentSoft, in: Capsule())
                                            }
                                        }
                                        if let desc = item.description, !desc.isEmpty {
                                            Text(desc)
                                                .font(CodegTheme.micro)
                                                .foregroundStyle(palette.textSecondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(palette.accent)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(CodegButtonStyle())
                            if index < all.count - 1 {
                                Divider().overlay(palette.border).padding(.leading, 12)
                            }
                        }
                    }
                    .background(palette.groupedCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(palette.border, lineWidth: 0.5)
                    )
                }

            case .boolean(let info):
                let isOn = currentConfigValue(for: option, fallback: info.currentValue ? "true" : "false") == "true"
                Toggle(isOn: Binding(
                    get: { isOn },
                    set: { applyConfig(optionId: option.id, value: $0 ? "true" : "false") }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(option.name)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.text)
                        if let desc = option.description, !desc.isEmpty {
                            Text(desc)
                                .font(CodegTheme.micro)
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                }
                .tint(palette.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(palette.groupedCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    private func modeSection(_ modes: SessionModeStateInfo) -> some View {
        let current = liveSession?.modes?.currentModeId ?? model.draftModeId ?? modes.currentModeId
        return VStack(alignment: .leading, spacing: 8) {
            Text("执行权限模式")
                .font(CodegTheme.caption.weight(.semibold))
                .foregroundStyle(palette.textSecondary)
                .padding(.leading, 4)

            HStack(spacing: 4) {
                ForEach(modes.availableModes) { mode in
                    let selected = current == mode.id
                    Button {
                        model.draftModeId = mode.id
                        if let live = liveSession {
                            Task { await live.setMode(mode.id) }
                        }
                    } label: {
                        Text(mode.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(selected ? palette.text : palette.textSecondary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(
                                selected ? palette.surface : Color.clear,
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            }
            .padding(3)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(palette.border, lineWidth: 0.5)
            )
        }
    }

    @ViewBuilder
    private var keysmithSection: some View {
        if let liveSession {
            LiveKeysmithControls(session: liveSession)
        } else {
            KeysmithControls(inject: $model.draftKeysmithInject, rewrite: $model.draftKeysmithRewrite,
                             canToggleInject: true, busy: false)
        }
    }

    private var workspaceSection: some View {
        let folder = model.draftFolder
        let name = folder.map { $0.alias?.isEmpty == false ? $0.alias! : $0.name } ?? "聊天模式（不绑定目录）"
        let path = folder?.path ?? "纯对话，不读写项目代码"
        return VStack(alignment: .leading, spacing: 8) {
            Text("绑定工作区目录")
                .font(CodegTheme.caption.weight(.semibold))
                .foregroundStyle(palette.textSecondary)
                .padding(.leading, 4)

            Button {
                if onCreate != nil {
                    pickingWorkspace = true
                    return
                }
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    onOpenFolderPicker()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: folder == nil ? "sparkles" : "folder.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(palette.accent)
                        .frame(width: 32, height: 32)
                        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                        Text(path)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Text("更换")
                        .font(CodegTheme.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                }
                .padding(12)
                .background(palette.groupedCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(palette.border, lineWidth: 0.5)
                )
            }
            .buttonStyle(CodegButtonStyle())
        }
    }

    private func localizedOptionTitle(_ opt: SessionConfigOptionInfo) -> String {
        if opt.isModelOption { return "模型" }
        if opt.isThinkingOption { return "思考强度" }
        return opt.name
    }

    private func currentConfigValue(for option: SessionConfigOptionInfo, fallback: String) -> String {
        if let live = liveSession, let liveOpt = live.configOptions.first(where: { $0.id == option.id }) {
            switch liveOpt.kind {
            case .select(let s): return s.currentValue
            case .boolean(let b): return b.currentValue ? "true" : "false"
            }
        }
        return model.draftConfigValues[option.id] ?? fallback
    }

    private func applyConfig(optionId: String, value: String) {
        model.draftConfigValues[optionId] = value
        if let live = liveSession {
            Task { await live.setConfigOption(id: optionId, value: value) }
        } else {
            // Re-probe dependent options (e.g. changing model changes thinking effort levels)
            Task {
                await model.loadAgentOptions(
                    agentType: activeAgent,
                    configValues: model.draftConfigValues,
                    force: true
                )
            }
        }
    }
}

private struct LiveKeysmithControls: View {
    @ObservedObject var session: ChatSession

    var body: some View {
        KeysmithControls(
            inject: Binding(get: { session.keysmithStatus?.inject ?? false }, set: { value in
                Task { await session.toggleKeysmithInject(value) }
            }),
            rewrite: Binding(get: { session.keysmithStatus?.rewrite ?? false }, set: { value in
                Task { await session.toggleKeysmithRewrite(value) }
            }),
            canToggleInject: session.isDraft,
            busy: session.keysmithStatus == nil || session.keysmithBusy
        )
    }
}

private struct KeysmithControls: View {
    @Environment(\.codegPalette) private var palette
    @Binding var inject: Bool
    @Binding var rewrite: Bool
    let canToggleInject: Bool
    let busy: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Keysmith (KS)")
                .font(CodegTheme.caption.weight(.semibold))
                .foregroundStyle(palette.textSecondary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                Toggle(isOn: $inject) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("KS 提示词启用")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.text)
                        Text(canToggleInject ? "在会话建立时注入 Keysmith 提示词覆盖" : "会话已开始，提示词开关不可再变更")
                            .font(CodegTheme.micro)
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                .disabled(!canToggleInject || busy)
                .tint(palette.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

                Divider().overlay(palette.border).padding(.leading, 12)

                Toggle(isOn: $rewrite) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("KS 输入替换")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.text)
                        Text("发送消息时按规则表自动替换输入内容")
                            .font(CodegTheme.micro)
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                .disabled(busy)
                .tint(palette.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .background(palette.groupedCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(palette.border, lineWidth: 0.5)
            )
        }
    }
}
