import SwiftUI
import UIKit

struct ChatRoute: Hashable {
    let conversationId: Int?
    let agentType: String
    let folderId: Int?
    let draftNonce: UUID

    init(conversationId: Int?, agentType: String, folderId: Int? = nil, draftNonce: UUID = UUID()) {
        self.conversationId = conversationId
        self.agentType = agentType
        self.folderId = folderId
        self.draftNonce = draftNonce
    }
}

enum RootSheet: Identifiable {
    case switcher
    case editor(UUID?)
    case sorter
    case settings
    case folderPicker(startBrowsing: Bool)
    case newPersonalBot
    case newChatConfig

    var id: String {
        switch self {
        case .switcher: return "switcher"
        case .sorter: return "sorter"
        case .settings: return "settings"
        case .editor(let serverId): return "editor-\(serverId?.uuidString ?? "new")"
        case .folderPicker(let browsing): return "folder-\(browsing)"
        case .newPersonalBot: return "new-personal-bot"
        case .newChatConfig: return "new-chat-config"
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.scenePhase) private var scenePhase

    @State private var activeRoute = ChatRoute(conversationId: nil, agentType: "grok")
    @State private var isViewingPersonalAgent = false
    @State private var activePersonalBotId: Int? = nil
    @State private var sheet: RootSheet?
    @State private var showLiveOverview = false
    @State private var overviewExitToSession = false
    @State private var configureAfterFolder = false
    @State private var didLoad = false
    @State private var skippedRestore = false
    @State private var leftBackground = false

    // Slide-over interactive drawer state (drag offset lives inside InteractiveDrawerHost for locked 120fps)
    @State private var drawerOpen = false
    // Non-publishing bridge so toggling the right aux panel never triggers RootView re-renders
    @State private var auxBridge = AuxPanelBridge()

    private let drawerWidth: CGFloat = 316

    var body: some View {
        InteractiveDrawerHost(
            isOpen: $drawerOpen,
            isEnabled: !model.servers.isEmpty && model.hasToken,
            isAuxOpen: { auxBridge.isOpen },
            drawerWidth: drawerWidth,
            main: {
                VStack(spacing: 0) {
                    if model.banner != nil {
                        BannerBar(onEdit: { sheet = .editor(model.activeServerId) })
                    }
                    mainStage
                }
            },
            drawer: {
                SidebarDrawerView(
                    selectedConversationId: isViewingPersonalAgent ? nil : (activeRoute.conversationId ?? model.openChatID),
                    isViewingPersonalAgent: isViewingPersonalAgent,
                    selectedPersonalBotId: activePersonalBotId,
                    isDrawerOpen: drawerOpen,
                    onSelectConversation: { conv in
                        isViewingPersonalAgent = false
                        activeRoute = ChatRoute(
                            conversationId: conv.id,
                            agentType: conv.agentType,
                            folderId: conv.folderId
                        )
                        setDrawer(false)
                    },
                    onNewChat: {
                        isViewingPersonalAgent = false
                        startNewDraftChat()
                        setDrawer(false)
                    },
                    onNewChatMode: {
                        isViewingPersonalAgent = false
                        model.draftFolderId = nil
                        setDrawer(false)
                        startNewDraftChat()
                    },
                    onNewConversationInFolder: { folderId in
                        isViewingPersonalAgent = false
                        model.draftFolderId = folderId
                        setDrawer(false)
                        startNewDraftChat()
                    },
                    onOpenFolderPicker: { startBrowsing in
                        setDrawer(false)
                        sheet = .folderPicker(startBrowsing: startBrowsing)
                    },
                    onOpenConversationDetails: { conv in
                        isViewingPersonalAgent = false
                        activeRoute = ChatRoute(
                            conversationId: conv.id,
                            agentType: conv.agentType,
                            folderId: conv.folderId
                        )
                        model.pendingOpenAuxOverview = true
                        setDrawer(false)
                    },
                    onMentionConversation: { conv in
                        let clean = (conv.title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "会话 #\(conv.id)"
                        model.queueComposerInsert("[\(clean)](codeg://session/\(conv.id)) ")
                        setDrawer(false)
                    },
                    onSelectAssistant: { assistant in
                        isViewingPersonalAgent = false
                        let targetAgent = assistant.agentType.isEmpty ? model.draftAgentType : assistant.agentType
                        model.draftAgentType = targetAgent
                        activeRoute = ChatRoute(
                            conversationId: nil,
                            agentType: targetAgent,
                            folderId: model.draftFolderId
                        )
                        if !assistant.uid.isEmpty {
                            model.queueComposerInsert("[@\(assistant.name)](codeg://bot/\(assistant.uid)) ")
                        }
                        setDrawer(false)
                    },
                    onSelectPersonalBot: { bot in
                        activePersonalBotId = bot.apiBotId
                        isViewingPersonalAgent = true
                        setDrawer(false)
                    },
                    onCreatePersonalBot: {
                        setDrawer(false)
                        sheet = .newPersonalBot
                    },
                    onClose: { setDrawer(false) },
                    onOpenServers: {
                        setDrawer(false)
                        sheet = .switcher
                    },
                    onOpenLiveOverview: {
                        setDrawer(false)
                        overviewExitToSession = false
                        withAnimation(.interactiveSpring(response: 0.34, dampingFraction: 0.88)) {
                            showLiveOverview = true
                        }
                    },
                    onOpenSettings: {
                        setDrawer(false)
                        sheet = .settings
                    }
                )
            }
        )
        .background(palette.background.ignoresSafeArea())
        .overlay {
            if showLiveOverview {
                LiveOverviewView(
                    voiceUI: model.voiceUI,
                    onSelectSession: { item in
                        overviewExitToSession = true
                        model.openLiveSession(item)
                        withAnimation(.interactiveSpring(response: 0.34, dampingFraction: 0.88)) {
                            showLiveOverview = false
                        }
                    },
                    onSelectConversation: { serverId, cid in
                        overviewExitToSession = true
                        model.queueOpen(sessionId: String(cid), serverId: serverId.uuidString)
                        withAnimation(.interactiveSpring(response: 0.34, dampingFraction: 0.88)) {
                            showLiveOverview = false
                        }
                    },
                    onClose: {
                        overviewExitToSession = false
                        withAnimation(.interactiveSpring(response: 0.30, dampingFraction: 0.88)) {
                            showLiveOverview = false
                        }
                    }
                )
                .transition(
                    .asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .scale(scale: 0.96)).combined(with: .opacity),
                        removal: overviewExitToSession
                            ? .scale(scale: 1.05).combined(with: .opacity)
                            : .move(edge: .bottom).combined(with: .scale(scale: 0.97)).combined(with: .opacity)
                    )
                )
                .zIndex(85)
            }
        }
        .animation(.interactiveSpring(response: 0.34, dampingFraction: 0.88), value: showLiveOverview)
        .overlay(alignment: .bottom) {
            if let toast = model.foregroundToast {
                ForegroundToastBannerView(
                    toast: toast,
                    onTap: {
                        model.dismissForegroundToast()
                        model.queueOpen(sessionId: toast.sessionId, serverId: toast.serverId)
                    },
                    onDismiss: {
                        model.dismissForegroundToast()
                    }
                )
                .padding(.horizontal, 14)
                .padding(.bottom, 74)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(90)
            }
        }
        .animation(.interactiveSpring(response: 0.30, dampingFraction: 0.84), value: model.foregroundToast?.id)
        .tint(palette.accent)
        .task {
            guard !didLoad else { return }
            didLoad = true
            model.load()
            if !openPending() {
                if let saved = model.loadLastViewedDestination() {
                    switch saved {
                    case .personalAgent(let botId):
                        activePersonalBotId = botId
                        isViewingPersonalAgent = true
                    case .chat(let cid):
                        guard allowRestore(cid) else { break }
                        isViewingPersonalAgent = false
                        activeRoute = ChatRoute(
                            conversationId: cid,
                            agentType: model.draftAgentType,
                            folderId: model.draftFolderId
                        )
                    }
                } else {
                    activeRoute = ChatRoute(
                        conversationId: nil,
                        agentType: model.draftAgentType,
                        folderId: model.draftFolderId
                    )
                }
            }
            let skippedAtLaunch = skippedRestore
            await model.refresh()
            model.setNotificationRoutingReady(true)
            if !openPending() {
            }
            if !isViewingPersonalAgent, let cid = activeRoute.conversationId {
                if let matched = model.conversations.first(where: { $0.id == cid }) {
                    if matched.agentType != activeRoute.agentType || matched.folderId != activeRoute.folderId {
                        activeRoute = ChatRoute(
                            conversationId: matched.id,
                            agentType: matched.agentType,
                            folderId: matched.folderId
                        )
                    }
                } else if model.pendingOpenConversationId == nil,
                          model.pendingOpenExternalSessionId == nil,
                          let recent = model.conversations.first, allowRestore(recent.id) {
                    // Saved conversation no longer exists on server -> fall back to latest
                    activeRoute = ChatRoute(
                        conversationId: recent.id,
                        agentType: recent.agentType,
                        folderId: recent.folderId
                    )
                }
            }
            // NEVER overwrite an already-opened notification / Dynamic Island target or Personal Agent view!
            if !openPending(),
               activeRoute.conversationId == nil,
               !isViewingPersonalAgent,
               model.pendingOpenExternalSessionId == nil,
               !skippedAtLaunch, !skippedRestore, let recent = model.conversations.first, allowRestore(recent.id) {
                activeRoute = ChatRoute(
                    conversationId: recent.id,
                    agentType: recent.agentType,
                    folderId: recent.folderId
                )
            }
        }
        .alert("上次会话打开时中断", isPresented: $skippedRestore) {
            Button("选择会话") { setDrawer(true) }
            Button("稍后", role: .cancel) {}
        } message: {
            Text("已跳过自动恢复。你可以从侧栏重新打开这条会话。")
        }
        .onOpenURL { model.handleOpenURL($0) }
        .onChange(of: model.pendingOpenConversationId) { _, id in
            guard id != nil else { return }
            Task { @MainActor in _ = openPending() }
        }
        .onChange(of: model.pendingOpenNonce) { _, _ in
            guard model.pendingOpenConversationId != nil else { return }
            Task { @MainActor in _ = openPending() }
        }
        .onChange(of: model.pendingOpenPersonalNonce) { _, _ in
            guard model.pendingOpenPersonalBotId != nil else { return }
            Task { @MainActor in _ = openPendingPersonalAgent() }
        }
        .onChange(of: model.activeServerId) { previous, next in
            guard previous != next, previous != nil else { return }
            if model.pendingOpenConversationId != nil {
                _ = openPending()
            } else if model.pendingOpenExternalSessionId == nil {
                if let saved = model.loadLastViewedDestination() {
                    switch saved {
                    case .personalAgent(let botId):
                        activePersonalBotId = botId
                        isViewingPersonalAgent = true
                    case .chat(let cid):
                        guard allowRestore(cid) else { break }
                        isViewingPersonalAgent = false
                        activeRoute = ChatRoute(
                            conversationId: cid,
                            agentType: model.draftAgentType,
                            folderId: model.draftFolderId
                        )
                    }
                } else {
                    isViewingPersonalAgent = false
                    startNewDraftChat()
                }
            }
        }
        .onReceive(model.deletedConversation) { deleted in
            guard !isViewingPersonalAgent,
                  activeRoute.conversationId == deleted.id || (activeRoute.conversationId == nil && deleted.wasOpen) else { return }
            setDrawer(false)
            if let next = model.conversationListing.nextAfterDeleting(deleted.id) {
                activeRoute = ChatRoute(conversationId: next.id, agentType: next.agentType, folderId: next.folderId)
            } else {
                activeRoute = ChatRoute(conversationId: nil, agentType: model.draftAgentType, folderId: model.draftFolderId)
                startNewDraftChat()
            }
        }
        .onChange(of: activeRoute) { _, next in
            if scenePhase == .active && !isViewingPersonalAgent {
                model.setVisibleConversationId(next.conversationId)
            }
            if !isViewingPersonalAgent, let cid = next.conversationId {
                model.saveLastViewedChat(conversationId: cid)
            }
        }
        .onChange(of: isViewingPersonalAgent) { _, viewingPA in
            if scenePhase == .active {
                if viewingPA {
                    model.setVisiblePersonalBotId(activePersonalBotId)
                } else {
                    model.setVisibleConversationId(activeRoute.conversationId)
                }
            }
            if viewingPA {
                model.saveLastViewedPersonalAgent(botId: activePersonalBotId)
            } else if let cid = activeRoute.conversationId {
                model.saveLastViewedChat(conversationId: cid)
            }
        }
        .onChange(of: activePersonalBotId) { _, nextBotId in
            if isViewingPersonalAgent {
                if scenePhase == .active {
                    model.setVisiblePersonalBotId(nextBotId)
                }
                model.saveLastViewedPersonalAgent(botId: nextBotId)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                leftBackground = true
                model.setWorkspaceSyncEnabled(false)
                model.setVisibleConversationId(nil)
                model.cancelSpeech()
            } else if phase == .active {
                if isViewingPersonalAgent {
                    model.setVisiblePersonalBotId(activePersonalBotId)
                } else {
                    model.setVisibleConversationId(activeRoute.conversationId)
                }
                if leftBackground {
                    leftBackground = false
                    model.setWorkspaceSyncEnabled(true)
                    model.refreshInbox()
                    Task { await model.refresh() }
                } else {
                    model.ensureWorkspaceSyncAlive()
                }
            }
        }
        .onChange(of: drawerOpen) { _, open in
            if open { model.handleDrawerOpened() }
        }
        .sheet(item: $sheet, onDismiss: {
            if configureAfterFolder {
                configureAfterFolder = false
                startNewDraftChat()
            }
        }) { item in
            switch item {
            case .switcher:
                ServerSwitcherSheet(close: { sheet = nil })
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            case .editor(let serverId):
                NavigationStack {
                    ServerEditorSheet(serverId: serverId, onClose: { sheet = nil })
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            case .sorter:
                NavigationStack {
                    ServerSorterSheet(close: { sheet = nil })
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            case .settings:
                SettingsView(onOpenServerSwitcher: { sheet = .switcher })
            case .folderPicker(let startBrowsing):
                FolderPickerSheet(
                    selectedFolderId: model.draftFolderId,
                    startBrowsing: startBrowsing
                ) { pickedFolderId in
                    isViewingPersonalAgent = false
                    model.draftFolderId = pickedFolderId
                    configureAfterFolder = true
                    Task { await model.refresh() }
                }
            case .newPersonalBot:
                NewPersonalBotSheet { createdBotId in
                    activePersonalBotId = createdBotId
                    isViewingPersonalAgent = true
                }
            case .newChatConfig:
                ModelConfigSheet(liveSession: nil, onOpenFolderPicker: {}, onCreate: { agent in
                    isViewingPersonalAgent = false
                    activeRoute = ChatRoute(conversationId: nil, agentType: agent, folderId: model.draftFolderId)
                })
            }
        }
    }

    @ViewBuilder
    private var mainStage: some View {
        if model.servers.isEmpty {
            NavigationStack {
                WelcomeView { sheet = .editor(nil) }
                    .navigationTitle("Codeg")
            }
        } else if model.activeServer != nil && !model.hasToken {
            NavigationStack {
                TokenPromptView { sheet = .editor(model.activeServerId) }
                    .navigationTitle("Codeg")
                    .toolbar {
                        ToolbarItem(placement: .principal) {
                            ServerMenuButton { sheet = .switcher }
                        }
                    }
            }
        } else if isViewingPersonalAgent {
            PersonalAgentView(
                botId: activePersonalBotId,
                auxBridge: auxBridge,
                onOpenDrawer: { setDrawer(true) },
                onSwitchBot: { nextId in
                    activePersonalBotId = nextId
                    isViewingPersonalAgent = true
                },
                onCreateBot: {
                    sheet = .newPersonalBot
                },
                onOpenUnderlyingConversation: { convId in
                    isViewingPersonalAgent = false
                    let conv = model.conversations.first { $0.id == convId }
                    activeRoute = ChatRoute(
                        conversationId: convId,
                        agentType: conv?.agentType ?? model.draftAgentType,
                        folderId: conv?.folderId
                    )
                }
            )
        } else {
            ChatView(
                route: activeRoute,
                auxBridge: auxBridge,
                onOpenDrawer: { setDrawer(true) },
                onNewChat: { startNewDraftChat() },
                onSwitchDraftConfig: { agent, folderId in
                    activeRoute = ChatRoute(
                        conversationId: nil,
                        agentType: agent,
                        folderId: folderId
                    )
                },
                onOpenPersonalAgent: { botId in
                    activePersonalBotId = botId
                    isViewingPersonalAgent = true
                },
                onOpenConversation: { convId in
                    isViewingPersonalAgent = false
                    let conv = model.conversations.first { $0.id == convId }
                    activeRoute = ChatRoute(
                        conversationId: convId,
                        agentType: conv?.agentType ?? model.draftAgentType,
                        folderId: conv?.folderId
                    )
                }
            )
        }
    }

    private func setDrawer(_ open: Bool) {
        withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.88)) {
            drawerOpen = open
        }
    }

