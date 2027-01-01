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

    var overviewItem: LiveActivitySnapshot? = nil
    @Environment(\.overviewScrollTarget) private var overviewTarget
    @State private var session: ChatSession?
    @State private var retainedRoute: ChatRoute?
    @State private var missing = false
    @State private var unavailable = false
    @State private var booting = false
    @State private var showModelConfig = false
    @State private var showFolderPicker = false
    @State private var showAsyncTaskSheet = false
    @State private var scrollTargetTurnId: String? = nil
    @State private var scrollTargetHighlightQuery: String? = nil

    // Isolated controller (NOT @ObservedObject on ChatView) so aux panel transitions never re-render ChatView
    @State private var auxController = AuxPanelController()

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                topNavBar
                if let session { ChatTurnSummary(session: session) }
                contentBody
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background.ignoresSafeArea())

            AuxiliaryPanelOverlay(
                controller: auxController,
                session: session,
                onJumpToTurn: { turnId, query in
                    guard let current = session else { return }
                    Task {
                        if await current.resolveNavTarget(turnId), session === current {
                            scrollTargetHighlightQuery = query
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
            guard overviewItem == nil, shouldOpen else { return }
            model.pendingOpenAuxOverview = false
            auxController.open(tab: .overview)
        }
        .task(id: route) {
            auxController.bridge = auxBridge
            if let item = overviewItem {
                await loadOverview(item)
                return
            }
            if retainedRoute == route, session != nil { retainedRoute = nil; return }
            retainedRoute = nil
            model.leaveChat(session)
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
            guard overviewItem == nil else { return }
            model.leaveChat(session)
            session = nil
            Task { await ensureSession() }
        }
        .onDisappear {
            auxController.close()
            if overviewItem != nil {
                if let session { model.closeOverviewChat(session) }
            } else if model.overviewBoard.visible { retainedRoute = route }
            else { model.leaveChat(session) }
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
                Image(systemName: overviewItem == nil ? "line.3.horizontal" : "xmark")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(palette.text)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel(overviewItem == nil ? "打开侧栏" : "关闭会话，返回全览")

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
                scrollTargetTurnId: $scrollTargetTurnId,
                scrollTargetHighlightQuery: $scrollTargetHighlightQuery,
                isOverview: overviewItem != nil
            )
            .modifier(GrokChildHost(session: session))
            .id(ObjectIdentifier(session))
        } else if let item = overviewItem, unavailable {
            VStack {
                Text("暂时无法打开会话")
                Button("重试") { Task { await loadOverview(item) } }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { overviewTarget?.showContent?() }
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

    private func loadOverview(_ item: LiveActivitySnapshot) async {
        unavailable = false
        do {
            let chat = try await model.openOverviewChat(item)
            guard !Task.isCancelled else { model.closeOverviewChat(chat); return }
            session = chat
            if chat.connectionId == nil { await chat.start() }
            else if chat.turns.isEmpty && !chat.isLoadingHistory { await chat.loadHistory() }
        } catch { if !Task.isCancelled { unavailable = true } }
    }

    private func ensureSession() async {
        guard overviewItem == nil, session == nil, !booting else { return }
        if model.activeServer == nil || !model.hasToken {
            unavailable = true
            return
        }
        unavailable = false
        if let id = route.conversationId {
            if let conversation = model.warmConversationSummary(id: id) {
                await boot(conversation, existingConversationId: id)
                return
            }
            if model.hasWarmLiveSession(id: id) {
                await boot(nil, existingConversationId: id)
                return
            }
            if model.isLoadingList || model.phase == .connecting || model.phase == .idle || model.phase == .recovering || model.listError != nil {
                return
            }
            // Fetch directly from server before concluding the conversation is missing
            // (handles brand-new Grok/Codex sessions opened via Dynamic Island or notification).
            if let fetched = await model.resolveConversationSummary(id: id) {
                await boot(fetched, existingConversationId: id)
                return
            }
            missing = true
            return
        }
        await boot(nil, existingConversationId: nil)
    }

    private func boot(_ conversation: DbConversationSummary?, existingConversationId: Int? = nil) async {
        guard session == nil, !booting else { return }
        booting = true
        guard let created = model.makeSession(
            conversation: conversation,
            agentType: route.agentType,
            folderId: route.folderId,
            existingConversationId: existingConversationId
        ) else {
            booting = false
            unavailable = true
            return
        }
        missing = false
        unavailable = false
        created.beginOpeningHistory()
        session = created
        booting = false
        await created.start()
    }
}

enum ChatScrollWriter: String, Equatable {
    case none
    case userDrag
    case userInertia
    case expandAnchor
    case collapseRestore
    case prependAnchor
    case manualScrollToBottom
    case autoFollow
    case initialSnap
    case turnJump
}

#if DEBUG
struct ChatScrollDiagnosticEntry: Equatable {
    let sessionKey: String
    let generation: UInt64
    let writer: ChatScrollWriter
    let event: String
    let turnId: String?
    let groupId: String?
    let offsetBefore: CGFloat
    let offsetAfter: CGFloat
    let minOffset: CGFloat
    let maxOffset: CGFloat
    let headerYBefore: CGFloat?
    let headerYAfter: CGFloat?
    let stickToBottom: Bool
    let isUserInteracting: Bool
    let note: String?
}
#endif

private final class ChatDisplayLinkProxy: NSObject {
    weak var owner: ChatScrollController?
    init(owner: ChatScrollController) { self.owner = owner }
    @objc func tick(_ link: CADisplayLink) {
        guard let owner else {
            link.invalidate()
            return
        }
        owner.handleDisplayLinkTick(link)
    }
}

// Observe the press without competing with buttons, selection or the scroll pan.
private final class TranscriptPressObserver: UIGestureRecognizer {
    weak var owner: ChatScrollController?
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        owner?.press.begin()
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func reset() {
        super.reset()
        owner?.press.end()
    }
}

@Observable final class TranscriptPress {
    @ObservationIgnored weak var source: LiveBlocksStore?
    private(set) var frozen: [LiveBlock]?
    func begin() { if frozen == nil { frozen = source?.blocks } }
    func end() { if frozen != nil { frozen = nil } }
}

final class ChatScrollController: NSObject, ObservableObject, UIGestureRecognizerDelegate {
    let press = TranscriptPress()
    private weak var pressObserver: TranscriptPressObserver?
    struct ExpansionAnchor: Equatable {
        let sessionKey: String
        let turnId: String
        let groupId: String
        let headerScrollId: String
        let targetViewportY: CGFloat?
        let generation: UInt64
    }

    struct PrependAnchor: Equatable {
        let sessionKey: String
        let generation: UInt64
        let anchorTurnId: String?
        let targetViewportY: CGFloat?
        let contentHeightBefore: CGFloat
        let offsetBefore: CGFloat
        var applied: Bool
    }

    private struct SmoothScrollState {
        let sessionKey: String
        let generation: UInt64
        let startOffsetY: CGFloat
        var startTime: CFTimeInterval?
        let duration: CFTimeInterval
    }

    private final class WeakView {
        weak var value: UIView?
        init(_ value: UIView) { self.value = value }
    }

    weak var scrollView: UIScrollView?
    @Published private(set) var isNearBottom = true
    private(set) var sessionKey: String = ""
    private(set) var operationGeneration: UInt64 = 0
    private(set) var activeWriter: ChatScrollWriter = .none
    private(set) var stickToBottom = true
    private(set) var latestTurnId: String? = nil
    private var expandedGroupTurnIds: [String: String] = [:]
    private var historicalExpansionLocksFollow = false
    private var anchors: [String: ExpansionAnchor] = [:]
    private var capsuleViews: [String: WeakView] = [:]
    private var turnAnchorViews: [String: WeakView] = [:]
    private var activeExpandGroupId: String?
    private var activeExpandTurnId: String?
    private var prependAnchor: PrependAnchor?
    private var prependFallbackGeneration: UInt64?
    private var lastObservedOffsetY: CGFloat?
    private var lastObservedDistanceFromBottom: CGFloat?
    private var dismissedKeyboardForCurrentDrag = false
    private weak var keyboardTapRecognizer: UITapGestureRecognizer?
    private var offsetObservation: NSKeyValueObservation?
    private var sizeObservation: NSKeyValueObservation?
    private var boundsObservation: NSKeyValueObservation?
    private var insetObservation: NSKeyValueObservation?
    private var initialLayoutQueued = false
    private var lastGeometryLog: TimeInterval = 0
    private var pendingNear: Bool?
    private var nearPublishScheduled = false
    private var pendingWorkItems: [DispatchWorkItem] = []
    private var isApplyingProgrammaticOffset = false
    private var displayLink: CADisplayLink?
    private var smoothScrollState: SmoothScrollState?
    private var collapseTurnFallbackGeneration: UInt64?
    /// 向上滑近顶部边缘时的流式分页回调（仅用户主动滚动触发）。
    var onReachTopEdge: (() -> Void)?
    /// 向下滑近底部边缘时的流式分页回调（仅历史回看窗口且用户主动滚动触发）。
    var onReachBottomEdge: (() -> Void)?
    private var lastTopEdgeTrigger: TimeInterval = 0
    private var lastBottomEdgeTrigger: TimeInterval = 0
    private var topEdgeArmed = true
    private var bottomEdgeArmed = true
    /// Test hook to simulate UIKit tracking/dragging/decelerating flags deterministically.
    var interactionStateProvider: ((UIScrollView) -> (tracking: Bool, dragging: Bool, decelerating: Bool))?

    #if DEBUG
    private(set) var debugDiagnostics: [ChatScrollDiagnosticEntry] = []
    private let maxDebugDiagnostics = 240

    func clearDebugDiagnostics() {
        debugDiagnostics.removeAll()
    }
    #endif

    deinit {
        for item in pendingWorkItems { item.cancel() }
        displayLink?.invalidate()
    }

    var hasActiveExpansion: Bool { !expandedGroupTurnIds.isEmpty }
    var hasHistoricalExpansion: Bool {
        expandedGroupTurnIds.values.contains { !isLatestTurn($0) }
    }
    var hasLatestTurnExpansion: Bool {
        expandedGroupTurnIds.values.contains { isLatestTurn($0) }
    }
    var blocksAutoFollowForExpansion: Bool {
        historicalExpansionLocksFollow && hasHistoricalExpansion
    }
    var shouldAutoFollow: Bool {
        stickToBottom
            && !blocksAutoFollowForExpansion
            && !isUserInteracting
            && press.frozen == nil
            && !isBlockingAutoFollowWriter
    }
    var isSmoothScrollingToBottom: Bool { activeWriter == .manualScrollToBottom && smoothScrollState != nil }
    var isUserInteracting: Bool {
        guard let sv = scrollView else { return false }
        return isUserInteracting(sv)
    }

    private var isBlockingAutoFollowWriter: Bool {
        activeWriter == .manualScrollToBottom
            || activeWriter == .expandAnchor
            || activeWriter == .collapseRestore
            || activeWriter == .prependAnchor
            || activeWriter == .turnJump
    }

    func isLatestTurn(_ turnId: String) -> Bool {
        if let latestTurnId {
            return turnId == latestTurnId
        }
        return turnId == LiveTurnView.outerAnchorId
    }

    func updateLatestTurnId(_ nextTurnId: String?, hasLiveTurn: Bool) {
        if !hasLiveTurn {
            let staleLiveIds = expandedGroupTurnIds.compactMap { groupId, turnId in
                turnId == LiveTurnView.outerAnchorId ? groupId : nil
            }
            for groupId in staleLiveIds {
                expandedGroupTurnIds.removeValue(forKey: groupId)
                anchors.removeValue(forKey: groupId)
            }
        }
        let changed = latestTurnId != nextTurnId
        latestTurnId = nextTurnId
        if !hasHistoricalExpansion {
            historicalExpansionLocksFollow = false
        } else if changed && !stickToBottom {
            historicalExpansionLocksFollow = true
        }
    }

    private func interactionFlags(_ sv: UIScrollView) -> (tracking: Bool, dragging: Bool, decelerating: Bool) {
        if let provider = interactionStateProvider {
            return provider(sv)
        }
        return (sv.isTracking, sv.isDragging, sv.isDecelerating)
    }

    private func isUserInteracting(_ sv: UIScrollView) -> Bool {
        let flags = interactionFlags(sv)
        return flags.tracking || flags.dragging || flags.decelerating
    }

    func configureSession(_ key: String) {
        guard key != sessionKey else { return }
        cancelPendingOperations(nextWriter: .none, reason: "session_switch")
        sessionKey = key
        latestTurnId = nil
        expandedGroupTurnIds.removeAll()
        historicalExpansionLocksFollow = false
        anchors.removeAll()
        capsuleViews.removeAll()
        turnAnchorViews.removeAll()
        topEdgeArmed = true
        bottomEdgeArmed = true
        lastTopEdgeTrigger = 0
        lastBottomEdgeTrigger = 0
        if let sv = scrollView {
            lastObservedOffsetY = sv.contentOffset.y
            lastObservedDistanceFromBottom = distanceFromBottom(sv)
            let near = distanceFromBottom(sv) <= 24
            stickToBottom = near
            publishNear(near)
            recordDebug(
                writer: .none,
                event: "session_reset",
                turnId: nil,
                groupId: nil,
                offsetBefore: sv.contentOffset.y,
                offsetAfter: sv.contentOffset.y,
                sv: sv,
                headerYBefore: nil,
                headerYAfter: nil,
                note: key
            )
        } else {
            stickToBottom = true
        }
    }

    // Scroll view observation and SwiftUI layout callbacks both run on the main thread.
    func trace(_ event: String, sampled: Bool = false) {
        MainActor.assumeIsolated {
            guard ClientLog.shared.collecting else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if sampled, now - lastGeometryLog < 0.25 { return }
            if sampled { lastGeometryLog = now }
            let prefix = "\(sessionKey) \(event) gen=\(operationGeneration) writer=\(activeWriter.rawValue) stick=\(stickToBottom)"
            guard let sv = scrollView else { ClientLog.shared.record("scroll", "\(prefix) attached=false"); return }
            let inset = sv.adjustedContentInset
            let size = sv.contentSize, view = sv.bounds.size
            let geometry = "content=\(size.width.rounded())x\(size.height.rounded()) viewport=\(view.width.rounded())x\(view.height.rounded())"
            let position = "y=\(sv.contentOffset.y.rounded()) range=\(minOffset(sv).rounded())...\(maxOffset(sv).rounded()) inset=\(inset.top.rounded())/\(inset.bottom.rounded())"
            ClientLog.shared.record("scroll", "\(prefix) \(geometry) \(position) touch=\(isUserInteracting(sv)) window=\(sv.window != nil)")
        }
    }

    func attach(to sv: UIScrollView) {
        guard scrollView !== sv else {
            disableDescendantScrollsToTop(in: sv)
            return
        }
        if let observer = pressObserver {
            observer.view?.removeGestureRecognizer(observer)
            press.end()
        }
        if let prev = scrollView, let tap = keyboardTapRecognizer {
            prev.removeGestureRecognizer(tap)
            keyboardTapRecognizer = nil
        }
        offsetObservation = nil
        sizeObservation = nil
        scrollView = sv
        sv.scrollsToTop = true
        sv.keyboardDismissMode = .onDrag
        sv.alwaysBounceVertical = true
        disableDescendantScrollsToTop(in: sv)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTranscriptTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delegate = self
        sv.addGestureRecognizer(tap)
        let observer = TranscriptPressObserver(target: nil, action: nil)
        observer.owner = self
        observer.cancelsTouchesInView = false
        observer.delaysTouchesBegan = false
        observer.delaysTouchesEnded = false
        sv.addGestureRecognizer(observer)
        pressObserver = observer
        keyboardTapRecognizer = tap

        lastObservedOffsetY = sv.contentOffset.y
        lastObservedDistanceFromBottom = distanceFromBottom(sv)

        boundsObservation = sv.observe(\.bounds, options: [.old, .new]) { [weak self] sv, change in
            guard change.oldValue?.size != change.newValue?.size else { return }
            self?.handleViewportChange(sv)
        }
        insetObservation = sv.observe(\.adjustedContentInset, options: [.new]) { [weak self] sv, _ in
            self?.handleViewportChange(sv)
        }
        offsetObservation = sv.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
            self?.handleOffsetChange(sv)
        }
        sizeObservation = sv.observe(\.contentSize, options: [.new]) { [weak self] sv, _ in
            self?.handleSizeChange(sv)
        }
        let near = distanceFromBottom(sv) <= 24
        if activeWriter == .none && !blocksAutoFollowForExpansion {
            stickToBottom = near
        }
        publishNear(near)
        trace("attached")
        scheduleInitialLayout()
    }

    /// Ensures only the primary transcript `UIScrollView` handles iOS status-bar taps by
    /// turning off `scrollsToTop` on every nested scroll view (horizontal strips, code blocks, etc.).
    func disableDescendantScrollsToTop(in root: UIScrollView) {
        if !root.scrollsToTop { root.scrollsToTop = true }
        var stack: [UIView] = root.subviews
        while let view = stack.popLast() {
            if let nested = view as? UIScrollView, nested.scrollsToTop {
                nested.scrollsToTop = false
            }
            stack.append(contentsOf: view.subviews)
        }
    }

    @objc private func handleTranscriptTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, let sv = scrollView else { return }
        dismissKeyboardIfNeeded(in: sv)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    private func dismissKeyboardIfNeeded(in sv: UIScrollView) {
        guard let window = sv.window else { return }
        window.endEditing(true)
    }

    func isBouncing(_ sv: UIScrollView) -> Bool {
        sv.contentOffset.y > maxOffset(sv) + 0.5 || sv.contentOffset.y < minOffset(sv) - 0.5
    }

    func minOffset(_ sv: UIScrollView) -> CGFloat {
        -sv.adjustedContentInset.top
    }

    func maxOffset(_ sv: UIScrollView) -> CGFloat {
        let minY = minOffset(sv)
        return max(minY, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
    }

    func clampedOffset(_ y: CGFloat, in sv: UIScrollView) -> CGFloat {
        let minY = minOffset(sv)
        let maxY = maxOffset(sv)
        guard y.isFinite else { return minY }
        return min(max(y, minY), maxY)
    }

    func distanceFromBottom(_ sv: UIScrollView) -> CGFloat {
        maxOffset(sv) - sv.contentOffset.y
    }

    func headerViewportY(for groupId: String, in sv: UIScrollView) -> CGFloat? {
        guard let view = capsuleViews[groupId]?.value,
              view.isDescendant(of: sv),
              !view.isHidden,
              view.bounds.height > 0 else { return nil }
        if sv.window != nil && view.window == nil { return nil }
        let rectInContent = view.convert(view.bounds, to: sv)
        let y = rectInContent.minY - sv.contentOffset.y
        return y.isFinite ? y : nil
    }

    private func isHeaderVisibleOnScreen(viewportY: CGFloat, headerHeight: CGFloat, in sv: UIScrollView) -> Bool {
        let topVisible = sv.adjustedContentInset.top
        let bottomVisible = sv.bounds.height - sv.adjustedContentInset.bottom
        guard bottomVisible > topVisible else { return false }
        let headerBottom = viewportY + max(headerHeight, 24)
        return headerBottom > topVisible + 2 && viewportY < bottomVisible - 2
    }

    private func recomputeNearBottom(_ sv: UIScrollView) {
        let threshold: CGFloat = (pendingNear ?? isNearBottom) ? 32 : 12
        publishNear(distanceFromBottom(sv) <= threshold)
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

    private func cancelPendingOperations(nextWriter: ChatScrollWriter = .none, reason: String) {
        for item in pendingWorkItems {
            item.cancel()
        }
        pendingWorkItems.removeAll()
        initialLayoutQueued = false
        stopSmoothScrollLink()
        smoothScrollState = nil
        activeExpandGroupId = nil
        activeExpandTurnId = nil
        prependAnchor = nil
        prependFallbackGeneration = nil
        let previousWriter = activeWriter
        operationGeneration &+= 1
        activeWriter = nextWriter
        trace(reason)
        if previousWriter != .none, let sv = scrollView {
            recordDebug(
                writer: nextWriter,
                event: "cancel_\(previousWriter.rawValue)",
                turnId: nil,
                groupId: nil,
                offsetBefore: sv.contentOffset.y,
                offsetAfter: sv.contentOffset.y,
                sv: sv,
                headerYBefore: nil,
                headerYAfter: nil,
                note: reason
            )
        }
    }

    private func schedule(after delay: TimeInterval, block: @escaping () -> Void) {
        let work = DispatchWorkItem(block: block)
        pendingWorkItems.append(work)
        if delay <= 0 {
            DispatchQueue.main.async(execute: work)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func stopSmoothScrollLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @discardableResult
    private func applyOffset(
        _ desiredY: CGFloat,
        in sv: UIScrollView,
        writer: ChatScrollWriter,
        event: String,
        turnId: String? = nil,
        groupId: String? = nil,
        headerYBefore: CGFloat? = nil,
        note: String? = nil
    ) -> CGFloat {
        let beforeY = sv.contentOffset.y
        let clamped = clampedOffset(desiredY, in: sv)
        if abs(beforeY - clamped) > 0.25 {
            isApplyingProgrammaticOffset = true
            sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: clamped), animated: false)
            isApplyingProgrammaticOffset = false
        }
        let afterY = sv.contentOffset.y
        lastObservedOffsetY = afterY
        lastObservedDistanceFromBottom = distanceFromBottom(sv)
        if writer != .autoFollow && writer != .manualScrollToBottom {
            trace("\(event) from=\(beforeY.rounded()) target=\(clamped.rounded())")
        }
        let headerAfter = groupId.flatMap { headerViewportY(for: $0, in: sv) }
        recordDebug(
            writer: writer,
            event: event,
            turnId: turnId,
            groupId: groupId,
            offsetBefore: beforeY,
            offsetAfter: afterY,
            sv: sv,
            headerYBefore: headerYBefore,
            headerYAfter: headerAfter,
            note: note
        )
        return afterY
    }

    private func handleOffsetChange(_ sv: UIScrollView) {
        let currentY = sv.contentOffset.y
        let currentDist = distanceFromBottom(sv)
        let near = currentDist <= 24
        if isApplyingProgrammaticOffset {
            lastObservedOffsetY = currentY
            lastObservedDistanceFromBottom = currentDist
            publishNear(near)
            return
        }
        let prevY = lastObservedOffsetY
        let prevDist = lastObservedDistanceFromBottom
        lastObservedOffsetY = currentY
        lastObservedDistanceFromBottom = currentDist

        let flags = interactionFlags(sv)
        if flags.tracking && !flags.dragging && press.frozen != nil {
            recomputeNearBottom(sv)
            return
        }
        if flags.tracking || flags.dragging {
            if activeWriter != .userDrag {
                dismissedKeyboardForCurrentDrag = false
                cancelPendingOperations(nextWriter: .userDrag, reason: "user_drag")
            }
            if flags.dragging && !dismissedKeyboardForCurrentDrag {
                dismissedKeyboardForCurrentDrag = true
                dismissKeyboardIfNeeded(in: sv)
            }
            stickToBottom = blocksAutoFollowForExpansion ? false : near
        } else if flags.decelerating {
            dismissedKeyboardForCurrentDrag = false
            if activeWriter != .userInertia {
                cancelPendingOperations(nextWriter: .userInertia, reason: "user_inertia")
            }
            stickToBottom = blocksAutoFollowForExpansion ? false : near
        } else {
            dismissedKeyboardForCurrentDrag = false
            if activeWriter == .userDrag || activeWriter == .userInertia {
                activeWriter = .none
                // 用户拖拽或惯性滚动结束时严格以当前是否贴近底部为准，避免上滑后被意外拉回底部。
                stickToBottom = !blocksAutoFollowForExpansion && near
            } else if activeWriter == .expandAnchor {
                // Keep the tapped header in place as lazy rows resolve their heights.
                pinActiveExpansionIfNeeded(in: sv, event: "expand_sync_offset")
                recomputeNearBottom(sv)
                return
            } else if activeWriter == .prependAnchor {
                // Counteract SwiftUI shifting offset while older turns are being prepended.
                pinActivePrependIfNeeded(in: sv, event: "prepend_sync_offset")
                recomputeNearBottom(sv)
                return
            } else if let prevY, let prevDist,
                      currentY < prevY - 0.5,
                      currentDist > prevDist + 0.5,
                      currentDist > 1 {
                // System-initiated upward scroll (e.g., iOS status-bar tap `scrollsToTop`),
                // where UIKit animates contentOffset without setting tracking/dragging/decelerating.
                if activeWriter == .autoFollow || activeWriter == .initialSnap || activeWriter == .manualScrollToBottom {
                    cancelPendingOperations(nextWriter: .none, reason: "status_bar_scroll_to_top")
                } else {
                    stopSmoothScrollLink()
                }
                stickToBottom = false
                recordDebug(
                    writer: .none,
                    event: "external_scroll_up",
                    turnId: nil,
                    groupId: nil,
                    offsetBefore: prevY,
                    offsetAfter: currentY,
                    sv: sv,
                    headerYBefore: nil,
                    headerYAfter: nil,
                    note: "dist=\(Int(currentDist))"
                )
            }
        }
        recomputeNearBottom(sv)
        checkPaginationEdges(sv, currentY: currentY, currentDist: currentDist)
    }

    /// 供外部分页加载完成后重新解锁边缘触发，允许用户在顶/底部继续连续拉取。
    func rearmTopEdge() {
        topEdgeArmed = true
    }

    func rearmBottomEdge() {
        bottomEdgeArmed = true
    }

    /// 检测用户主动滚动是否接近顶部或底部边缘，触发无按钮流式分页。
    private func checkPaginationEdges(_ sv: UIScrollView, currentY: CGFloat, currentDist: CGFloat) {
        guard activeWriter == .userDrag || activeWriter == .userInertia,
              sv.bounds.height > 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let distanceFromTop = currentY - minOffset(sv)
        if distanceFromTop > 260 {
            topEdgeArmed = true
        } else if distanceFromTop <= 160, topEdgeArmed, now - lastTopEdgeTrigger >= 0.35 {
            topEdgeArmed = false
            lastTopEdgeTrigger = now
            DispatchQueue.main.async { [weak self] in
                self?.onReachTopEdge?()
            }
        }
        if currentDist > 260 {
            bottomEdgeArmed = true
        } else if currentDist <= 160, bottomEdgeArmed, now - lastBottomEdgeTrigger >= 0.35 {
            bottomEdgeArmed = false
            lastBottomEdgeTrigger = now
            DispatchQueue.main.async { [weak self] in
                self?.onReachBottomEdge?()
            }
        }
    }

    private func handleViewportChange(_ sv: UIScrollView) {
        trace("viewport_change", sampled: true)
        if activeWriter == .initialSnap { scheduleInitialLayout(); return }
        guard sv.bounds.height > 0 else { return }
        // UIKit already animates keyboard insets. A second animation trails the viewport.
        handleSizeChange(sv, smooth: false)
    }

    private func handleSizeChange(_ sv: UIScrollView, smooth: Bool = true) {
        if activeWriter == .initialSnap { scheduleInitialLayout(); return }
        trace("size_change", sampled: true)
        let flags = interactionFlags(sv)
        let interacting = flags.tracking || flags.dragging || flags.decelerating
        if !interacting && (activeWriter == .userDrag || activeWriter == .userInertia) {
            activeWriter = .none
        }
        if activeWriter == .expandAnchor && !interacting {
            pinActiveExpansionIfNeeded(in: sv, event: "expand_sync_size")
            recomputeNearBottom(sv)
            return
        }
        if activeWriter == .prependAnchor && !interacting {
            pinActivePrependIfNeeded(in: sv, event: "prepend_sync_size")
            recomputeNearBottom(sv)
            return
        }
        if isBlockingAutoFollowWriter {
            recordDebug(
                writer: .autoFollow,
                event: "yield_size_change",
                turnId: nil,
                groupId: nil,
                offsetBefore: sv.contentOffset.y,
                offsetAfter: sv.contentOffset.y,
                sv: sv,
                headerYBefore: nil,
                headerYAfter: nil,
                note: "owner=\(activeWriter.rawValue)"
            )
            recomputeNearBottom(sv)
            return
        }
        if blocksAutoFollowForExpansion {
            if !interacting {
                recordDebug(
                    writer: .autoFollow,
                    event: "yield_size_change",
                    turnId: nil,
                    groupId: nil,
                    offsetBefore: sv.contentOffset.y,
                    offsetAfter: sv.contentOffset.y,
                    sv: sv,
                    headerYBefore: nil,
                    headerYAfter: nil,
                    note: "historical_expansion"
                )
            }
            recomputeNearBottom(sv)
            return
        }
        if stickToBottom, !interacting, press.frozen == nil {
            // Never interrupt an active rubber-band bounce on contentSize growth.
            if smooth && isBouncing(sv) {
                recomputeNearBottom(sv)
                return
            }
            let target = maxOffset(sv)
            if abs(sv.contentOffset.y - target) > 0.5 {
                if smooth, sv.window != nil, activeWriter == .none, target > sv.contentOffset.y,
                   !UIAccessibility.isReduceMotionEnabled {
                    if displayLink == nil {
                        let proxy = ChatDisplayLinkProxy(owner: self)
                        let link = CADisplayLink(target: proxy, selector: #selector(ChatDisplayLinkProxy.tick(_:)))
                        link.add(to: .main, forMode: .common)
                        displayLink = link
                    }
                    publishNear(true)
                    return
                }
                applyOffset(target, in: sv, writer: .autoFollow, event: "auto_follow_size_change")
            }
        }
        recomputeNearBottom(sv)
    }

    func registerCapsule(_ id: String, view: UIView) {
        capsuleViews[id] = WeakView(view)
    }

    func registerTurnAnchor(_ turnId: String, view: UIView) {
        turnAnchorViews[turnId] = WeakView(view)
    }

    func turnViewportY(for turnId: String, in sv: UIScrollView) -> CGFloat? {
        guard let view = turnAnchorViews[turnId]?.value,
              view.isDescendant(of: sv),
              !view.isHidden,
              view.bounds.height > 0 else { return nil }
        if sv.window != nil && view.window == nil { return nil }
        let rectInContent = view.convert(view.bounds, to: sv)
        let y = rectInContent.minY - sv.contentOffset.y
        return y.isFinite ? y : nil
    }

    func pinToBottom() {
        stickToBottom = true
    }

    func detachFollow() {
        cancelPendingOperations(nextWriter: .none, reason: "detach_follow")
        stickToBottom = false
    }

    @discardableResult
    func beginTurnJump() -> (sessionKey: String, generation: UInt64) {
        cancelPendingOperations(nextWriter: .turnJump, reason: "turn_jump")
        stickToBottom = false
        return (sessionKey, operationGeneration)
    }

    func finishTurnJump(sessionKey scope: String, generation gen: UInt64) {
        guard scope == sessionKey, gen == operationGeneration, activeWriter == .turnJump else { return }
        activeWriter = .none
        if let sv = scrollView {
            recomputeNearBottom(sv)
        }
    }

    func canExecuteOperation(sessionKey scope: String, generation gen: UInt64) -> Bool {
        guard scope == sessionKey, gen == operationGeneration else { return false }
        if let sv = scrollView, isUserInteracting(sv) { return false }
        return true
    }

    func requestInitialBottom() {
        guard !isUserInteracting else { return }
        cancelPendingOperations(nextWriter: .initialSnap, reason: "open target=chat-bottom anchor=bottom")
        stickToBottom = true
        scheduleInitialLayout()
    }

    private func scheduleInitialLayout() {
        guard activeWriter == .initialSnap, !initialLayoutQueued, scrollView != nil else { return }
        initialLayoutQueued = true
        let scope = sessionKey, generation = operationGeneration
        schedule(after: 0) { [weak self] in
            guard let self, self.sessionKey == scope, self.operationGeneration == generation,
                  self.activeWriter == .initialSnap else { return }
            defer { self.initialLayoutQueued = false }
            guard let sv = self.scrollView else { return }
            guard self.activeWriter == .initialSnap, self.operationGeneration == generation else { return }
            guard !self.isUserInteracting else { self.activeWriter = .none; return }
            guard sv.bounds.height > 0, sv.bounds.width > 0, sv.contentSize.height > 0 else {
                self.trace("wait_for_layout")
                return // The next bounds/content observation resumes this request.
            }
            self.applyOffset(self.maxOffset(sv), in: sv, writer: .initialSnap, event: "first_layout")
            self.activeWriter = .none
            self.recomputeNearBottom(sv)
        }
    }

    func snapToBottomImmediate(fallbackScroll: (() -> Void)? = nil) {
        cancelPendingOperations(nextWriter: .initialSnap, reason: "initial_snap")
        let scope = sessionKey
        let gen = operationGeneration
        historicalExpansionLocksFollow = false
        stickToBottom = true
        if let sv = scrollView {
            sv.layoutIfNeeded()
            applyOffset(maxOffset(sv), in: sv, writer: .initialSnap, event: "initial_snap")
            recomputeNearBottom(sv)
            schedule(after: 0) { [weak self] in
                guard let self, self.canExecuteOperation(sessionKey: scope, generation: gen),
                      self.activeWriter == .initialSnap, let sv = self.scrollView else { return }
                sv.layoutIfNeeded()
                self.applyOffset(self.maxOffset(sv), in: sv, writer: .initialSnap, event: "initial_snap_settle")
                self.activeWriter = .none
                self.recomputeNearBottom(sv)
            }
        } else {
            fallbackScroll?()
            activeWriter = .none
        }
    }

    func scrollToBottom(animated: Bool, reduceMotion: Bool = false, fallbackScroll: (() -> Void)? = nil) {
        guard let sv = scrollView else {
            stickToBottom = true
            fallbackScroll?()
            return
        }
        cancelPendingOperations(nextWriter: .manualScrollToBottom, reason: "manual_scroll_to_bottom")
        let scope = sessionKey
        let gen = operationGeneration

        // Halt any coasting inertia cleanly before driving the smooth glide.
        let flags = interactionFlags(sv)
        if flags.decelerating {
            isApplyingProgrammaticOffset = true
            sv.setContentOffset(sv.contentOffset, animated: false)
            isApplyingProgrammaticOffset = false
        }

        let startY = sv.contentOffset.y
        let targetY = maxOffset(sv)
        let distance = abs(targetY - startY)

        if !animated || reduceMotion || distance <= 1.0 {
            applyOffset(
                targetY,
                in: sv,
                writer: .manualScrollToBottom,
                event: reduceMotion ? "manual_bottom_reduce_motion" : "manual_bottom_snap"
            )
            activeWriter = .none
            historicalExpansionLocksFollow = false
            stickToBottom = true
            recomputeNearBottom(sv)
            return
        }

        // Disable auto-follow while smooth scrolling; restore it only on natural completion.
        stickToBottom = false
        let duration = min(0.42, max(0.22, Double(distance) / 4500.0 + 0.22))
        smoothScrollState = SmoothScrollState(
            sessionKey: scope,
            generation: gen,
            startOffsetY: startY,
            startTime: nil,
            duration: duration
        )
        recordDebug(
            writer: .manualScrollToBottom,
            event: "manual_bottom_start",
            turnId: nil,
            groupId: nil,
            offsetBefore: startY,
            offsetAfter: startY,
            sv: sv,
            headerYBefore: nil,
            headerYAfter: nil,
            note: "dist=\(Int(distance)) dur=\(String(format: "%.2f", duration))"
        )
        let proxy = ChatDisplayLinkProxy(owner: self)
        let link = CADisplayLink(target: proxy, selector: #selector(ChatDisplayLinkProxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    fileprivate func handleDisplayLinkTick(_ link: CADisplayLink) {
        if smoothScrollState != nil { stepSmoothScroll(at: link.timestamp); return }
        guard let sv = scrollView, sv.window != nil, shouldAutoFollow, !isBouncing(sv) else {
            stopSmoothScrollLink()
            if let sv = scrollView { recomputeNearBottom(sv) }
            return
        }
        let remaining = distanceFromBottom(sv)
        if remaining <= 0.5 {
            stopSmoothScrollLink()
            recomputeNearBottom(sv)
            return
        }
        let fraction = 1 - exp(-max(0.001, link.targetTimestamp - link.timestamp) * 22)
        // The first resolved Markdown layout can grow by many screens. Snap once on
        // the display tick instead of animating through all the intermediate rows.
        let snap = remaining <= 1 || remaining > sv.bounds.height
        let y = snap ? maxOffset(sv) : sv.contentOffset.y + remaining * CGFloat(fraction)
        applyOffset(y, in: sv, writer: .autoFollow, event: "stream_tick")
        publishNear(true)
        if snap { stopSmoothScrollLink() }
    }

    func stepSmoothScroll(at timestamp: CFTimeInterval) {
        guard var state = smoothScrollState,
              let sv = scrollView,
              state.sessionKey == sessionKey,
              state.generation == operationGeneration,
              activeWriter == .manualScrollToBottom else {
            stopSmoothScrollLink()
            smoothScrollState = nil
            return
        }

        let flags = interactionFlags(sv)
        if flags.tracking || flags.dragging || press.frozen != nil {
            cancelPendingOperations(nextWriter: .userDrag, reason: "manual_bottom_user_interrupt")
            stickToBottom = false
            recomputeNearBottom(sv)
            return
        }

        let startTime: CFTimeInterval
        if let existing = state.startTime {
            startTime = existing
        } else {
            startTime = timestamp
            state.startTime = timestamp
            smoothScrollState = state
        }

        let elapsed = max(0, timestamp - startTime)
        let progress = state.duration > 0 ? min(1.0, elapsed / state.duration) : 1.0
        let eased = 1.0 - pow(1.0 - progress, 3.0)
        let liveTarget = maxOffset(sv)
        let nextY = state.startOffsetY + (liveTarget - state.startOffsetY) * CGFloat(eased)

        if progress >= 1.0 || abs(liveTarget - nextY) <= 0.5 {
            applyOffset(liveTarget, in: sv, writer: .manualScrollToBottom, event: "manual_bottom_finish")
            stopSmoothScrollLink()
            smoothScrollState = nil
            activeWriter = .none
            historicalExpansionLocksFollow = false
            stickToBottom = true
            recomputeNearBottom(sv)
            return
        }

        applyOffset(nextY, in: sv, writer: .manualScrollToBottom, event: "manual_bottom_tick")
        recomputeNearBottom(sv)
    }

    func beginExpansion(turnId: String, groupId: String, headerScrollId: String) {
        cancelPendingOperations(nextWriter: .expandAnchor, reason: "begin_expansion")
        let scope = sessionKey
        let gen = operationGeneration
        stickToBottom = false
        activeExpandGroupId = groupId
        activeExpandTurnId = turnId
        expandedGroupTurnIds[groupId] = turnId
        if isLatestTurn(turnId) {
            historicalExpansionLocksFollow = false
        } else {
            historicalExpansionLocksFollow = true
        }

        guard let sv = scrollView else {
            activeExpandGroupId = nil
            activeExpandTurnId = nil
            activeWriter = .none
            return
        }

        let headerY = headerViewportY(for: groupId, in: sv)
        anchors[groupId] = ExpansionAnchor(
            sessionKey: scope,
            turnId: turnId,
            groupId: groupId,
            headerScrollId: headerScrollId,
            targetViewportY: headerY,
            generation: gen
        )
        recordDebug(
            writer: .expandAnchor,
            event: "expand_begin",
            turnId: turnId,
            groupId: groupId,
            offsetBefore: sv.contentOffset.y,
            offsetAfter: sv.contentOffset.y,
            sv: sv,
            headerYBefore: headerY,
            headerYAfter: headerY,
            note: "expandedCount=\(expandedGroupTurnIds.count) latest=\(isLatestTurn(turnId))"
        )

        let delays: [TimeInterval] = [0, 0.032, 0.09, 0.18]
        for (idx, delay) in delays.enumerated() {
            let isFinal = idx == delays.count - 1
            schedule(after: delay) { [weak self] in
                self?.performExpandCorrectionPass(
                    turnId: turnId,
                    groupId: groupId,
                    sessionKey: scope,
                    generation: gen,
                    isFinal: isFinal
                )
            }
        }
    }

    private func pinActiveExpansionIfNeeded(in sv: UIScrollView, event: String) {
        guard activeWriter == .expandAnchor,
              !isUserInteracting(sv),
              let groupId = activeExpandGroupId,
              let anchor = anchors[groupId],
              anchor.sessionKey == sessionKey,
              let targetY = anchor.targetViewportY,
              let currentY = headerViewportY(for: groupId, in: sv) else { return }
        let delta = currentY - targetY
        if abs(delta) > 0.5 {
            applyOffset(
                sv.contentOffset.y + delta,
                in: sv,
                writer: .expandAnchor,
                event: event,
                turnId: activeExpandTurnId,
                groupId: groupId,
                headerYBefore: currentY
            )
        }
    }

    func performExpandCorrectionPass(
        turnId: String,
        groupId: String,
        sessionKey scope: String,
        generation gen: UInt64,
        isFinal: Bool
    ) {
        guard scope == sessionKey,
              gen == operationGeneration,
              activeWriter == .expandAnchor else { return }
        guard let sv = scrollView, !isUserInteracting(sv) else {
            if isFinal {
                cancelPendingOperations(reason: "interrupted_expandAnchor")
            }
            return
        }

        sv.layoutIfNeeded()
        if let anchor = anchors[groupId],
           anchor.sessionKey == scope,
           let targetY = anchor.targetViewportY,
           let currentY = headerViewportY(for: groupId, in: sv) {
            let delta = currentY - targetY
            if abs(delta) > 0.5 {
                applyOffset(
                    sv.contentOffset.y + delta,
                    in: sv,
                    writer: .expandAnchor,
                    event: isFinal ? "expand_correct_final" : "expand_correct",
                    turnId: turnId,
                    groupId: groupId,
                    headerYBefore: currentY
                )
            } else {
                let clamped = clampedOffset(sv.contentOffset.y, in: sv)
                if abs(clamped - sv.contentOffset.y) > 0.5 {
                    applyOffset(
                        clamped,
                        in: sv,
                        writer: .expandAnchor,
                        event: "expand_clamp",
                        turnId: turnId,
                        groupId: groupId,
                        headerYBefore: currentY
                    )
                }
            }
        }
        recomputeNearBottom(sv)
        if isFinal, gen == operationGeneration, activeWriter == .expandAnchor {
            activeExpandGroupId = nil
            activeExpandTurnId = nil
            activeWriter = .none
            stickToBottom = false
        }
    }

    // MARK: - Earlier-History Prepend Anchor

    @discardableResult
    func beginPrependAnchor(orderedVisibleTurnIds: [String]) -> (sessionKey: String, generation: UInt64) {
        cancelPendingOperations(nextWriter: .prependAnchor, reason: "begin_prepend")
        let scope = sessionKey
        let gen = operationGeneration
        stickToBottom = false

        guard let sv = scrollView else {
            activeWriter = .none
            return (scope, gen)
        }

        let topVisible = sv.adjustedContentInset.top
        var chosenId: String?
        var chosenViewportY: CGFloat?
        for turnId in orderedVisibleTurnIds {
            guard let view = turnAnchorViews[turnId]?.value,
                  view.isDescendant(of: sv),
                  !view.isHidden,
                  view.bounds.height > 0 else { continue }
            if sv.window != nil && view.window == nil { continue }
            let rect = view.convert(view.bounds, to: sv)
            let viewportTop = rect.minY - sv.contentOffset.y
            let viewportBottom = rect.maxY - sv.contentOffset.y
            if viewportBottom > topVisible + 2 {
                chosenId = turnId
                chosenViewportY = viewportTop
                break
            }
        }
        if chosenId == nil, let first = orderedVisibleTurnIds.first {
            chosenId = first
            chosenViewportY = turnViewportY(for: first, in: sv)
        }

        prependAnchor = PrependAnchor(
            sessionKey: scope,
            generation: gen,
            anchorTurnId: chosenId,
            targetViewportY: chosenViewportY,
            contentHeightBefore: sv.contentSize.height,
            offsetBefore: sv.contentOffset.y,
            applied: false
        )
        recordDebug(
            writer: .prependAnchor,
            event: "prepend_begin",
            turnId: chosenId,
            groupId: nil,
            offsetBefore: sv.contentOffset.y,
            offsetAfter: sv.contentOffset.y,
            sv: sv,
            headerYBefore: chosenViewportY,
            headerYAfter: chosenViewportY,
            note: "height=\(Int(sv.contentSize.height))"
        )
        return (scope, gen)
    }

    func completePrependAnchor(
        sessionKey scope: String,
        generation gen: UInt64,
        scrollToId: ((String, UnitPoint) -> Void)? = nil
    ) {
        guard scope == sessionKey,
              gen == operationGeneration,
              activeWriter == .prependAnchor,
              var anchor = prependAnchor else { return }
        anchor.applied = true
        prependAnchor = anchor
        prependFallbackGeneration = nil

        let delays: [TimeInterval] = [0, 0.032, 0.09, 0.18]
        for (idx, delay) in delays.enumerated() {
            let isFinal = idx == delays.count - 1
            schedule(after: delay) { [weak self] in
                self?.performPrependCorrectionPass(
                    sessionKey: scope,
                    generation: gen,
                    isFinal: isFinal,
                    scrollToId: scrollToId
                )
            }
        }
    }

    func cancelPrependAnchor(sessionKey scope: String, generation gen: UInt64) {
        guard scope == sessionKey, gen == operationGeneration, activeWriter == .prependAnchor else { return }
        prependAnchor = nil
        prependFallbackGeneration = nil
        activeWriter = .none
        if let sv = scrollView {
            recomputeNearBottom(sv)
        }
    }

    private func pinActivePrependIfNeeded(in sv: UIScrollView, event: String) {
        guard activeWriter == .prependAnchor,
              !isUserInteracting(sv),
              let anchor = prependAnchor,
              anchor.sessionKey == sessionKey,
              anchor.applied else { return }

        if let turnId = anchor.anchorTurnId,
           let targetY = anchor.targetViewportY,
           let currentY = turnViewportY(for: turnId, in: sv) {
            let delta = currentY - targetY
            if abs(delta) > 0.5 {
                applyOffset(
                    sv.contentOffset.y + delta,
                    in: sv,
                    writer: .prependAnchor,
                    event: event,
                    turnId: turnId,
                    headerYBefore: currentY
                )
            }
            return
        }

        let heightDelta = sv.contentSize.height - anchor.contentHeightBefore
        if heightDelta > 0.5 {
            let desiredY = anchor.offsetBefore + heightDelta
            if abs(sv.contentOffset.y - desiredY) > 0.5 {
                applyOffset(
                    desiredY,
                    in: sv,
                    writer: .prependAnchor,
                    event: "\(event)_height",
                    turnId: anchor.anchorTurnId
                )
            }
        }
    }

    func performPrependCorrectionPass(
        sessionKey scope: String,
        generation gen: UInt64,
        isFinal: Bool,
        scrollToId: ((String, UnitPoint) -> Void)? = nil
    ) {
        guard scope == sessionKey,
              gen == operationGeneration,
              activeWriter == .prependAnchor,
              let sv = scrollView,
              !isUserInteracting(sv),
              let anchor = prependAnchor,
              anchor.sessionKey == scope,
              anchor.applied else { return }

        sv.layoutIfNeeded()
        if let turnId = anchor.anchorTurnId,
           let targetY = anchor.targetViewportY,
           let currentY = turnViewportY(for: turnId, in: sv) {
            let delta = currentY - targetY
            if abs(delta) > 0.5 {
                applyOffset(
                    sv.contentOffset.y + delta,
                    in: sv,
                    writer: .prependAnchor,
                    event: isFinal ? "prepend_correct_final" : "prepend_correct",
                    turnId: turnId,
                    headerYBefore: currentY
                )
            }
        } else if let turnId = anchor.anchorTurnId {
            let heightDelta = sv.contentSize.height - anchor.contentHeightBefore
            if heightDelta > 0.5 {
                let desiredY = anchor.offsetBefore + heightDelta
                if abs(sv.contentOffset.y - desiredY) > 0.5 {
                    applyOffset(
                        desiredY,
                        in: sv,
                        writer: .prependAnchor,
                        event: isFinal ? "prepend_height_final" : "prepend_height",
                        turnId: turnId
                    )
                }
            } else if prependFallbackGeneration != gen, let scrollToId {
                prependFallbackGeneration = gen
                scrollToId(turnId, .top)
            }
        }

        stickToBottom = false
        recomputeNearBottom(sv)
        if isFinal, gen == operationGeneration, activeWriter == .prependAnchor {
            prependAnchor = nil
            prependFallbackGeneration = nil
            activeWriter = .none
        }
    }

    func endExpansion(
        turnId: String,
        groupId: String,
        headerScrollId: String,
        fromSideRail: Bool = false,
        scrollToId: ((String, UnitPoint) -> Void)? = nil
    ) {
        cancelPendingOperations(nextWriter: .collapseRestore, reason: "end_expansion")
        let scope = sessionKey
        let gen = operationGeneration
        stickToBottom = false
        expandedGroupTurnIds.removeValue(forKey: groupId)
        if !hasHistoricalExpansion {
            historicalExpansionLocksFollow = false
        }

        guard let sv = scrollView else {
            anchors.removeValue(forKey: groupId)
            activeWriter = .none
            return
        }

        let priorAnchor = anchors[groupId].flatMap { $0.sessionKey == scope ? $0 : nil }
        let currentHeaderY = headerViewportY(for: groupId, in: sv)
        let headerHeight = capsuleViews[groupId]?.value?.bounds.height ?? 30
        let wasOnScreen = currentHeaderY.map {
            isHeaderVisibleOnScreen(viewportY: $0, headerHeight: headerHeight, in: sv)
        } ?? false

        let topVisible = sv.adjustedContentInset.top
        let bottomVisible = max(topVisible + 44, sv.bounds.height - sv.adjustedContentInset.bottom)
        let visibleHeight = max(44, bottomVisible - topVisible)
        let desiredViewportY: CGFloat
        if wasOnScreen, let currentHeaderY {
            desiredViewportY = min(max(currentHeaderY, topVisible + 8), bottomVisible - 36)
        } else if let savedY = priorAnchor?.targetViewportY {
            let maxBandY = max(topVisible + 12, min(visibleHeight * 0.42, bottomVisible - 56))
            desiredViewportY = min(max(savedY, topVisible + 12), maxBandY)
        } else {
            desiredViewportY = topVisible + 12
        }

        recordDebug(
            writer: .collapseRestore,
            event: "collapse_begin",
            turnId: turnId,
            groupId: groupId,
            offsetBefore: sv.contentOffset.y,
            offsetAfter: sv.contentOffset.y,
            sv: sv,
            headerYBefore: currentHeaderY,
            headerYAfter: currentHeaderY,
            note: "onScreen=\(wasOnScreen) rail=\(fromSideRail) targetY=\(Int(desiredViewportY))"
        )

        collapseTurnFallbackGeneration = nil
        if !wasOnScreen, let scrollToId {
            // Off-screen header: first locate by stable header ID so SwiftUI ScrollView/LazyVStack brings it back.
            recordDebug(
                writer: .collapseRestore,
                event: "collapse_locate_header_id",
                turnId: turnId,
                groupId: groupId,
                offsetBefore: sv.contentOffset.y,
                offsetAfter: sv.contentOffset.y,
                sv: sv,
                headerYBefore: currentHeaderY,
                headerYAfter: nil,
                note: headerScrollId
            )
            scrollToId(headerScrollId, .top)
        }

        let delays: [TimeInterval] = [0, 0.032, 0.09, 0.16]
        for (idx, delay) in delays.enumerated() {
            let isFinal = idx == delays.count - 1
            schedule(after: delay) { [weak self] in
                self?.performCollapseCorrectionPass(
                    turnId: turnId,
                    groupId: groupId,
                    headerScrollId: headerScrollId,
                    desiredViewportY: desiredViewportY,
                    wasOnScreen: wasOnScreen,
                    sessionKey: scope,
                    generation: gen,
                    isFinal: isFinal,
                    scrollToId: scrollToId
                )
            }
        }
    }

    func performCollapseCorrectionPass(
        turnId: String,
        groupId: String,
        headerScrollId: String,
        desiredViewportY: CGFloat,
        wasOnScreen: Bool,
        sessionKey scope: String,
        generation gen: UInt64,
        isFinal: Bool,
        scrollToId: ((String, UnitPoint) -> Void)?
    ) {
        guard scope == sessionKey,
              gen == operationGeneration,
              activeWriter == .collapseRestore else { return }
        guard let sv = scrollView, !isUserInteracting(sv) else {
            if isFinal {
                cancelPendingOperations(reason: "interrupted_collapseRestore")
                anchors.removeValue(forKey: groupId)
            }
            return
        }

        sv.layoutIfNeeded()
        if let currentY = headerViewportY(for: groupId, in: sv) {
            let delta = currentY - desiredViewportY
            let targetOffset = sv.contentOffset.y + delta
            let clampedTarget = clampedOffset(targetOffset, in: sv)
            if abs(sv.contentOffset.y - clampedTarget) > 0.5 || isFinal {
                applyOffset(
                    clampedTarget,
                    in: sv,
                    writer: .collapseRestore,
                    event: isFinal ? "collapse_final_clamp" : "collapse_correct",
                    turnId: turnId,
                    groupId: groupId,
                    headerYBefore: currentY
                )
            }
        } else {
            // Header view is still unmaterialized in outer LazyVStack: scroll outer turn ID first, then header ID.
            if collapseTurnFallbackGeneration != gen, let scrollToId {
                collapseTurnFallbackGeneration = gen
                recordDebug(
                    writer: .collapseRestore,
                    event: "collapse_locate_turn_id",
                    turnId: turnId,
                    groupId: groupId,
                    offsetBefore: sv.contentOffset.y,
                    offsetAfter: sv.contentOffset.y,
                    sv: sv,
                    headerYBefore: nil,
                    headerYAfter: nil,
                    note: turnId
                )
                scrollToId(turnId, .top)
                scrollToId(headerScrollId, .top)
            }
            // Keep the ID lookup in control while SwiftUI materializes the header.
            let clampedFallback = clampedOffset(sv.contentOffset.y, in: sv)
            if abs(sv.contentOffset.y - clampedFallback) > 0.5 || isFinal {
                applyOffset(
                    clampedFallback,
                    in: sv,
                    writer: .collapseRestore,
                    event: isFinal ? "collapse_final_clamp" : "collapse_fallback_clamp",
                    turnId: turnId,
                    groupId: groupId,
                    headerYBefore: nil,
                    note: wasOnScreen ? "missing_onscreen_view" : "offscreen_fallback"
                )
            }
        }

        recomputeNearBottom(sv)
        if isFinal, gen == operationGeneration, activeWriter == .collapseRestore {
            anchors.removeValue(forKey: groupId)
            activeWriter = .none
        }
    }

    private func recordDebug(
        writer: ChatScrollWriter,
        event: String,
        turnId: String?,
        groupId: String?,
        offsetBefore: CGFloat,
        offsetAfter: CGFloat,
        sv: UIScrollView,
        headerYBefore: CGFloat?,
        headerYAfter: CGFloat?,
        note: String?
    ) {
        #if DEBUG
        let minY = minOffset(sv)
        let maxY = maxOffset(sv)
        let entry = ChatScrollDiagnosticEntry(
            sessionKey: sessionKey,
            generation: operationGeneration,
            writer: writer,
            event: event,
            turnId: turnId,
            groupId: groupId,
            offsetBefore: offsetBefore,
            offsetAfter: offsetAfter,
            minOffset: minY,
            maxOffset: maxY,
            headerYBefore: headerYBefore,
            headerYAfter: headerYAfter,
            stickToBottom: stickToBottom,
            isUserInteracting: isUserInteracting(sv),
            note: note
        )
        debugDiagnostics.append(entry)
        if debugDiagnostics.count > maxDebugDiagnostics {
            debugDiagnostics.removeFirst(debugDiagnostics.count - maxDebugDiagnostics)
        }
        let scopeKey = sessionKey
        let emitLog: @MainActor () -> Void = {
            if ClientLog.shared.collecting {
                let hBefore = headerYBefore.map { String(format: "%.1f", $0) } ?? "nil"
                let hAfter = headerYAfter.map { String(format: "%.1f", $0) } ?? "nil"
                let scopeDesc = [scopeKey, turnId ?? "-", groupId ?? "-"].joined(separator: "/")
                let extra = note.map { " \($0)" } ?? ""
                ClientLog.shared.record(
                    "scroll",
                    "gen=\(entry.generation) writer=\(writer.rawValue) ev=\(event) scope=\(scopeDesc) y=\(String(format: "%.1f", offsetBefore))->\(String(format: "%.1f", offsetAfter)) range=[\(String(format: "%.1f", minY)),\(String(format: "%.1f", maxY))] headerY=\(hBefore)->\(hAfter) stick=\(entry.stickToBottom)\(extra)"
                )
            }
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated(emitLog)
        } else {
            Task { @MainActor in emitLog() }
        }
        #endif
    }
}

private struct InteractionViewport<Content: View>: View {
    let height: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var measured: CGFloat = 0

    var body: some View {
        let limit = min(340, max(100, (height > 0 ? height : 720) * 0.36))
        ScrollView(.vertical) {
            VStack(spacing: 6) { content() }
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { measured = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: measured > 0 ? min(measured, limit) : limit)
        .accessibilityIdentifier("chat.interactions")
    }
}

private struct SideAnswer: View {
    let text: String
    @State private var expanded = false
    @Environment(\.codegPalette) private var palette

    private var answer: some View {
        MarkdownText(text)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    var body: some View {
        Button { expanded = true } label: {
            Label("查看全文", systemImage: "arrow.up.left.and.arrow.down.right")
                .font(CodegTheme.caption.weight(.medium))
                .foregroundStyle(palette.accent)
                .padding(.vertical, 5)
        }
        .sheet(isPresented: $expanded) {
            NavigationStack {
                ScrollView { answer.padding(16) }
                    .accessibilityIdentifier("chat.answer.reader")
                    .background(palette.background)
                    .navigationTitle("旁问回答")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { expanded = false }
                        }
                    }
            }
        }
        answer
    }
}

final class OverviewScrollTarget {
    weak var scroll: UIScrollView?
    var showContent: (() -> Void)?
}

extension EnvironmentValues {
    @Entry var overviewScrollTarget: OverviewScrollTarget? = nil
}

private struct ChatScrollViewFinder: UIViewRepresentable {
    @Environment(\.overviewScrollTarget) private var overviewTarget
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
                overviewTarget?.scroll = sv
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
    @Binding var scrollTargetHighlightQuery: String?
    var isOverview = false
    @Environment(\.overviewScrollTarget) private var overviewTarget

    private var canRevealOverview: Bool {
        if connectionMessage != nil || !session.turns.isEmpty || hasLiveTurn { return true }
        return !session.isLoadingHistory && session.phase == .connected
    }

    @StateObject private var review = DictationReview()
    @StateObject private var scrollController = ChatScrollController()
    @State private var expandedPendingUser = false
    @State private var didInitialScroll = false
    /// 已按完整用户轮次从服务端拉取的窗口直接完整展示，不再二次截断为 6 条。
    @State private var visibleTurnLimit = Int.max
    @State private var trackedFirstTurnId: String? = nil
    @State private var selectingTextItem: ShareTextItem?
    @State private var selectingAskedText: String?
    @State private var askingExcerptItem: ShareTextItem?
    @State private var galleryPayload: ImageGalleryPayload?
    @State private var jumpHighlightTurnId: String? = nil
    @State private var jumpHighlightQuery: String? = nil
    @State private var jumpHighlightTask: Task<Void, Never>? = nil
    @State private var checkDetailRequest: MessageCheckDetailRequest?
    @State private var rewindRequest: RewindTurnRequest?
    @State private var forkConfirmTurnId: String?
    @State private var previewProcessRequest: PASessionPreviewRequest?
    @State private var viewportHeight: CGFloat = 0

    private var hasPrimaryPersonalBot: Bool {
        model.personalBots.contains(where: \.isPrimary)
    }

    private var historyCount: Int {
        session.historyPrefixCount(session.turns, inFlight: session.inFlightUserTurnId)
    }

    private var displayHistoryCount: Int {
        session.displayHistoryTurns(prefixCount: historyCount).count
    }

    private var hasEarlierHistory: Bool {
        session.historyOffset > 0
    }

    private var remainingEarlierRounds: Int {
        session.remainingUserRounds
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
                            VStack(alignment: .leading, spacing: 18) {
                                if session.isDraft {
                                    newChatEmptyState
                                } else {
                                    if session.loadingEarlier {
                                        HStack(spacing: 8) {
                                            ProgressView().controlSize(.mini).tint(palette.accent)
                                            Text("正在加载更早的对话…")
                                                .font(CodegTheme.caption)
                                                .foregroundStyle(palette.textSecondary)
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                    }
                                    HistoryRows(
                                        session: session,
                                        revision: session.transcriptRevision,
                                        historyCount: historyCount,
                                        checks: session.messageChecks,
                                        visibleTurnLimit: visibleTurnLimit,
                                        highlightedTurnId: jumpHighlightTurnId,
                                        highlightQuery: jumpHighlightQuery
                                    )
                                        .equatable()
                                    if session.loadingNewer {
                                        HStack(spacing: 8) {
                                            ProgressView().controlSize(.mini).tint(palette.accent)
                                            Text("正在加载较新的对话…")
                                                .font(CodegTheme.caption)
                                                .foregroundStyle(palette.textSecondary)
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                    }
                                    if !session.pendingUserImages.isEmpty || (session.pendingUserText?.isEmpty == false) {
                                        // 与持久化消息块（PromptBlocks.blocks 与 TurnView.userBody）保持一致：先文字后图片。
                                        VStack(alignment: .trailing, spacing: 8) {
                                            if let pending = session.pendingUserText, !pending.isEmpty {
                                                UserBubble(
                                                    text: pending,
                                                    rewriteSpans: session.pendingUserKeysmithSpans?.first ?? [],
                                                    isCollapsible: true,
                                                    expanded: $expandedPendingUser
                                                )
                                            }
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
                                        }
                                        .frame(maxWidth: .infinity, alignment: .trailing)
                                        .id(NavTurnItem.pendingID)
                                    }
                                    if !session.liveStore.blocks.isEmpty || session.isPrompting {
                                        LiveTurnView(live: session.liveStore, isPrompting: session.isPrompting, press: scrollController.press)
                                            .id(LiveTurnView.outerAnchorId)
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
                        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                            let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                            scrollController.trace("keyboard_will endY=\(frame?.minY ?? -1) height=\(frame?.height ?? -1)")
                        }
                        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidChangeFrameNotification)) { _ in
                            scrollController.trace("keyboard_did")
                        }
                        .task(id: ObjectIdentifier(session)) {
                            // The transcript replaces the loading screen before this grace period starts.
                            try? await Task.sleep(for: .seconds(3))
                            guard !Task.isCancelled else { return }
                            session.finishOpeningHistory()
                            scrollController.trace("open_3s")
                        }
                        .environment(\.chatScrollActions, ChatScrollActions(
                            beginExpansion: { turnId, groupId, headerScrollId in
                                scrollController.configureSession(scrollSessionKey)
                                scrollController.updateLatestTurnId(latestTurnId, hasLiveTurn: hasLiveTurn)
                                scrollController.beginExpansion(
                                    turnId: turnId,
                                    groupId: groupId,
                                    headerScrollId: headerScrollId
                                )
                            },
                            endExpansion: { turnId, groupId, headerScrollId, fromSideRail in
                                scrollController.configureSession(scrollSessionKey)
                                scrollController.updateLatestTurnId(latestTurnId, hasLiveTurn: hasLiveTurn)
                                scrollController.endExpansion(
                                    turnId: turnId,
                                    groupId: groupId,
                                    headerScrollId: headerScrollId,
                                    fromSideRail: fromSideRail,
                                    scrollToId: { targetId, anchor in
                                        var tx = Transaction()
                                        tx.disablesAnimations = true
                                        withTransaction(tx) {
                                            proxy.scrollTo(targetId, anchor: anchor)
                                        }
                                    }
                                )
                            },
                            registerCapsule: { scrollController.registerCapsule($0, view: $1) },
                            registerTurnAnchor: { scrollController.registerTurnAnchor($0, view: $1) }
                        ))
                        .scrollDismissesKeyboard(.immediately)
                        .environment(\.readImageLoader, ReadImageLoader(
                            client: session.client,
                            workspaceRoot: session.workspaceRootPath
                        ))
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
                            let currentFirstId = session.turns.first?.id
                            let wasPrepend = oldCount > 0 && newCount > oldCount
                                && trackedFirstTurnId != nil && currentFirstId != trackedFirstTurnId
                            trackedFirstTurnId = currentFirstId
                            scrollController.configureSession(scrollSessionKey)
                            scrollController.updateLatestTurnId(latestTurnId, hasLiveTurn: hasLiveTurn)
                            scrollController.trace("turns \(oldCount)->\(newCount) offset=\(session.historyOffset) limit=\(visibleTurnLimit) prepend=\(wasPrepend)")
                            if oldCount == 0 && newCount > 0 && !didInitialScroll && !session.hasNewerHistory {
                                scrollController.requestInitialBottom()
                                didInitialScroll = true
                            } else if !wasPrepend && !session.hasNewerHistory && scrollController.shouldAutoFollow {
                                scroll(proxy, animated: true)
                            }
                        }
                        .onChange(of: latestTurnId) { _, nextId in
                            scrollController.configureSession(scrollSessionKey)
                            scrollController.updateLatestTurnId(nextId, hasLiveTurn: hasLiveTurn)
                        }
                        .onChange(of: session.pendingUserText) { _, _ in
                            if session.pendingUserText != nil { scroll(proxy, animated: true, force: true) }
                        }
                        .onChange(of: session.pendingUserImages.count) { _, count in
                            if count > 0 { scroll(proxy, animated: true, force: true) }
                        }
                        .onChange(of: session.pendingUserText) { _, _ in
                            expandedPendingUser = false
                        }
                        .onChange(of: scrollTargetTurnId) { _, target in
                            guard let target else { return }
                            let highlightQuery = scrollTargetHighlightQuery
                            scrollController.configureSession(scrollSessionKey)
                            let token = scrollController.beginTurnJump()
                            let displayTurns = session.displayHistoryTurns(prefixCount: historyCount)
                            let resolvedTarget = session.displayTurnId(forRawTurnId: target) ?? target
                            let targetIdx = displayTurns.firstIndex(where: { $0.id == resolvedTarget })
                            scrollController.trace("jump targetIndex=\(targetIdx ?? -1) anchor=top")
                            // If jumping to a turn older than the current window, expand window first
                            if let idx = targetIdx {
                                let needed = displayTurns.count - idx + 4
                                if needed > visibleTurnLimit {
                                    visibleTurnLimit = needed
                                }
                            }
                            activateJumpHighlight(turnId: resolvedTarget, query: highlightQuery)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                guard scrollController.canExecuteOperation(
                                    sessionKey: token.sessionKey,
                                    generation: token.generation
                                ) else { return }
                                if reduceMotion {
                                    proxy.scrollTo(resolvedTarget, anchor: .top)
                                } else {
                                    withAnimation(.easeOut(duration: 0.25)) {
                                        proxy.scrollTo(resolvedTarget, anchor: .top)
                                    }
                                }
                                scrollController.finishTurnJump(
                                    sessionKey: token.sessionKey,
                                    generation: token.generation
                                )
                            }
                            scrollTargetTurnId = nil
                            scrollTargetHighlightQuery = nil
                        }
                        .onAppear {
                            scrollController.press.source = session.liveStore
                            trackedFirstTurnId = session.turns.first?.id
                            scrollController.configureSession(scrollSessionKey)
                            scrollController.updateLatestTurnId(latestTurnId, hasLiveTurn: hasLiveTurn)
                            scrollController.onReachTopEdge = {
                                triggerAutoLoadEarlier(proxy: proxy)
                            }
                            scrollController.onReachBottomEdge = {
                                triggerAutoLoadNewer(proxy: proxy)
                            }
                            if !isOverview, let cid = session.conversationId {
                                model.setVisibleConversationId(cid)
                                consumePendingSearchLocateIfNeeded(conversationId: cid)
                            }
                            scrollController.trace("appear turns=\(session.turns.count) offset=\(session.historyOffset) limit=\(visibleTurnLimit)")
                            if !didInitialScroll && (!session.turns.isEmpty || hasLiveTurn) {
                                scrollController.requestInitialBottom()
                                didInitialScroll = true
                            }
                            if session.connectionId != nil, case .idle = session.phase {
                                Task { await session.start() }
                            }
                        }
                        .onChange(of: session.conversationId) { _, nextId in
                            scrollController.configureSession(scrollSessionKey)
                            scrollController.updateLatestTurnId(latestTurnId, hasLiveTurn: hasLiveTurn)
                            if !isOverview, let nextId {
                                model.setVisibleConversationId(nextId)
                                consumePendingSearchLocateIfNeeded(conversationId: nextId)
                            }
                        }
                        .onChange(of: model.pendingSearchLocate) { _, _ in
                            if !isOverview, let cid = session.conversationId {
                                consumePendingSearchLocateIfNeeded(conversationId: cid)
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

                    // 独立隔离悬浮圆形回到底部按钮的动画，避免切换时牵动 ScrollView 布局。
                    VStack(spacing: 0) {
                        if (!scrollController.isNearBottom || session.hasNewerHistory) && !session.isDraft && !(session.isLoadingHistory && session.turns.isEmpty) {
                            Button {
                                if session.hasNewerHistory {
                                    Task {
                                        await session.returnToLatestWindow()
                                        try? await Task.sleep(for: .milliseconds(40))
                                        scroll(proxy, animated: false, force: true)
                                    }
                                } else {
                                    scrollController.configureSession(scrollSessionKey)
                                    scrollController.updateLatestTurnId(latestTurnId, hasLiveTurn: hasLiveTurn)
                                    scrollController.scrollToBottom(
                                        animated: true,
                                        reduceMotion: reduceMotion,
                                        fallbackScroll: {
                                            if reduceMotion {
                                                proxy.scrollTo("chat-bottom", anchor: .bottom)
                                            } else {
                                                withAnimation(.easeOut(duration: 0.25)) {
                                                    proxy.scrollTo("chat-bottom", anchor: .bottom)
                                                }
                                            }
                                        }
                                    )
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
                    .animation(.easeInOut(duration: 0.2), value: scrollController.isNearBottom || !session.hasNewerHistory)
                    .zIndex(4)
                }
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
        .onChange(of: isOverview && canRevealOverview, initial: true) { _, ready in
            if ready { overviewTarget?.showContent?() }
        }
        .overlay { DictationOverlay(review: review, voice: model.voiceUI) }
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
        .chatPhotoCover($galleryPayload)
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
                QuestionCard(pending: question, availableHeight: viewportHeight > 0 ? viewportHeight : 720) { answers in
                    Task { await session.answerQuestion(answers: answers, declined: false) }
                } onSkip: {
                    Task { await session.answerQuestion(answers: [], declined: true) }
                }
                .id(question.questionId)
                .layoutPriority(2)
            }
            if let plan = session.pendingPlanApproval {
                PlanApprovalCard(pending: plan) { decision, feedback in
                    Task { await session.answerPlanApproval(decision: decision, feedback: feedback) }
                }
                .id(plan.approvalId)
            }
            if let stop = session.conversationStop {
                ConversationStopBanner(stop: stop, session: session)
            }

            if session.grokInteractions.contains(where: { $0.kind != "interject" }) {
                InteractionViewport(height: viewportHeight) {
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
                                        SideAnswer(text: text)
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

            if session.isCompacting {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在压缩上下文…")
                    Spacer()
                    Button("停止压缩", role: .destructive) { Task { await session.cancel() } }
                }.font(CodegTheme.caption)
            }
            LiveTurnStatsBar(
                session: session,
                live: session.liveStore,
                onTapTasks: onOpenAsyncTasks
            )

            ComposerBar(
                session: session,
                voiceUI: model.voiceUI,
                review: review,
                availableViewportHeight: viewportHeight,
                onOpenFolderPicker: onOpenFolderPicker,
                onOpenModelConfig: onOpenModelConfig,
                onOpenAsyncTasks: onOpenAsyncTasks
            )
            .disabled(session.isCompacting)
            ChatContextUsageBar(store: session.usageStore)
                .frame(maxWidth: .infinity, alignment: .trailing)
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

    private var hasLiveTurn: Bool {
        !session.liveStore.blocks.isEmpty || session.isPrompting
    }

    private var latestTurnId: String? {
        if hasLiveTurn {
            return LiveTurnView.outerAnchorId
        }
        return session.displayHistoryTurns(prefixCount: historyCount).last?.id
    }

    private var scrollSessionKey: String {
        if let cid = session.conversationId {
            return "conv-\(cid)"
        }
        return "draft-\(ObjectIdentifier(session).hashValue)"
    }

    /// 若用户是从全局全文搜索结果点入当前会话，按有界窗口定位并滚动到命中消息，并保持数秒关键词高亮。
    private func consumePendingSearchLocateIfNeeded(conversationId: Int) {
        guard let pending = model.consumeSearchLocate(for: conversationId) else { return }
        let query = pending.query?.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            if let targetId = await session.locateAndLoadSearchMatch(
                matchId: pending.matchId,
                query: (query?.isEmpty == false) ? query : nil
            ) {
                scrollTargetHighlightQuery = (query?.isEmpty == false) ? query : nil
                scrollTargetTurnId = targetId
            }
        }
    }

    /// 激活跳转落地行的瞬态高亮（含关键词正文字段高亮），持续 4 秒后平滑淡出。
    private func activateJumpHighlight(turnId: String, query: String?) {
        jumpHighlightTask?.cancel()
        let cleaned = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        jumpHighlightTurnId = turnId
        jumpHighlightQuery = (cleaned?.isEmpty == false) ? cleaned : nil
        jumpHighlightTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.45)) {
                if jumpHighlightTurnId == turnId {
                    jumpHighlightTurnId = nil
                    jumpHighlightQuery = nil
                }
            }
        }
    }

    /// 向上滑近顶部边缘时流式拉取更早完整轮次，并在加载完成后精确锁定原阅读位置。
    private func triggerAutoLoadEarlier(proxy: ScrollViewProxy) {
        guard !session.loadingEarlier, !session.loadingNewer, session.hasEarlierHistory else {
            scrollController.rearmTopEdge()
            return
        }
        scrollController.configureSession(scrollSessionKey)
        let allDisplay = session.displayHistoryTurns(prefixCount: historyCount)
        let userIds = allDisplay.filter { $0.turn.role == "user" }.map(\.id)
        let anchorIds = userIds.isEmpty ? allDisplay.map(\.id) : userIds
        let token = scrollController.beginPrependAnchor(orderedVisibleTurnIds: anchorIds)
        Task {
            let loaded = await session.loadEarlier(roundsPerBatch: 3)
            if loaded {
                scrollController.completePrependAnchor(
                    sessionKey: token.sessionKey,
                    generation: token.generation,
                    scrollToId: { id, anchor in
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) { proxy.scrollTo(id, anchor: anchor) }
                    }
                )
            } else {
                scrollController.cancelPrependAnchor(sessionKey: token.sessionKey, generation: token.generation)
            }
            scrollController.rearmTopEdge()
        }
    }

    /// 在历史回看窗口中向下滑近底部边缘时流式拉取较新轮次。
    private func triggerAutoLoadNewer(proxy: ScrollViewProxy) {
        guard !session.loadingNewer, !session.loadingEarlier, session.hasNewerHistory else {
            scrollController.rearmBottomEdge()
            return
        }
        scrollController.configureSession(scrollSessionKey)
        let anchorId = session.displayHistoryTurns(prefixCount: historyCount).last?.id
        let beforeOffset = session.historyOffset
        Task {
            let loaded = await session.loadNewer(roundsPerBatch: 3)
            if loaded, session.historyOffset > beforeOffset, let anchorId {
                try? await Task.sleep(for: .milliseconds(30))
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) { proxy.scrollTo(anchorId, anchor: .bottom) }
            }
            scrollController.rearmBottomEdge()
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, animated: Bool = true, force: Bool = false) {
        scrollController.configureSession(scrollSessionKey)
        scrollController.updateLatestTurnId(latestTurnId, hasLiveTurn: hasLiveTurn)
        guard force || scrollController.shouldAutoFollow else { return }

        if !animated || reduceMotion {
            scrollController.snapToBottomImmediate {
                proxy.scrollTo("chat-bottom", anchor: .bottom)
            }
        } else {
            scrollController.scrollToBottom(
                animated: true,
                reduceMotion: reduceMotion,
                fallbackScroll: {
                    withAnimation(.easeOut(duration: 0.22)) {
                        proxy.scrollTo("chat-bottom", anchor: .bottom)
                    }
                }
            )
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
                        PreviewablePhoto(image: uiImg, title: firstImg.name, radius: 6) {
                            Image(uiImage: uiImg)
                                .resizable().scaledToFill()
                                .frame(width: 28, height: 28)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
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
        live.editedFileCount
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

private struct ChatTurnSummary: View {
    @ObservedObject var session: ChatSession
    @Environment(\.codegPalette) private var palette

    var body: some View {
        if let summary = session.lastTurnSummary, session.agentType == "grok" {
            Label(summary, systemImage: "sparkles")
                .font(CodegTheme.caption)
                .lineLimit(1)
                .foregroundStyle(palette.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 5)
                .accessibilityLabel("最近回合总结：\(summary)")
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

    private var conversationTitle: String? {
        guard !session.isDraft, let title = session.title else { return nil }
        let single = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return single.isEmpty ? nil : single
    }

    private var subtitleLine: String {
        if let next = session.nextAgentPick {
            let nextName = model.agentDisplayName(next.agentType)
            return "\(session.agentDisplayName) → \(nextName)（下条）"
        }
        return [session.agentDisplayName, modelLabel]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func fadingLine(_ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            Text(verbatim: value).fixedSize(horizontal: true, vertical: false)
            Text(verbatim: value).fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .clipped()
                .mask(LinearGradient(stops: [.init(color: .white, location: 0.84), .init(color: .clear, location: 1)],
                                     startPoint: .leading, endPoint: .trailing))
        }.lineLimit(1)
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                DesktopAgentIcon(agent: session.effectiveComposerAgentType, size: 16)
                    .foregroundStyle(session.nextAgentPick != nil ? palette.accent : palette.text)
                    .overlay(alignment: .bottomTrailing) {
                        Circle().fill(session.isConnected || session.isPrompting ? palette.accent : palette.warning)
                            .frame(width: 5, height: 5).offset(x: 1, y: 1)
                    }
                if let title = conversationTitle {
                    VStack(alignment: .leading, spacing: 1) {
                        fadingLine(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(palette.text)
                        fadingLine(subtitleLine)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(session.nextAgentPick != nil ? palette.accent : palette.textSecondary)
                    }
                } else {
                    Text(session.agentDisplayName).font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.text).lineLimit(1)
                    if let sub = modelLabel, !sub.isEmpty {
                        fadingLine(sub).font(.system(size: 12.5, weight: .medium)).foregroundStyle(palette.textSecondary)
                    }
                }
                Image(systemName: "chevron.down")
                    .fixedSize()
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.textTertiary)
            }
            .padding(.horizontal, 12)
            .frame(height: conversationTitle == nil ? 34 : 40)
            .background(palette.elevated, in: Capsule())
            .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))
        }
        .buttonStyle(CodegButtonStyle())
        .frame(maxWidth: 360)
        .accessibilityLabel([conversationTitle, session.agentDisplayName, modelLabel].compactMap { $0 }.joined(separator: "，"))
        .accessibilityHint("打开会话设置")
    }
}

@MainActor
private struct HistoryRows: View, Equatable {
    @Environment(\.chatScrollActions) private var scrollActions
    let session: ChatSession
    let revision: Int
    let historyCount: Int
    let checks: [MessageCheckView]
    let visibleTurnLimit: Int
    let highlightedTurnId: String?
    let highlightQuery: String?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session === rhs.session && lhs.revision == rhs.revision && lhs.checks == rhs.checks
            && lhs.historyCount == rhs.historyCount && lhs.visibleTurnLimit == rhs.visibleTurnLimit
            && lhs.highlightedTurnId == rhs.highlightedTurnId && lhs.highlightQuery == rhs.highlightQuery
    }

    var body: some View {
        let allDisplay = session.displayHistoryTurns(prefixCount: historyCount)
        let visible = visibleDisplayTurns(from: allDisplay)
        let lastDisplayId = allDisplay.last?.id
        // 统一使用非嵌套的平铺 VStack 渲染已按轮次分页的历史记录，
        // 彻底避免 iOS 上 VStack 内嵌 LazyVStack 异步撑开时导致顶部坐标漂移、无法滑到最顶部。
        VStack(alignment: .leading, spacing: 18) {
            rows(visible, allDisplay: allDisplay, lastDisplayId: lastDisplayId)
        }
    }

    private func rows(
        _ items: ArraySlice<DisplayTurn>,
        allDisplay: [DisplayTurn],
        lastDisplayId: String?
    ) -> some View {
        ForEach(items) { item in
            let turn = item.turn
            let prevUser = turn.role == "assistant" ? precedingUserContext(for: item.id, in: allDisplay) : nil
            let resolved = resolvedChecksForTurn(item)
            let switchBanner = turn.role == "user" ? segmentSwitchBanner(for: item, in: allDisplay) : nil
            let isHighlighted = highlightedTurnId.map { id in
                item.id == id || item.memberIds.contains(id)
            } ?? false
            TurnView(
                turn: turn,
                previousUserTurnId: prevUser?.id,
                previousUserText: prevUser?.text,
                canonicalCheckText: resolved.canonicalText,
                messageChecks: resolved.checks,
                switchedAgentBanner: switchBanner,
                isJumpHighlighted: isHighlighted,
                highlightQuery: isHighlighted ? highlightQuery : nil
            )
            .background(TurnAnchorReporter(turnId: item.id, register: scrollActions.registerTurnAnchor))
            .id(item.id)
            .onAppear {
                ClientLog.shared.record("history", "row_appear id=\(session.conversationId ?? 0) last=\(item.id == lastDisplayId) blocks=\(turn.blocks.count) members=\(item.memberIds.count)")
            }
            .onDisappear {
                if item.id == lastDisplayId {
                    ClientLog.shared.record("history", "last_disappear id=\(session.conversationId ?? 0)")
                }
            }
        }
    }

    /// 检测该用户轮次是否开启了跨智能体切换新分段，并拼接目标智能体名、携带方式与新模型名。
    private func segmentSwitchBanner(for item: DisplayTurn, in allDisplay: [DisplayTurn]) -> SegmentSwitchBannerInfo? {
        guard let idx = allDisplay.firstIndex(where: { $0.id == item.id }) else { return nil }
        let currentAgent = session.turnAgentType(for: item.turn.id)
        let prevAgent = idx > 0 ? session.turnAgentType(for: allDisplay[idx - 1].turn.id) : nil

        // 检测该用户轮次内部是否携带服务端注入的交接上下文。
        var handoff: HandoffMetadata?
        for block in item.turn.blocks {
            if case .text(let text) = block,
               let meta = UserMessageSanitizer.inspectAndClean(text).handoff {
                handoff = meta
                break
            }
        }

        let switchedByAgent: Bool
        if let currentAgent, let prevAgent, currentAgent != prevAgent {
            switchedByAgent = true
        } else {
            switchedByAgent = false
        }
        guard switchedByAgent || handoff != nil else { return nil }

        let targetAgentType = currentAgent ?? session.agentType
        let toAgentName = session.agentNameResolver?(targetAgentType) ?? session.agentDisplayName

        // 向后查找紧邻该分段的助手回复，提取新智能体使用的模型名。
        var nextModel: String?
        let scanEnd = min(allDisplay.count, idx + 4)
        for j in (idx + 1)..<scanEnd {
            let candidate = allDisplay[j].turn
            if candidate.role == "assistant", let m = candidate.model, !m.isEmpty {
                nextModel = m
                break
            }
        }

        return SegmentSwitchBannerInfo(
            toAgentName: toAgentName,
            carriedLabel: handoff?.carriedLabel ?? (switchedByAgent ? "已切换智能体" : nil),
            modelLabel: nextModel
        )
    }

    private func precedingUserContext(for displayId: String, in allDisplay: [DisplayTurn]) -> (id: String, text: String)? {
        guard let idx = allDisplay.firstIndex(where: { $0.id == displayId }), idx > 0 else { return nil }
        for i in stride(from: idx - 1, through: 0, by: -1) {
            let candidate = allDisplay[i].turn
            if candidate.role == "user" {
                let raw = assistantPlainText(candidate.blocks)
                let cleaned = UserMessageSanitizer.clean(raw)
                // 跳过纯交接或自动续接消息，定位到真正的用户提问。
                if cleaned.isEmpty { continue }
                return (candidate.id, cleaned)
            }
        }
        return nil
    }

    private func resolvedChecksForTurn(_ item: DisplayTurn) -> (checks: [MessageCheckView], canonicalText: String) {
        guard item.turn.role == "assistant" else { return ([], "") }
        let mergedText = assistantPlainText(item.turn.blocks)
        var combined: [MessageCheckView] = []
        var seen = Set<Int>()
        if !mergedText.isEmpty {
            for c in session.checksForMessage(mergedText) where seen.insert(c.id).inserted {
                combined.append(c)
            }
        }
        if let fallback = item.lastMemberPlainText, !fallback.isEmpty, fallback != mergedText {
            for c in session.checksForMessage(fallback) where seen.insert(c.id).inserted {
                combined.append(c)
            }
        }
        return (combined, mergedText)
    }

    private func visibleDisplayTurns(from allDisplay: [DisplayTurn]) -> ArraySlice<DisplayTurn> {
        let start = max(0, allDisplay.count - visibleTurnLimit)
        return allDisplay[start..<allDisplay.count]
    }
}

/// v0.61 已停止会话处理卡片：当会话因配额耗尽、限流或异常暂停时，提供重试、切换源与忽略操作。
private struct ConversationStopBanner: View {
    let stop: ConversationStopInfo
    @ObservedObject var session: ChatSession
    @Environment(\.codegPalette) private var palette

    private var reasonTitle: String {
        switch stop.reason {
        case "quota", "rate_limit", "usage_limit": return "当前智能体源已触达限额"
        case "auth", "unauthorized": return "当前智能体源认证已失效"
        case "not_in_this_folder": return "当前目录不允许使用该智能体源"
        default: return "当前会话已暂停等待处理"
        }
    }

    private var phaseNote: String? {
        switch stop.phase {
        case "waiting": return "已设置为到达重置时间后自动继续"
        case "taken": return "正在执行恢复操作…"
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "pause.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.warning)
                Text(reasonTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.text)
                Spacer(minLength: 4)
                if session.answeringConversationStop {
                    ProgressView().controlSize(.mini).tint(palette.accent)
                }
            }

            if let detail = stop.error ?? stop.failure?.displayMessage ?? phaseNote, !detail.isEmpty {
                Text(detail)
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button {
                        Task { await session.answerConversationStop(action: ["type": "retry"]) }
                    } label: {
                        Text("立即重试")
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.accentForeground)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(palette.accent, in: Capsule())
                    }
                    .buttonStyle(CodegButtonStyle())
                    .disabled(session.answeringConversationStop)

                    ForEach(stop.offers) { offer in
                        Button {
                            var action: [String: Any] = [
                                "type": "switch",
                                "to": offer.instance,
                                "stop_background_work": !stop.runningTasks.isEmpty,
                            ]
                            if let model = offer.model, !model.isEmpty {
                                action["model"] = model
                            }
                            Task { await session.answerConversationStop(action: action) }
                        } label: {
                            let label = offer.model.map { "\(offer.instance) · \($0)" } ?? offer.instance
                            Text("切换至 \(label)")
                                .font(CodegTheme.caption.weight(.semibold))
                                .foregroundStyle(palette.text)
                                .padding(.horizontal, 11)
                                .frame(height: 30)
                                .background(palette.surface, in: Capsule())
                                .overlay(Capsule().stroke(palette.border, lineWidth: 0.6))
                        }
                        .buttonStyle(CodegButtonStyle())
                        .disabled(session.answeringConversationStop)
                    }

                    if stop.until != nil && stop.phase != "waiting" {
                        Button {
                            Task { await session.answerConversationStop(action: ["type": "wait"]) }
                        } label: {
                            Text("等待自动恢复")
                                .font(CodegTheme.caption.weight(.medium))
                                .foregroundStyle(palette.text)
                                .padding(.horizontal, 11)
                                .frame(height: 30)
                                .background(palette.surface, in: Capsule())
                                .overlay(Capsule().stroke(palette.border, lineWidth: 0.6))
                        }
                        .buttonStyle(CodegButtonStyle())
                        .disabled(session.answeringConversationStop)
                    }

                    Button {
                        Task { await session.answerConversationStop(action: ["type": "cancel"]) }
                    } label: {
                        Text("忽略")
                            .font(CodegTheme.caption.weight(.medium))
                            .foregroundStyle(palette.textSecondary)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                    }
                    .buttonStyle(CodegButtonStyle())
                    .disabled(session.answeringConversationStop)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(palette.warning.opacity(0.45), lineWidth: 0.8))
    }
}
