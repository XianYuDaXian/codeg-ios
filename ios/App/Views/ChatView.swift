import SwiftUI
import UIKit

struct ChatView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette

    let route: ChatRoute
    let auxBridge: AuxPanelBridge
    var onOpenDrawer: () -> Void
    var onNewChat: () -> Void
    var onSwitchDraftConfig: (_ agentType: String, _ folderId: Int?) -> Void
    var onOpenPersonalAgent: (_ botId: Int?) -> Void = { _ in }
    var onOpenConversation: (_ conversationId: Int) -> Void = { _ in }

    @State private var session: ChatSession?
    @State private var missing = false
    @State private var unavailable = false
    @State private var booting = false
    @State private var showModelConfig = false
    @State private var showFolderPicker = false
    @State private var showAsyncTaskSheet = false
    @State private var scrollTargetTurnId: String? = nil

    // Isolated controller (NOT @ObservedObject on ChatView) so aux panel transitions never re-render ChatView
    @State private var auxController = AuxPanelController()

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                topNavBar
                contentBody
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background.ignoresSafeArea())

            AuxiliaryPanelOverlay(
                controller: auxController,
                session: session,
                onJumpToTurn: { turnId in
                    guard let current = session else { return }
                    Task {
                        if await current.resolveNavTarget(turnId), session === current {
                            scrollTargetTurnId = turnId
                        }
                    }
                },
                onOpenConversation: onOpenConversation
            )
            .zIndex(10)
        }
        .onAppear {
            auxController.bridge = auxBridge
        }
        .onChange(of: model.pendingOpenAuxOverview) { _, shouldOpen in
            guard shouldOpen else { return }
            model.pendingOpenAuxOverview = false
            auxController.open(tab: .overview)
        }
        .task(id: route) {
            auxController.bridge = auxBridge
            session?.stop()
            session = nil
            missing = false
            auxController.close()
            await ensureSession()
            if model.pendingOpenAuxOverview {
                model.pendingOpenAuxOverview = false
                auxController.open(tab: .overview)
            }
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
        .onDisappear {
            auxController.close()
            session?.stop()
        }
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

            HStack(spacing: 2) {
                Button(action: onNewChat) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 17.5, weight: .medium))
                        .foregroundStyle(palette.text)
                        .frame(width: 36, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CodegButtonStyle())
                .accessibilityLabel("新建会话")

                if let session {
                    AuxPanelNavButton(session: session) { preferredTab in
                        auxController.open(tab: preferredTab)
                    }
                }
            }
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
                onOpenAsyncTasks: { showAsyncTaskSheet = true },
                onOpenFileLink: { target in
                    auxController.openFile(target)
                },
                onOpenPersonalAgent: onOpenPersonalAgent,
                onOpenConversation: onOpenConversation,
                scrollTargetTurnId: $scrollTargetTurnId
            )
            .modifier(GrokChildHost(session: session))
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
            // Fetch directly from server before concluding the conversation is missing
            // (handles brand-new Grok/Codex sessions opened via Dynamic Island or notification).
            if let fetched = await model.resolveConversationSummary(id: id) {
                await boot(fetched)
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

final class ChatScrollController: NSObject, ObservableObject {
    weak var scrollView: UIScrollView?
    @Published private(set) var isNearBottom = true
    private var stickToBottom = true
    private var savedOffsets: [String: CGFloat] = [:]
    private var capsuleScreenY: [String: CGFloat] = [:]
    private final class WeakView {
        weak var value: UIView?
        init(_ value: UIView) { self.value = value }
    }
    private var capsuleViews: [String: WeakView] = [:]
    private var offsetObservation: NSKeyValueObservation?
    private var sizeObservation: NSKeyValueObservation?
    private var pendingNear: Bool?
    private var nearPublishScheduled = false

    var hasActiveExpansion: Bool { !savedOffsets.isEmpty }
    var isUserInteracting: Bool {
        guard let sv = scrollView else { return false }
        return sv.isTracking || sv.isDragging || sv.isDecelerating
    }

    func attach(to sv: UIScrollView) {
        guard scrollView !== sv else { return }
        offsetObservation = nil
        sizeObservation = nil
        scrollView = sv
        offsetObservation = sv.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
            self?.handleOffsetChange(sv)
        }
        sizeObservation = sv.observe(\.contentSize, options: [.new]) { [weak self] sv, _ in
            self?.handleSizeChange(sv)
        }
        let near = distanceFromBottom(sv) <= 80
        stickToBottom = near
        publishNear(near)
    }

    private func maxOffset(_ sv: UIScrollView) -> CGFloat {
        max(-sv.adjustedContentInset.top, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
    }

    private func distanceFromBottom(_ sv: UIScrollView) -> CGFloat {
        maxOffset(sv) - sv.contentOffset.y
    }

    private func recomputeNearBottom(_ sv: UIScrollView) {
        publishNear(distanceFromBottom(sv) <= 80)
    }

    private func publishNear(_ near: Bool) {
        guard near != isNearBottom || pendingNear != nil else { return }
        pendingNear = near
        guard !nearPublishScheduled else { return }
        nearPublishScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.nearPublishScheduled = false
            if let value = self.pendingNear, value != self.isNearBottom {
                self.isNearBottom = value
            }
            self.pendingNear = nil
        }
    }

    private func handleOffsetChange(_ sv: UIScrollView) {
        let near = distanceFromBottom(sv) <= 80
        // Only user-driven scrolling may change the follow decision.
        if sv.isTracking || sv.isDragging || sv.isDecelerating {
            stickToBottom = near
        }
        publishNear(near)
    }

    private func handleSizeChange(_ sv: UIScrollView) {
        // Content growth follows the bottom only while the user is still pinned there,
        // is not interacting, and no step panel is expanded. This is the same
        // "ResizeObserver + stick flag" pattern used by web chat scrollers.
        if stickToBottom, !hasActiveExpansion, !sv.isTracking, !sv.isDragging, !sv.isDecelerating {
            let target = maxOffset(sv)
            if abs(sv.contentOffset.y - target) > 0.5 {
                sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: target), animated: false)
            }
        }
        recomputeNearBottom(sv)
    }

    func registerCapsule(_ id: String, view: UIView) {
        capsuleViews[id] = WeakView(view)
    }

    func pinToBottom() {
        stickToBottom = true
    }

    func detachFollow() {
        stickToBottom = false
    }

    func scrollToBottom(animated: Bool) {
        guard let sv = scrollView else { return }
        stickToBottom = true
        let target = maxOffset(sv)
        sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: target), animated: animated)
        if !animated { recomputeNearBottom(sv) }
    }

    func beginExpansion(_ id: String) {
        guard let sv = scrollView else { return }
        savedOffsets[id] = sv.contentOffset.y
        if let view = capsuleViews[id]?.value, let window = view.window {
            capsuleScreenY[id] = view.convert(view.bounds, to: window).minY
        } else {
            capsuleScreenY.removeValue(forKey: id)
        }
    }

    func endExpansion(_ id: String) {
        guard scrollView != nil else {
            savedOffsets.removeValue(forKey: id)
            capsuleScreenY.removeValue(forKey: id)
            return
        }
        let saved = savedOffsets[id]
        let restore = { [weak self] in
            guard let self, let sv = self.scrollView else { return }
            guard !sv.isTracking, !sv.isDragging else { return }
            sv.layoutIfNeeded()
            if let view = self.capsuleViews[id]?.value, let window = view.window,
               let targetY = self.capsuleScreenY[id] {
                // Anchor on the capsule's actual on-screen position: after collapse it must
                // land exactly where it was before the user opened the panel.
                let currentY = view.convert(view.bounds, to: window).minY
                let delta = currentY - targetY
                if abs(delta) > 0.5 {
                    self.setOffset(sv.contentOffset.y + delta, scrollView: sv)
                }
            } else if let saved {
                self.setOffset(saved, scrollView: sv)
            }
            self.recomputeNearBottom(sv)
        }
        let finish = { [weak self] in
            guard let self else { return }
            self.savedOffsets.removeValue(forKey: id)
            self.capsuleScreenY.removeValue(forKey: id)
            if let sv = self.scrollView {
                self.stickToBottom = self.distanceFromBottom(sv) <= 80
                self.recomputeNearBottom(sv)
            }
        }
        DispatchQueue.main.async {
            restore()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                restore()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    restore()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        restore()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            restore()
                            finish()
                        }
                    }
                }
            }
        }
    }

    private func setOffset(_ y: CGFloat, scrollView sv: UIScrollView) {
        let minY = -sv.adjustedContentInset.top
        let maxY = max(minY, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
        sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: min(max(y, minY), maxY)), animated: false)
    }
}