    private func allowRestore(_ id: Int) -> Bool {
        guard let server = model.activeServerId, ChatOpenMarker(server: server).interrupted(id) else { return true }
        isViewingPersonalAgent = false
        activeRoute = ChatRoute(conversationId: nil, agentType: model.draftAgentType, folderId: model.draftFolderId)
        skippedRestore = true
        ClientLog.shared.record("chat", "skip interrupted restore id=\(id)")
        return false
    }

    private func startNewDraftChat() {
        sheet = .newChatConfig
    }

    @discardableResult
    private func openPendingPersonalAgent() -> Bool {
        guard let botNum = model.pendingOpenPersonalBotId else { return false }
        let targetId: Int? = botNum > 0 ? botNum : nil
        activePersonalBotId = targetId
        isViewingPersonalAgent = true
        if showLiveOverview {
            overviewExitToSession = true
            withAnimation(.interactiveSpring(response: 0.34, dampingFraction: 0.88)) {
                showLiveOverview = false
            }
        }
        setDrawer(false)
        model.clearPendingOpen()
        return true
    }


    @discardableResult
    private func openPending() -> Bool {
        if openPendingPersonalAgent() { return true }
        guard let id = model.pendingOpenConversationId else { return false }
        isViewingPersonalAgent = false
        if showLiveOverview {
            overviewExitToSession = true
            withAnimation(.interactiveSpring(response: 0.34, dampingFraction: 0.88)) {
                showLiveOverview = false
            }
        }
        if activeRoute.conversationId == id {
            setDrawer(false)
            model.clearPendingOpen()
            return true
        }
        let conv = model.warmConversationSummary(id: id)
        activeRoute = ChatRoute(
            conversationId: id,
            agentType: conv?.agentType ?? model.draftAgentType,
            folderId: conv?.folderId
        )
        setDrawer(false)
        model.clearPendingOpen()
        return true
    }
}

