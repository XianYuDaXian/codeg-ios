import SwiftUI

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

    var id: String {
        switch self {
        case .switcher: return "switcher"
        case .sorter: return "sorter"
        case .settings: return "settings"
        case .editor(let serverId): return "editor-\(serverId?.uuidString ?? "new")"
        case .folderPicker(let browsing): return "folder-\(browsing)"
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.scenePhase) private var scenePhase

    @State private var activeRoute = ChatRoute(conversationId: nil, agentType: "grok")
    @State private var sheet: RootSheet?
    @State private var didLoad = false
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
                    selectedConversationId: activeRoute.conversationId,
                    onSelectConversation: { conv in
                        activeRoute = ChatRoute(
                            conversationId: conv.id,
                            agentType: conv.agentType,
                            folderId: conv.folderId
                        )
                        setDrawer(false)
                    },
                    onNewChat: {
                        startNewDraftChat()
                        setDrawer(false)
                    },
                    onNewChatMode: {
                        model.draftFolderId = nil
                        activeRoute = ChatRoute(
                            conversationId: nil,
                            agentType: model.draftAgentType,
                            folderId: nil
                        )
                        setDrawer(false)
                    },
                    onNewConversationInFolder: { folderId in
                        model.draftFolderId = folderId
                        activeRoute = ChatRoute(
                            conversationId: nil,
                            agentType: model.draftAgentType,
                            folderId: folderId
                        )
                        setDrawer(false)
                    },
                    onOpenFolderPicker: { startBrowsing in
                        setDrawer(false)
                        sheet = .folderPicker(startBrowsing: startBrowsing)
                    },
                    onOpenConversationDetails: { conv in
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
                    onClose: { setDrawer(false) },
                    onOpenServers: {
                        setDrawer(false)
                        sheet = .switcher
                    },
                    onOpenSettings: {
                        setDrawer(false)
                        sheet = .settings
                    }
                )
            }
        )
        .background(palette.background.ignoresSafeArea())
        .tint(palette.accent)
        .task {
            guard !didLoad else { return }
            didLoad = true
            model.load()
            activeRoute = ChatRoute(
                conversationId: nil,
                agentType: model.draftAgentType,
                folderId: model.draftFolderId
            )
            await model.refresh()
            if !openPending(), let recent = model.conversations.first {
                activeRoute = ChatRoute(
                    conversationId: recent.id,
                    agentType: recent.agentType,
                    folderId: recent.folderId
                )
            }
        }
        .onOpenURL { model.handleOpenURL($0) }
        .onChange(of: model.pendingOpenConversationId) { _, id in
            guard id != nil else { return }
            Task { @MainActor in _ = openPending() }
        }
        .onChange(of: model.activeServerId) { previous, next in
            guard previous != next else { return }
            startNewDraftChat()
        }
        .onChange(of: activeRoute) { _, next in
            model.setVisibleConversationId(scenePhase == .active ? next.conversationId : nil)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                leftBackground = true
                model.setVisibleConversationId(nil)
                model.cancelSpeech()
            } else if phase == .active {
                model.setVisibleConversationId(activeRoute.conversationId)
                if leftBackground {
                    leftBackground = false
                    model.refreshInbox()
                    Task { await model.refresh() }
                }
            }
        }
        .sheet(item: $sheet) { item in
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
                    model.draftFolderId = pickedFolderId
                    activeRoute = ChatRoute(
                        conversationId: nil,
                        agentType: model.draftAgentType,
                        folderId: pickedFolderId
                    )
                    Task { await model.refresh() }
                }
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
                }
            )
        }
    }

    private func setDrawer(_ open: Bool) {
        withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.88)) {
            drawerOpen = open
        }
    }

    private func startNewDraftChat() {
        activeRoute = ChatRoute(
            conversationId: nil,
            agentType: model.draftAgentType,
            folderId: model.draftFolderId
        )
    }

    @discardableResult
    private func openPending() -> Bool {
        guard let id = model.pendingOpenConversationId else { return false }
        if activeRoute.conversationId == id {
            setDrawer(false)
            model.clearPendingOpen()
            return true
        }
        let conv = model.conversations.first { $0.id == id }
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
        .simultaneousGesture(
            DragGesture(minimumDistance: 24, coordinateSpace: .local)
                .onChanged { value in
                    guard isEnabled, !isAuxOpen() else { return }
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard abs(dx) > abs(dy) * 1.6 else { return }
                    if !isOpen {
                        guard value.startLocation.x <= 260, dx > 16 else { return }
                        dragTranslation = min(drawerWidth, dx - 16)
                    } else {
                        guard dx < -12 else { return }
                        dragTranslation = max(-drawerWidth, dx + 12)
                    }
                }
                .onEnded { value in
                    guard dragTranslation != 0 else { return }
                    let predicted = value.predictedEndTranslation.width
                    let nextOpen: Bool
                    if !isOpen {
                        nextOpen = dragTranslation > drawerWidth * 0.24 || predicted > 110
                    } else {
                        nextOpen = !(dragTranslation < -drawerWidth * 0.22 || predicted < -110)
                    }
                    withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.88)) {
                        isOpen = nextOpen
                        dragTranslation = 0
                    }
                }
        )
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
