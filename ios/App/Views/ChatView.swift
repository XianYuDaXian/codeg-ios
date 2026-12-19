import SwiftUI

struct ChatView: View {
    @EnvironmentObject private var model: AppModel
    let route: ChatRoute
    @State private var session: ChatSession?
    @State private var missing = false
    @State private var unavailable = false
    @State private var booting = false

    var body: some View {
        Group {
            if let session {
                ChatContent(session: session, fallbackTitle: titleText)
            } else if unavailable {
                ContentUnavailableView(
                    "还不能开始对话",
                    systemImage: "server.rack",
                    description: Text("先选一台已保存令牌的服务器。")
                )
            } else if route.conversationId != nil, let error = model.listError, !model.isLoadingList {
                ContentUnavailableView {
                    Label("会话列表加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("重试") { Task { await model.refresh() } }
                        .frame(minHeight: 44)
                }
            } else if missing {
                ContentUnavailableView(
                    "找不到会话",
                    systemImage: "bubble.left.and.bubble.right",
                    description: Text("这台服务器上没有这个会话。")
                )
            } else {
                ProgressView("正在连接…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CodegTheme.background)
        .navigationTitle(titleText)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(CodegTheme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .task { await ensureSession() }
        .onChange(of: model.conversations.count) { _, _ in
            Task { await ensureSession() }
        }
        .onChange(of: model.phase.rawValue) { _, _ in
            Task { await ensureSession() }
        }
        .onChange(of: model.isLoadingList) { _, _ in
            Task { await ensureSession() }
        }
        .onChange(of: model.activeServerId) { _, _ in
            Task { await ensureSession() }
        }
        .onDisappear { session?.stop() }
    }

    private var titleText: String {
        if let title = session?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let id = route.conversationId,
           let title = model.conversations.first(where: { $0.id == id })?.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            return title
        }
        return route.conversationId == nil ? "新对话" : "会话"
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
        guard let created = model.makeSession(conversation: conversation, agentType: route.agentType) else {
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
    var fallbackTitle: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if case .connecting = session.phase {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .accessibilityLabel("正在连接")
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: CodegTheme.s16) {
                        if session.turns.isEmpty && session.liveBlocks.isEmpty && session.pendingUserText == nil && !session.isPrompting {
                            ContentUnavailableView(
                                "开始对话",
                                systemImage: "text.bubble",
                                description: Text("输入消息，或点麦克风说话。")
                            )
                            .padding(.top, 24)
                        }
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
                        Color.clear
                            .frame(height: 1)
                            .id("chat-bottom")
                    }
                    .padding(.horizontal, CodegTheme.s16)
                    .padding(.vertical, CodegTheme.s12)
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
        .background(CodegTheme.background)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomBar
        }
        .navigationTitle(titleText)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var titleText: String {
        if let title = session.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        return fallbackTitle
    }

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: CodegTheme.s8) {
            if let message = connectionMessage {
                HStack(spacing: CodegTheme.s8) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(CodegTheme.destructive)
                        .accessibilityHidden(true)
                    Text(message)
                        .font(CodegTheme.secondary)
                        .foregroundStyle(CodegTheme.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("重试") {
                        Task { await session.start() }
                    }
                    .frame(minHeight: 44)
                }
            } else if let message = session.errorMessage, !message.isEmpty {
                Text(message)
                    .font(CodegTheme.caption)
                    .foregroundStyle(CodegTheme.destructive)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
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
            ComposerBar(session: session)
        }
        .padding(.horizontal, CodegTheme.s12)
        .padding(.top, CodegTheme.s8)
        .padding(.bottom, CodegTheme.s8)
        .background(CodegTheme.background.ignoresSafeArea(edges: .bottom))
    }

    private var connectionMessage: String? {
        switch session.phase {
        case .failed(let message):
            return message
        case .closed:
            return session.errorMessage ?? "连接已断开"
        default:
            return nil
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