/// Isolated GPU-composited drawer host so drag updates never re-evaluate ChatView or SidebarDrawerView.
private struct InteractiveDrawerHost<Main: View, Drawer: View>: View {
    @Binding var isOpen: Bool
    let isEnabled: Bool
    let isAuxOpen: () -> Bool
    let drawerWidth: CGFloat
    let main: Main
    let drawer: Drawer

    @State private var dragTranslation: CGFloat = 0

    init(
        isOpen: Binding<Bool>,
        isEnabled: Bool,
        isAuxOpen: @escaping () -> Bool,
        drawerWidth: CGFloat,
        @ViewBuilder main: () -> Main,
        @ViewBuilder drawer: () -> Drawer
    ) {
        self._isOpen = isOpen
        self.isEnabled = isEnabled
        self.isAuxOpen = isAuxOpen
        self.drawerWidth = drawerWidth
        self.main = main()
        self.drawer = drawer()
    }

    private var progress: CGFloat {
        let base: CGFloat = isOpen ? 1 : 0
        return min(1, max(0, base + dragTranslation / drawerWidth))
    }

    var body: some View {
        ZStack(alignment: .leading) {
            main
                .offset(x: progress * 72)
                .allowsHitTesting(!isOpen && dragTranslation == 0)

            // Dimmed scrim — always mounted to avoid view-tree insert/remove hitch on drag start
            Color.black
                .opacity(0.46 * Double(progress))
                .ignoresSafeArea()
                .allowsHitTesting(isOpen)
                .onTapGesture {
                    withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.88)) {
                        isOpen = false
                        dragTranslation = 0
                    }
                }

