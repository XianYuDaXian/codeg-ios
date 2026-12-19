import SwiftUI

struct ChatView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette

    let route: ChatRoute
    var onOpenDrawer: () -> Void
    var onNewChat: () -> Void
    var onSwitchDraftConfig: (_ agentType: String, _ folderId: Int?) -> Void

    @State private var session: ChatSession?
    @State private var missing = false
    @State private var unavailable = false
    @State private var booting = false
    @State private var showModelConfig = false
    @State private var showFolderPicker = false
    @State private var showSubagentDrawer = false
    @State private var selectedSubagentId: String?
    @State private var showAsyncTaskSheet = false

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                topNavBar
                contentBody
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background.ignoresSafeArea())

            if showSubagentDrawer, let session, !session.subagents.isEmpty {
                SubagentDrawerPanel(
                    session: session,
                    selectedSubagentId: $selectedSubagentId,
                    onClose: {
                        withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.88)) {
                            showSubagentDrawer = false
                        }
                    }
                )
                .transition(.move(edge: .trailing))
                .zIndex(10)
            }
        }
        .animation(.interactiveSpring(response: 0.28, dampingFraction: 0.88), value: showSubagentDrawer)
        .task(id: route) {
            session?.stop()
            session = nil
            missing = false
            showSubagentDrawer = false
            selectedSubagentId = nil
            await ensureSession()
        }
        .onChange(of: model.conversations.count) { _, _ in
            Task { await ensureSession() }
        }
        .onChange(of: model.phase.rawValue) { _, _ in
            Task { await ensureSession() }
        }
        .onChange(of: model.activeServerId) { _, _ in
            session?.stop()
            session = nil
            Task { await ensureSession() }
        }
        .onDisappear { session?.stop() }
        .sheet(isPresented: $showModelConfig) {
            ModelConfigSheet(
                liveSession: session,
                onSwitchAgentForNewChat: { nextAgent in
                    if route.conversationId == nil {
                        onSwitchDraftConfig(nextAgent, model.draftFolderId)
                    }
                },
                onOpenFolderPicker: { showFolderPicker = true }
            )
        }
        .sheet(isPresented: $showFolderPicker) {
            FolderPickerSheet(selectedFolderId: model.draftFolderId) { pickedFolderId in
                model.draftFolderId = pickedFolderId
                if route.conversationId == nil {
                    onSwitchDraftConfig(route.agentType, pickedFolderId)
                }
            }
        }
        .sheet(isPresented: $showAsyncTaskSheet) {
            if let session {
                AsyncTaskOutputSheet(session: session)
            }
        }
    }

    private var topNavBar: some View {
        HStack(spacing: 8) {
            Button(action: onOpenDrawer) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(palette.text)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("打开侧栏")

            Spacer(minLength: 4)

            if let session {
                ChatTopModelPill(session: session) {
                    showModelConfig = true
                }
            } else {
                Button {
                    showModelConfig = true
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(palette.accent)
                            .frame(width: 7, height: 7)
                        Text(agentTitle)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                        if let sub = draftModelSubtitle, !sub.isEmpty {
                            Text(sub)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.textTertiary)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(palette.elevated, in: Capsule())
                    .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))
                }
                .buttonStyle(CodegButtonStyle())
            }

            Spacer(minLength: 4)

            if let session {
                SubagentNavMenuButton(
                    session: session,
                    onSelect: { subId in
                        selectedSubagentId = subId
                        withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.88)) {
                            showSubagentDrawer = true
                        }
                    }
                )
            }

            Button(action: onNewChat) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(palette.text)
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("新建会话")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.background)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.border).frame(height: 0.5)
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        if let session {
            ChatContent(
                session: session,
                onOpenFolderPicker: { showFolderPicker = true },
                onOpenModelConfig: { showModelConfig = true },
                onOpenAsyncTasks: { showAsyncTaskSheet = true }
            )
        } else if unavailable {
            ContentUnavailableView(
                "尚未连接服务器",
                systemImage: "server.rack",
                description: Text("打开左上角侧栏选择或添加一台 Codeg 服务器。")
            )
        } else if route.conversationId != nil, let error = model.listError, !model.isLoadingList {
            ContentUnavailableView {
                Label("会话加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("重试") { Task { await model.refresh() } }
            }
        } else if missing {
            ContentUnavailableView(
                "找不到该会话",
                systemImage: "bubble.left.and.bubble.right",
                description: Text("请从左侧边栏选择其他会话，或点右上角新建。")
            )
        } else {
            VStack(spacing: 10) {
                ProgressView().tint(palette.accent)
                Text("正在连接 \(agentTitle)…")
                    .font(CodegTheme.secondary)
                    .foregroundStyle(palette.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var agentTitle: String {
        model.agentDisplayName(session?.agentType ?? route.agentType)
    }

    private var draftModelSubtitle: String? {
        guard route.conversationId == nil,
              let opts = model.agentOptionsByType[route.agentType],
              let opt = opts.configOptions.first(where: \.isModelOption) else {
            return nil
        }
        if route.agentType == model.draftAgentType,
           let chosen = model.draftConfigValues[opt.id],
           case .select(let s) = opt.kind,
           let matched = s.allOptions.first(where: { $0.value == chosen }) {
            return matched.name
        }
        return opt.currentDisplayLabel
    }

    private func ensureSession() async {
        guard session == nil, !booting else { return }
        if model.activeServer == nil || !model.hasToken {
            unavailable = true
            return
        }
        unavailable = false
        if let id = route.conversationId {
            if let conversation = model.conversations.first(where: { $0.id == id }) {
                await boot(conversation)
                return
            }
            if model.isLoadingList || model.phase == .connecting || model.phase == .idle || model.phase == .recovering || model.listError != nil {
                return
            }
            missing = true
            return
        }
        await boot(nil)
    }

    private func boot(_ conversation: DbConversationSummary?) async {
        guard session == nil, !booting else { return }
        booting = true
        guard let created = model.makeSession(
            conversation: conversation,
            agentType: route.agentType,
            folderId: route.folderId
        ) else {
            booting = false
            unavailable = true
            return
        }
        missing = false
        unavailable = false
        session = created
        booting = false
        await created.start()
    }
}

struct ChatContent: View {
    @ObservedObject var session: ChatSession
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var onOpenFolderPicker: () -> Void
    var onOpenModelConfig: () -> Void
    var onOpenAsyncTasks: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if case .connecting = session.phase {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(palette.accent)
                    Text("正在建立会话连接…")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(palette.elevated)
            }

            if let notice = session.noticeMessage, !notice.isEmpty {
                Text(notice)
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(palette.elevated)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if session.isDraft {
                            newChatEmptyState
                        } else {
                            ForEach(session.turns) { turn in
                                TurnView(turn: turn)
                                    .id(turn.id)
                            }
                            if let pending = session.pendingUserText, !pending.isEmpty {
                                UserBubble(text: pending)
                            }
                            if !session.liveBlocks.isEmpty || session.isPrompting {
                                LiveTurnView(blocks: session.liveBlocks, isPrompting: session.isPrompting)
                            }
                        }
                        Color.clear
                            .frame(height: 1)
                            .id("chat-bottom")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: session.turns.count) { _, _ in scroll(proxy) }
                .onChange(of: session.liveBlocks) { _, _ in scroll(proxy) }
                .onChange(of: session.isPrompting) { _, _ in scroll(proxy) }
                .onChange(of: session.pendingUserText) { _, _ in scroll(proxy) }
                .onAppear {
                    scroll(proxy)
                    if session.connectionId != nil, case .idle = session.phase {
                        Task { await session.start() }
                    }
                }
            }
        }
        .background(palette.background)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomBar
        }
    }

    private var newChatEmptyState: some View {
        let folderName = session.folderName ?? model.draftFolder?.name ?? "聊天模式"
        return VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("开始新对话")
                    .font(CodegTheme.display)
                    .foregroundStyle(palette.text)
                Text("工作区：\(folderName) · 智能体：\(session.agentDisplayName)")
                    .font(CodegTheme.secondary)
                    .foregroundStyle(palette.textSecondary)
            }
            .padding(.top, 28)

            VStack(spacing: 8) {
                starterRow(
                    title: "选择对应工作区文件夹",
                    subtitle: "当前绑定：\(folderName)（点此切换项目目录或聊天模式）",
                    icon: "folder.fill",
                    action: onOpenFolderPicker
                )
                starterRow(
                    title: "配置智能体、模型、思考强度与 KS 开关",
                    subtitle: "发消息前可自由调整模型、推理深度与 Keysmith 规则",
                    icon: "slider.horizontal.3",
                    action: onOpenModelConfig
                )
                starterRow(
                    title: "审查当前工作区改动",
                    subtitle: "查看未提交的 git diff 并总结潜在风险",
                    icon: "doc.text.magnifyingglass"
                ) {
                    Task { await session.send(text: "检查当前仓库未提交的改动，总结风险点并给出建议", attachments: []) }
                }
            }
        }
    }

    private func starterRow(title: String, subtitle: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(palette.accent)
                    .frame(width: 34, height: 34)
                    .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.text)
                    Text(subtitle)
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.textTertiary)
            }
            .padding(12)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(palette.border, lineWidth: 0.5)
            )
        }
        .buttonStyle(CodegButtonStyle())
    }

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = connectionMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(palette.destructive)
                    Text(message)
                        .font(CodegTheme.secondary)
                        .foregroundStyle(palette.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("重试") {
                        Task { await session.reconnect() }
                    }
                    .font(CodegTheme.secondary.weight(.semibold))
                    .foregroundStyle(palette.accent)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if let message = session.errorMessage, !message.isEmpty {
                Text(message)
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.destructive)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }

            if let permission = session.pendingPermission {
                PermissionCard(permission: permission) { optionId in
                    Task { await session.respondPermission(optionId: optionId) }
                }
            }
            if let question = session.pendingQuestion {
                QuestionCard(pending: question) { answers in
                    Task { await session.answerQuestion(answers: answers, declined: false) }
                } onSkip: {
                    Task { await session.answerQuestion(answers: [], declined: true) }
                }
                .id(question.questionId)
            }
            if let plan = session.pendingPlanApproval {
                PlanApprovalCard(pending: plan) { decision, feedback in
                    Task { await session.answerPlanApproval(decision: decision, feedback: feedback) }
                }
                .id(plan.approvalId)
            }

            ComposerBar(
                session: session,
                onOpenFolderPicker: onOpenFolderPicker,
                onOpenModelConfig: onOpenModelConfig,
                onOpenAsyncTasks: onOpenAsyncTasks
            )
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .background(palette.background.ignoresSafeArea(edges: .bottom))
    }

    private var connectionMessage: String? {
        switch session.phase {
        case .failed(let message): return message
        case .closed: return session.errorMessage ?? "连接已断开"
        default: return nil
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        if reduceMotion {
            proxy.scrollTo("chat-bottom", anchor: .bottom)
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo("chat-bottom", anchor: .bottom)
            }
        }
    }
}

/// Reactive top navigation pill that observes `ChatSession` directly so model changes appear immediately
/// without needing a tap or falling back to another agent's draft model.
private struct ChatTopModelPill: View {
    @ObservedObject var session: ChatSession
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    var onTap: () -> Void

    private var modelLabel: String? {
        if let live = session.currentModelLabel, !live.isEmpty {
            return live
        }
        guard session.isDraft,
              let opts = model.agentOptionsByType[session.agentType],
              let opt = opts.configOptions.first(where: \.isModelOption) else {
            return nil
        }
        if session.agentType == model.draftAgentType,
           let chosen = model.draftConfigValues[opt.id],
           case .select(let s) = opt.kind,
           let matched = s.allOptions.first(where: { $0.value == chosen }) {
            return matched.name
        }
        return opt.currentDisplayLabel
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Circle()
                    .fill(session.isPrompting ? palette.accent : (session.isConnected ? palette.accent : palette.warning))
                    .frame(width: 7, height: 7)
                Text(session.agentDisplayName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                if let sub = modelLabel, !sub.isEmpty {
                    Text(sub)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.textTertiary)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(palette.elevated, in: Capsule())
            .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))
        }
        .buttonStyle(CodegButtonStyle())
    }
}