private struct ChatScrollViewFinder: UIViewRepresentable {
    let controller: ChatScrollController
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        DispatchQueue.main.async {
            if let sv = Self.findScrollView(from: uiView) {
                controller.attach(to: sv)
            }
        }
    }
    private static func findScrollView(from view: UIView) -> UIScrollView? {
        var node: UIView? = view
        while let current = node {
            if let sv = current as? UIScrollView { return sv }
            node = current.superview
        }
        guard let window = view.window else { return nil }
        var queue: [UIView] = [window]
        while !queue.isEmpty {
            let candidate = queue.removeFirst()
            if let sv = candidate as? UIScrollView, view.isDescendant(of: sv) { return sv }
            queue.append(contentsOf: candidate.subviews)
        }
        return nil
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
    var onOpenFileLink: (FileLinkTarget) -> Void
    var onOpenPersonalAgent: (_ botId: Int?) -> Void
    var onOpenConversation: (_ conversationId: Int) -> Void
    @Binding var scrollTargetTurnId: String?

    @StateObject private var scrollController = ChatScrollController()
    @State private var expandedPendingUser = false
    @State private var didInitialScroll = false
    @State private var visibleTurnLimit = 24
    @State private var selectingTextItem: ShareTextItem?
    @State private var selectingAskedText: String?
    @State private var askingExcerptItem: ShareTextItem?
    @State private var galleryPayload: ImageGalleryPayload?
    @State private var checkDetailRequest: MessageCheckDetailRequest?
    @State private var rewindRequest: RewindTurnRequest?
    @State private var forkConfirmTurnId: String?
    @State private var previewProcessRequest: PASessionPreviewRequest?
    @State private var viewportHeight: CGFloat = 0

    private var hasPrimaryPersonalBot: Bool {
        model.personalBots.contains(where: \.isPrimary)
    }

    private func precedingUserContext(for turnId: String) -> (id: String, text: String)? {
        guard let idx = session.turns.firstIndex(where: { $0.id == turnId }), idx > 0 else { return nil }
        for i in stride(from: idx - 1, through: 0, by: -1) {
            let candidate = session.turns[i]
            if candidate.role == "user" {
                let raw = assistantPlainText(candidate.blocks)
                let cleaned = UserMessageSanitizer.clean(raw)
                return (candidate.id, cleaned)
            }
        }
        return nil
    }

    /// Mirrors Web `mergeConsecutiveAssistantTurns` + `extractTextFromParts` so `messageFingerprint`
    /// matches checks created on Web/Desktop even when an assistant reply spans multiple sub-turns.
    private func mergedAssistantRunText(for turnId: String) -> (isLastInRun: Bool, mergedText: String) {
        let turns = session.turns
        guard let idx = turns.firstIndex(where: { $0.id == turnId }),
              turns[idx].role == "assistant" else {
            return (false, "")
        }
        // Check if any subsequent non-empty turn before a non-assistant turn is also assistant
        var nextIdx = idx + 1
        while nextIdx < turns.count {
            let candidate = turns[nextIdx]
            if candidate.role == "assistant" {
                let hasContent = !candidate.blocks.isEmpty
                if hasContent {
                    return (false, assistantPlainText(turns[idx].blocks))
                }
                nextIdx += 1
            } else {
                break
            }
        }
        // Walk backwards to the start of this consecutive assistant run
        var startIdx = idx
        while startIdx > 0 {
            let prev = turns[startIdx - 1]
            if prev.role == "assistant" {
                startIdx -= 1
            } else {
                break
            }
        }
        var parts: [String] = []
        for i in startIdx...idx {
            for block in turns[i].blocks {
                if case .text(let text) = block, !text.isEmpty {
                    parts.append(text)
                }
            }
        }
        return (true, parts.joined(separator: "\n"))
    }

    private func resolvedChecksForTurn(_ turn: MessageTurn) -> (checks: [MessageCheckView], canonicalText: String) {
        guard turn.role == "assistant" else { return ([], "") }
        let singleText = assistantPlainText(turn.blocks)
        let run = mergedAssistantRunText(for: turn.id)
        let canonical = run.isLastInRun && !run.mergedText.isEmpty ? run.mergedText : singleText
        var combined: [MessageCheckView] = []
        var seen = Set<Int>()
        if run.isLastInRun && !run.mergedText.isEmpty {
            for c in session.checksForMessage(run.mergedText) where seen.insert(c.id).inserted {
                combined.append(c)
            }
        }
        if !singleText.isEmpty && singleText != run.mergedText {
            for c in session.checksForMessage(singleText) where seen.insert(c.id).inserted {
                combined.append(c)
            }
        }
        return (combined, canonical)
    }

    private var visibleTurns: ArraySlice<MessageTurn> {
        let total = session.turns.count
        let start = max(0, total - visibleTurnLimit)
        return session.turns[start..<total]
    }

    private var hiddenEarlierCount: Int {
        max(0, session.turns.count - visibleTurnLimit)
    }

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
                ZStack(alignment: .bottom) {
                    if session.isLoadingHistory && session.turns.isEmpty {
                        VStack(spacing: 12) {
                            ProgressView()
                                .controlSize(.regular)
                                .tint(palette.accent)
                            Text("正在加载会话记录…")
                                .font(CodegTheme.secondary)
                                .foregroundStyle(palette.textSecondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            VStack(spacing: 0) {
                            LazyVStack(alignment: .leading, spacing: 18) {
                                if session.isDraft {
                                    newChatEmptyState
                                } else {
                                    if hiddenEarlierCount > 0 {
                                        Button {
                                            visibleTurnLimit += 30
                                        } label: {
                                            HStack(spacing: 6) {
                                                Image(systemName: "clock.arrow.circlepath")
                                                    .font(.system(size: 12, weight: .medium))
                                                Text("加载更早的对话（还有 \(hiddenEarlierCount) 轮）")
                                                    .font(CodegTheme.caption.weight(.medium))
                                            }
                                            .foregroundStyle(palette.textSecondary)
                                            .padding(.horizontal, 14)
                                            .frame(height: 34)
                                            .background(palette.elevated, in: Capsule())
                                            .overlay(Capsule().stroke(palette.border, lineWidth: 0.6))
                                        }
                                        .buttonStyle(CodegButtonStyle())
                                        .frame(maxWidth: .infinity)
                                        .padding(.bottom, 4)
                                    }
                                    ForEach(visibleTurns) { turn in
                                        let prevUser = turn.role == "assistant" ? precedingUserContext(for: turn.id) : nil
                                        let resolved = resolvedChecksForTurn(turn)
                                        TurnView(
                                            turn: turn,
                                            previousUserTurnId: prevUser?.id,
                                            previousUserText: prevUser?.text,
                                            canonicalCheckText: resolved.canonicalText,
                                            messageChecks: resolved.checks
                                        )
                                        .id(turn.id)
                                    }
                                    if !session.pendingUserImages.isEmpty || (session.pendingUserText?.isEmpty == false) {
                                        VStack(alignment: .trailing, spacing: 8) {
                                            if session.pendingUserImages.count > 1 {
                                                PhotoStackView(
                                                    items: session.pendingUserImages.map {
                                                        ImagePieceData(id: $0.id, data: nil, rawData: $0.data, mimeType: $0.mimeType, uri: nil)
                                                    },
                                                    alignment: .trailing
                                                )
                                            } else if let only = session.pendingUserImages.first {
                                                BlockImage(rawData: only.data, mimeType: only.mimeType)
                                            }
                                            if let pending = session.pendingUserText, !pending.isEmpty {
                                                UserBubble(
                                                    text: pending,
                                                    rewriteSpans: session.pendingUserKeysmithSpans?.first ?? [],
                                                    isCollapsible: true,
                                                    expanded: $expandedPendingUser
                                                )
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .trailing)
                                        .id(NavTurnItem.pendingID)
                                    }
                                    if !session.liveStore.blocks.isEmpty || session.isPrompting {
                                        LiveTurnView(live: session.liveStore, isPrompting: session.isPrompting)
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                            Color.clear
                                .frame(height: 0)
                                .id("chat-bottom")
                            }
                            .background(ChatScrollViewFinder(controller: scrollController))
                        }
                        .environment(\.chatScrollActions, ChatScrollActions(
                            beginExpansion: { scrollController.beginExpansion($0) },
                            endExpansion: { scrollController.endExpansion($0) },
                            registerCapsule: { scrollController.registerCapsule($0, view: $1) }
                        ))
                        .scrollDismissesKeyboard(.interactively)
                        .environment(\.messageActions, MessageInteractionActions(
                            onQuote: { excerpt in
                                insertQuotedText(excerpt)
                            },
                            onAsk: { excerpt in
                                askingExcerptItem = ShareTextItem(text: excerpt)
                            },
                            onSelectText: { fullText in
                                selectingAskedText = nil
                                selectingTextItem = ShareTextItem(text: fullText)
                            },
                            onOpenFile: { target in
                                onOpenFileLink(target)
                            },
                            onOpenImages: { payload in
                                galleryPayload = payload
                            },
                            onCheckMessage: (hasPrimaryPersonalBot && session.conversationId != nil) ? { message, asked, quote in
                                Task {
                                    if let made = await session.requestMessageCheck(
                                        message: message,
                                        asked: asked,
                                        quote: quote,
                                        again: false
                                    ), made.state != "checking" {
                                        checkDetailRequest = MessageCheckDetailRequest(
                                            check: made,
                                            message: message,
                                            asked: asked
                                        )
                                    }
                                }
                            } : nil,
                            onOpenCheckDetail: { check, message, asked in
                                checkDetailRequest = MessageCheckDetailRequest(
                                    check: check,
                                    message: message,
                                    asked: asked
                                )
                            },
                            onForkTurn: session.canFork ? { turnId in
                                forkConfirmTurnId = turnId
                            } : nil,
                            onRewindTurn: session.canRewindGrok ? { turnId in
                                rewindRequest = RewindTurnRequest(turnId: turnId)
                            } : nil,
                            onJumpToTurn: { targetId in
                                scrollTargetTurnId = targetId
                            },
                            isForkBusy: session.isPrompting || session.isForking,
                            isCheckingBusy: session.isCheckingMessage
                        ))
                        .environment(\.openURL, OpenURLAction { url in
                            if url.scheme?.lowercased() == "codeg" {
                                model.handleOpenURL(url)
                                return .handled
                            }
                            if let path = AssistantPaths.parse(url) {
                                onOpenFileLink(path)
                                return .handled
                            }
                            return .systemAction
                        })
                        .onChange(of: session.turns.count) { oldCount, newCount in
                            if oldCount == 0 && newCount > 0 {
                                // First history load: snap instantly without top-to-bottom scroll hitch
                                scroll(proxy, animated: false, force: true)
                                didInitialScroll = true
                            } else if scrollController.isNearBottom {
                                scroll(proxy, animated: true)
                            }
                        }
                        .onChange(of: session.pendingUserText) { _, _ in
                            scroll(proxy, animated: true, force: true)
                        }
                        .onChange(of: session.pendingUserImages.count) { _, _ in
                            scroll(proxy, animated: true, force: true)
                        }
                        .onChange(of: session.pendingUserText) { _, _ in
                            expandedPendingUser = false
                        }
                        .onChange(of: scrollTargetTurnId) { _, target in
                            guard let target else { return }
                            scrollController.detachFollow()
                            // If jumping to a turn older than the current window, expand window first
                            if let idx = session.turns.firstIndex(where: { $0.id == target }) {
                                let needed = session.turns.count - idx + 4
                                if needed > visibleTurnLimit {
                                    visibleTurnLimit = needed
                                }
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                                withAnimation(.easeOut(duration: 0.25)) {
                                    proxy.scrollTo(target, anchor: .top)
                                }
                            }
                            scrollTargetTurnId = nil
                        }
                        .onAppear {
                            if let cid = session.conversationId {
                                model.setVisibleConversationId(cid)
                            }
                            if !didInitialScroll && !session.turns.isEmpty {
                                scroll(proxy, animated: false, force: true)
                                DispatchQueue.main.async {
                                    proxy.scrollTo("chat-bottom", anchor: .bottom)
                                }
                                didInitialScroll = true
                            }
                            if session.connectionId != nil, case .idle = session.phase {
                                Task { await session.start() }
                            }
                            if session.conversationId != nil {
                                Task { await session.loadMessageChecks() }
                            }
                        }
                        .onChange(of: session.conversationId) { _, nextId in
                            if let nextId {
                                model.setVisibleConversationId(nextId)
                            }
                        }
                    }

                    if expandedPendingUser {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { expandedPendingUser = false }
                        } label: {
                            Label("收起长消息", systemImage: "chevron.up")
                                .font(CodegTheme.caption.weight(.semibold))
                                .foregroundStyle(palette.text)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(palette.elevated, in: Capsule())
                                .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 8)
                        .zIndex(3)
                    }

                    // Bottom-centered floating "Scroll to Bottom" button
                    if !scrollController.isNearBottom && !session.isDraft && !(session.isLoadingHistory && session.turns.isEmpty) {
                        Button {
                            if scrollController.scrollView != nil {
                                scrollController.scrollToBottom(animated: true)
                            } else {
                                scroll(proxy, animated: true, force: true)
                            }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(palette.text)
                                .frame(width: 40, height: 40)
                                .background(palette.elevated, in: Circle())
                                .overlay(Circle().stroke(palette.borderStrong, lineWidth: 0.7))
                                .shadow(color: .black.opacity(0.24), radius: 8, y: 3)
                        }
                        .buttonStyle(CodegButtonStyle())
                        .accessibilityLabel("回到底部")
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: scrollController.isNearBottom)
            }
        }
        .background(palette.background)
        .environment(
            \.knownInvocations,
            model.knownInvocations(for: session.agentType, sessionCommands: session.availableCommands)
        )
        .onChange(of: session.availableCommands) { _, cmds in
            model.recordAdvertisedCommands(cmds, for: session.agentType)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomBar
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { viewportHeight = geo.size.height }
                    .onChange(of: geo.size.height) { _, next in
                        if abs(viewportHeight - next) > 1 {
                            viewportHeight = next
                        }
                    }
            }
        )
        .overlay {
            if session.isCompacting {
                ZStack {
                    palette.background.opacity(0.86).ignoresSafeArea()
                    VStack(spacing: 16) {
                        ProgressView().tint(palette.accent)
                        Text("正在压缩上下文…").font(.headline)
                        Button("停止压缩", role: .destructive) { Task { await session.cancel() } }
                            .buttonStyle(.bordered)
                    }
                }
                .contentShape(Rectangle())
                .accessibilityAddTraits(.isModal)
            }
        }
        .sheet(item: $selectingTextItem) { item in
            TextSelectionToolSheet(
                rawText: item.text,
                onQuote: { excerpt in
                    insertQuotedText(excerpt)
                },
                onAskSubmit: { excerpt, question in
                    sendQuotedAsk(excerpt: excerpt, question: question)
                },
                onCheckSelection: (hasPrimaryPersonalBot && session.conversationId != nil) ? { quote in
                    Task {
                        if let made = await session.requestMessageCheck(
                            message: item.text,
                            asked: selectingAskedText,
                            quote: quote,
                            again: false
                        ), made.state != "checking" {
                            checkDetailRequest = MessageCheckDetailRequest(
                                check: made,
                                message: item.text,
                                asked: selectingAskedText
                            )
                        }
                    }
                } : nil
            )
        }
        .sheet(item: $askingExcerptItem) { item in
            QuickQuoteAskSheet(excerpt: item.text) { question in
                sendQuotedAsk(excerpt: item.text, question: question)
            }
        }
        .sheet(item: $checkDetailRequest) { req in
            let latestCheck = session.messageChecks.first(where: { $0.id == req.check.id }) ?? req.check
            MessageCheckDetailSheet(
                check: latestCheck,
                isAsking: session.isCheckingMessage,
                onRecheck: {
                    Task {
                        _ = await session.requestMessageCheck(
                            message: req.message,
                            asked: req.asked,
                            quote: latestCheck.quote,
                            again: true
                        )
                    }
                },
                onOpenInAssistant: { botId in
                    let apiId = model.personalBots.first(where: { $0.id == botId })?.apiBotId
                    onOpenPersonalAgent(apiId)
                },
                onOpenProcess: { convId in
                    previewProcessRequest = PASessionPreviewRequest(
                        conversationId: convId,
                        title: "核查过程",
                        agentType: nil
                    )
                }
            )
        }
        .sheet(item: $rewindRequest) { req in
            GrokRewindSheet(
                session: session,
                turnId: req.turnId,
                onRestorePrompt: { restored in
                    model.queueComposerInsert(restored)
                }
            )
        }
        .sheet(item: $previewProcessRequest) { req in
            PersonalAgentSessionPreviewSheet(
                conversationId: req.conversationId,
                initialTitle: req.title,
                initialAgentType: req.agentType,
                onEnterConversation: { convId in
                    previewProcessRequest = nil
                    onOpenConversation(convId)
                }
            )
        }
        .confirmationDialog(
            "从此处分叉",
            isPresented: Binding(
                get: { forkConfirmTurnId != nil },
                set: { if !$0 { forkConfirmTurnId = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("确认分叉") {
                if let tid = forkConfirmTurnId {
                    forkConfirmTurnId = nil
                    Task { _ = await session.forkFromTurn(turnId: tid) }
                }
            }
            Button("取消", role: .cancel) {
                forkConfirmTurnId = nil
            }
        } message: {
            Text("当前会话将从这条回复处分叉继续，原会话会完整保留在会话列表中。")
        }
        .fullScreenCover(item: $galleryPayload) { payload in
            if payload.images.count == 1, let only = payload.images.first {
                ImageAttachmentLightbox(
                    image: only,
                    title: payload.titles.first ?? "图片",
                    onEditImage: nil,
                    onClose: { galleryPayload = nil }
                )
            } else {
                ImageGalleryLightbox(
                    images: payload.images,
                    titles: payload.titles,
                    initialIndex: payload.initialIndex,
                    onClose: { galleryPayload = nil }
                )
            }
        }
    }

    private func insertQuotedText(_ excerpt: String) {
        model.queueComposerQuote(excerpt)
    }

    private func sendQuotedAsk(excerpt: String, question: String) {
        let shortExcerpt = CodegPlainText.cleanSummary(excerpt, maxChars: 240)
        let combined = "关于以下内容：\n> \(shortExcerpt)\n\n\(question)"
        let supportsBtw = session.sideQuestionAvailable
        if supportsBtw {
            Task { await session.sendBtw(question: combined) }
        } else if session.isPrompting {
            Task { await session.sendFeedback(text: combined, attachments: []) }
        } else {
            Task { await session.send(text: combined, attachments: []) }
        }
    }

    private func interactionKindLabel(_ kind: String) -> String {
        switch kind {
        case "btw": return "旁问"
        case "goal": return "目标"
        default: return kind.isEmpty ? "交互" : kind
        }
    }

    private func interactionStatusLabel(_ status: String) -> String? {
        switch status {
        case "pending": return nil
        case "completed": return "已回答"
        case "unsupported": return "不支持"
        case "failed": return "失败"
        case "unknown": return "结果未知"
        case "queued", "submitted", "delivered": return "已发送"
        case "cancel_requested": return "已请求取消"
        default: return status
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

            if session.grokInteractions.contains(where: { $0.kind != "interject" }) {
                VStack(spacing: 6) {
                    ForEach(session.grokInteractions.filter { $0.kind != "interject" }) { item in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: item.kind == "btw" ? "questionmark.circle.fill" : "scope")
                                .font(.system(size: 13))
                                .foregroundStyle(item.status == "failed" || item.status == "unsupported" ? palette.destructive : palette.accent)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(interactionKindLabel(item.kind))
                                        .font(CodegTheme.micro.weight(.semibold))
                                        .foregroundStyle(palette.accent)
                                    if item.status == "pending" {
                                        ProgressView().controlSize(.mini).tint(palette.accent)
                                        Text("思考中…")
                                            .font(CodegTheme.micro)
                                            .foregroundStyle(palette.textSecondary)
                                    } else if let label = interactionStatusLabel(item.status) {
                                        Text(label)
                                            .font(CodegTheme.micro)
                                            .foregroundStyle(item.status == "completed" ? palette.textSecondary : palette.destructive)
                                    }
                                    Spacer()
                                    Button {
                                        session.dismissInteraction(item.id)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(palette.textTertiary)
                                    }
                                    .buttonStyle(CodegButtonStyle())
                                    .accessibilityLabel("关闭提示")
                                }
                                if let text = item.text, !text.isEmpty {
                                    if item.kind == "btw" && item.status == "completed" {
                                        MarkdownText(text)
                                    } else {
                                        Text(text)
                                            .font(CodegTheme.caption)
                                            .foregroundStyle(palette.text)
                                            .textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                if let reason = item.reason, !reason.isEmpty {
                                    Text(ChatSession.interactionReasonLabel(reason) ?? reason)
                                        .font(CodegTheme.caption)
                                        .foregroundStyle(palette.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .animation(.easeInOut(duration: 0.2), value: session.grokInteractions)
            }

            if !session.queuedMessages.isEmpty {
                QueuedFollowupStrip(session: session)
            }

            LiveTurnStatsBar(
                session: session,
                live: session.liveStore,
                onTapTasks: onOpenAsyncTasks
            )

            ComposerBar(
                session: session,
                voiceUI: model.voiceUI,
                availableViewportHeight: viewportHeight,
                onOpenFolderPicker: onOpenFolderPicker,
                onOpenModelConfig: onOpenModelConfig,
                onOpenAsyncTasks: onOpenAsyncTasks
            )
            .disabled(session.isCompacting)
            ChatContextUsageBar(usage: session.contextUsage)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .background(palette.background)
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private var connectionMessage: String? {
        switch session.phase {
        case .failed(let message): return message
        case .closed: return session.errorMessage ?? "连接已断开"
        default: return nil
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, animated: Bool = true, force: Bool = false) {
        guard force || !scrollController.hasActiveExpansion else { return }
        if !force && scrollController.isUserInteracting { return }
        if force { scrollController.pinToBottom() }
        let target = { proxy.scrollTo("chat-bottom", anchor: .bottom) }
        if !animated || reduceMotion {
            target()
            DispatchQueue.main.async(execute: target)
        } else {
            withAnimation(.easeOut(duration: 0.2)) { target() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { target() }
        }
    }
}

/// Top-right Auxiliary Panel button right beside New Chat; shows a live badge when subagents exist.
private struct AuxPanelNavButton: View {
    @ObservedObject var session: ChatSession
    @Environment(\.codegPalette) private var palette
    var onOpen: (AuxiliaryPanelTab) -> Void

    private var hasRunningSubagent: Bool {
        session.visibleSubagents.contains(where: \.isRunning)
    }

    var body: some View {
        Button {
            let preferred: AuxiliaryPanelTab = hasRunningSubagent ? .subagents : .overview
            onOpen(preferred)
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 17.5, weight: .medium))
                    .foregroundStyle(hasRunningSubagent ? palette.accent : palette.text)
                    .frame(width: 36, height: 38)
                    .contentShape(Rectangle())

                if !session.visibleSubagents.isEmpty {
                    Text("\(session.visibleSubagents.count)")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 15, minHeight: 15)
                        .background(hasRunningSubagent ? palette.accent : palette.textSecondary, in: Capsule())
                        .offset(x: 2, y: 2)
                }
            }
        }
        .buttonStyle(CodegButtonStyle())
        .accessibilityLabel("打开辅助面板")
    }
}

/// Queued follow-up banner (e.g. when Antigravity cannot interject with images mid-turn):
/// lets the user see pending queued items, remove them, or immediately stop the running turn to fire the queue.
private struct QueuedFollowupStrip: View {
    @ObservedObject var session: ChatSession
    @Environment(\.codegPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text("已排队待发送 (\(session.queuedMessages.count)) · 结束或停止后自动发出")
                    .font(CodegTheme.micro.weight(.semibold))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if session.isPrompting {
                    Button {
                        Task { await session.stopTurnAndFlushQueue() }
                    } label: {
                        Text("停止并立即发送")
                            .font(CodegTheme.micro.weight(.semibold))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .background(palette.accentSoft, in: Capsule())
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            }

            ForEach(session.queuedMessages) { item in
                HStack(spacing: 8) {
                    if let firstImg = item.attachments.first(where: { $0.isImage }),
                       let data = firstImg.previewData,
                       let uiImg = UIImage(data: data) {
                        Image(uiImage: uiImg)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 28, height: 28)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    } else if !item.attachments.isEmpty {
                        Image(systemName: "paperclip")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.accent)
                            .frame(width: 24, height: 24)
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }

                    let summary: String = {
                        let t = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty { return t }
                        let imgCount = item.attachments.filter(\.isImage).count
                        if imgCount > 0 { return "[\(imgCount) 张图片]" }
                        return "[\(item.attachments.count) 个附件]"
                    }()
                    MentionInlineText(
                        text: summary,
                        fontSize: 12,
                        textColor: palette.text,
                        isDark: palette.appearance != .paper
                    )
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.text)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Button {
                        session.removeQueuedMessage(item.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(palette.textTertiary)
                            .frame(width: 22, height: 22)
                            .background(palette.surface, in: Circle())
                    }
                    .buttonStyle(CodegButtonStyle())
                    .accessibilityLabel("取消排队")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(10)
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(palette.accent.opacity(0.35), lineWidth: 0.7))
    }
}

/// Isolated bottom live-turn activity row right above the composer, mirroring Web/Desktop `LiveTurnStats`:
/// displays ticking elapsed working time ("已工作 X分 Y秒"), edited file count, and active background tasks
/// without re-rendering ChatView on every 1-second tick.
private struct LiveTurnStatsBar: View {
    @ObservedObject var session: ChatSession
    @ObservedObject var live: LiveBlocksStore
    @Environment(\.codegPalette) private var palette
    var onTapTasks: () -> Void

    private var runningAsyncCount: Int {
        session.backgroundTasks.filter {
            let st = $0.state.lowercased()
            return st == "running" || st == "in_progress" || st == "queued"
        }.count
    }

    private var editedFileCount: Int {
        var paths = Set<String>()
        for block in live.blocks {
            guard case .toolCall(let info) = block.kind else { continue }
            let lower = info.title.lowercased()
            guard lower.contains("edit") || lower.contains("write") || lower.contains("patch") else { continue }
            if let raw = info.rawInput,
               let data = raw.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for key in ["Path", "path", "file_path", "filePath", "TargetFile"] {
                    if let p = dict[key] as? String, !p.isEmpty {
                        paths.insert(p)
                        break
                    }
                }
            }
        }
        return paths.count
    }

    var body: some View {
        let active = session.isPrompting || runningAsyncCount > 0
        if active {
            HStack(spacing: 10) {
                if session.isPrompting, let startMs = session.turnStartedAtMs {
                    TimelineView(.periodic(from: .now, by: 1.0)) { context in
                        let elapsedSec = max(0, Int(context.date.timeIntervalSince1970 - Double(startMs) / 1000))
                        HStack(spacing: 4) {
                            Image(systemName: "timer")
                                .font(.system(size: 11, weight: .medium))
                            Text("已工作 \(CodegDurationFormatter.format(seconds: elapsedSec))")
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                        }
                        .foregroundStyle(palette.textSecondary)
                    }

                    let files = editedFileCount
                    if files > 0 {
                        Text("·")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textTertiary)
                        HStack(spacing: 3) {
                            Image(systemName: "doc.badge.gearshape")
                                .font(.system(size: 10.5))
                            Text("\(files) 个文件")
                                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        }
                        .foregroundStyle(palette.textSecondary)
                    }
                }

                if runningAsyncCount > 0 {
                    if session.isPrompting {
                        Text("|")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.borderStrong)
                    }
                    Button(action: onTapTasks) {
                        HStack(spacing: 4) {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(palette.accent)
                                .scaleEffect(0.75)
                            Text("\(runningAsyncCount) 项后台运行中")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(palette.accent)
                    }
                    .buttonStyle(CodegButtonStyle())
                    .accessibilityLabel("查看后台任务")
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 2)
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
                DesktopAgentIcon(agent: session.agentType, size: 16)
                    .foregroundStyle(palette.text)
                    .overlay(alignment: .bottomTrailing) {
                        Circle().fill(session.isConnected || session.isPrompting ? palette.accent : palette.warning)
                            .frame(width: 5, height: 5).offset(x: 1, y: 1)
                    }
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