            if isEnabled {
                HStack(spacing: 0) {
                    drawer
                        .frame(width: drawerWidth)
                    // Zero-cost GPU gradient edge shadow (replaces expensive dynamic CoreAnimation radius blur)
                    LinearGradient(
                        colors: [.black.opacity(0.28 * Double(progress)), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 14)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }
                .offset(x: (progress - 1) * drawerWidth)
                .allowsHitTesting(isOpen || progress > 0.01)
            }
        }
        .background(
            DrawerHorizontalPanInstaller(
                isEnabled: isEnabled,
                isOpen: isOpen,
                isAuxOpen: isAuxOpen,
                drawerWidth: drawerWidth,
                onChanged: { translation in
                    dragTranslation = translation
                },
                onEnded: { translation, velocityX in
                    let nextOpen: Bool
                    if !isOpen {
                        nextOpen = translation > drawerWidth * 0.24 || velocityX > 420
                    } else {
                        nextOpen = !(translation < -drawerWidth * 0.22 || velocityX < -420)
                    }
                    withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.88)) {
                        isOpen = nextOpen
                        dragTranslation = 0
                    }
                }
            )
        )
    }
}

/// Attaches a native `UIPanGestureRecognizer` (`cancelsTouchesInView = true`) to the root hosting view
/// so horizontal drawer swipes ALWAYS take top priority over taps (images, conversation rows, buttons)
/// without ever interfering with vertical scrolling or clean taps.
private struct DrawerHorizontalPanInstaller: UIViewRepresentable {
    let isEnabled: Bool
    let isOpen: Bool
    let isAuxOpen: () -> Bool
    let drawerWidth: CGFloat
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> HostAnchorView {
        let view = HostAnchorView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onAttach = { [weak coordinator = context.coordinator] hostView in
            coordinator?.install(on: hostView)
        }
        return view
    }

    func updateUIView(_ uiView: HostAnchorView, context: Context) {
        let c = context.coordinator
        c.isEnabled = isEnabled
        c.isOpen = isOpen
        c.isAuxOpen = isAuxOpen
        c.drawerWidth = drawerWidth
        c.onChanged = onChanged
        c.onEnded = onEnded
        if let target = uiView.findHostingSuperview() {
            c.install(on: target)
        }
    }

    final class HostAnchorView: UIView {
        var onAttach: ((UIView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, let target = findHostingSuperview() else { return }
            onAttach?(target)
        }

        func findHostingSuperview() -> UIView? {
            var cur = superview
            var best: UIView? = superview
            while let next = cur {
                best = next
                if next.superview is UIWindow {
                    return next
                }
                cur = next.superview
            }
            return best
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled = false
        var isOpen = false
        var isAuxOpen: () -> Bool = { false }
        var drawerWidth: CGFloat = 316
        var onChanged: (CGFloat) -> Void = { _ in }
        var onEnded: (CGFloat, CGFloat) -> Void = { _, _ in }

        private weak var attachedView: UIView?
        private var pan: UIPanGestureRecognizer?

        func install(on view: UIView) {
            guard attachedView !== view else { return }
            if let existing = pan, let prev = attachedView {
                prev.removeGestureRecognizer(existing)
            }
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            recognizer.delegate = self
            recognizer.cancelsTouchesInView = true
            recognizer.delaysTouchesBegan = false
            recognizer.maximumNumberOfTouches = 1
            view.addGestureRecognizer(recognizer)
            attachedView = view
            pan = recognizer
        }

        deinit {
            if let existing = pan, let prev = attachedView {
                prev.removeGestureRecognizer(existing)
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, !isAuxOpen(), let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else {
                return false
            }
            let loc = pan.location(in: view)
            // Never intercept drags originating inside a UITextView (e.g. scrolling long composer text
            // when the keyboard raises the composer into the middle of the screen).
            if !isOpen, let hit = view.hitTest(loc, with: nil), Self.isInsideTextInput(hit) {
                return false
            }
            let velocity = pan.velocity(in: view)
            // Require clear horizontal intent so vertical scrolling & taps are untouched
            guard abs(velocity.x) > abs(velocity.y) * 1.45 else { return false }
            // Avoid hijacking horizontal chip/tab strips near the very top/bottom chrome
            if !isOpen {
                guard velocity.x > 0, loc.x <= view.bounds.width * 0.72 else { return false }
                if loc.y > view.bounds.height - 150 { return false }
                return true
            } else {
                guard velocity.x < 0 else { return false }
                return true
            }
        }

        private static func isInsideTextInput(_ view: UIView) -> Bool {
            var cur: UIView? = view
            while let node = cur {
                if node is UITextView || node is UITextField {
                    return true
                }
                cur = node.superview
            }
            return false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // Never allow simultaneous tap/button or horizontal-scroll firing once the drawer swipe begins
            false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // Yield to horizontal ScrollViews and scrollable UITextViews so composer scrolling never fights drawer pan.
            if let textView = otherGestureRecognizer.view as? UITextView, textView.isScrollEnabled {
                return true
            }
            if let scrollView = otherGestureRecognizer.view as? UIScrollView,
               scrollView.contentSize.width > scrollView.bounds.width + 4 {
                return true
            }
            return false
        }

        @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view else { return }
            let rawX = recognizer.translation(in: view).x
            let clamped: CGFloat = isOpen ? min(0, max(-drawerWidth, rawX)) : max(0, min(drawerWidth, rawX))
            switch recognizer.state {
            case .began, .changed:
                onChanged(clamped)
            case .ended, .cancelled, .failed:
                let vx = recognizer.velocity(in: view).x
                onEnded(clamped, vx)
            default:
                break
            }
        }
    }
}

struct ServerMenuButton: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Circle()
                    .fill(CodegTheme.phaseColor(model.phase))
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(model.activeServer?.name ?? "选择服务器")
                    .font(CodegTheme.secondary.weight(.semibold))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.textSecondary)
                    .accessibilityHidden(true)
                if model.isLoadingList {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(CodegButtonStyle())
    }
}

struct BannerBar: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    var onEdit: () -> Void

    var body: some View {
        if let banner = model.banner {
            HStack(spacing: CodegTheme.s8) {
                Image(systemName: banner.note ? "info.circle" : "exclamationmark.triangle")
                    .foregroundStyle(banner.note ? palette.warning : palette.destructive)
                Text(banner.message)
                    .font(CodegTheme.secondary)
                    .foregroundStyle(palette.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if banner.retry {
                    Button("重试") {
                        model.banner = nil
                        Task { await model.refresh() }
                    }
                    .frame(minHeight: 44)
                }
                if banner.edit {
                    Button("编辑", action: onEdit)
                        .frame(minHeight: 44)
                }
                if banner.back {
                    Button("返回") { model.banner = nil }
                        .frame(minHeight: 44)
                }
                Button {
                    model.banner = nil
                } label: {
                    Image(systemName: "xmark")
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CodegButtonStyle())
            }
            .padding(.horizontal, CodegTheme.s12)
            .background(palette.surface)
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.border).frame(height: 0.5)
            }
        }
    }
}

// MARK: - Foreground In-App Bottom Completion Banner (Web/Desktop Toast Parity)

struct ForegroundCompletionToast: Identifiable, Equatable {
    let serverId: String
    let id = UUID()
    let sessionId: String
    let title: String
    let subtitle: String
    let isError: Bool
    var isWaiting: Bool = false
    let isPersonalAgent: Bool
}

struct ForegroundToastBannerView: View {
    @Environment(\.codegPalette) private var palette
    let toast: ForegroundCompletionToast
    var onTap: () -> Void
    var onDismiss: () -> Void

    private var iconName: String {
        if toast.isError { return "exclamationmark.triangle.fill" }
        if toast.isWaiting { return "bell.badge.fill" }
        return toast.isPersonalAgent ? "face.smiling.inverse" : "checkmark.circle.fill"
    }

    private var toneColor: Color {
        if toast.isError { return palette.destructive }
        if toast.isWaiting { return palette.warning }
        return palette.accent
    }

    var body: some View {
        HStack(spacing: 11) {
            ZStack {
                Circle()
                    .fill(toneColor.opacity(0.16))
                    .frame(width: 34, height: 34)
                Image(systemName: iconName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(toneColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(toast.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                Text(toast.subtitle)
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Text(toast.isWaiting ? "处理" : "查看")
                    .font(CodegTheme.micro.weight(.semibold))
                    .foregroundStyle(toneColor)
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(toneColor.opacity(0.14), in: Capsule())

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CodegButtonStyle())
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(palette.borderStrong, lineWidth: 0.7)
        )
        .shadow(color: .black.opacity(0.32), radius: 14, y: 6)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture(perform: onTap)
        .gesture(
            DragGesture(minimumDistance: 12)
                .onEnded { value in
                    if value.translation.height > 20 {
                        onDismiss()
                    }
                }
        )
    }
}
