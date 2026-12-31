import Combine
import Foundation
import UIKit
import UniformTypeIdentifiers

struct ConversationListing {
    /// Personal-agent sessions (kind personal) and dispatched work (source personal_agent)
    /// never appear in the sidebar; the web list hides both.
    static func isAssistantConversation(_ item: DbConversationSummary) -> Bool {
        item.source == "personal_agent" || item.kind == "personal"
    }

    let roots: [DbConversationSummary]
    let pinned: [DbConversationSummary]
    let recent: [DbConversationSummary]
    let projects: [DbConversationSummary]
    let children: [Int: [DbConversationSummary]]
    let searching: Bool

    func nextAfterDeleting(_ id: Int) -> DbConversationSummary? {
        roots.first { $0.id != id }
    }

    init(_ items: [DbConversationSummary], query: String = "", folders: [Int: String] = [:],
         hits: [DbConversationSummary] = []) {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        searching = !needle.isEmpty
        var byId = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var included = Set<Int>()
        if !needle.isEmpty {
            for hit in hits where byId[hit.id].map(Self.isAssistantConversation) == false {
                var match = hit
                match.status = byId[hit.id]?.status
                byId[hit.id] = match
            }
            let hitIds = Set(hits.map(\.id))
            for item in byId.values where hitIds.contains(item.id)
                || item.title?.lowercased().contains(needle) == true
                || item.agentType.lowercased().contains(needle)
                || folders[item.folderId]?.lowercased().contains(needle) == true {
                // Keep the path to a matching child, never promote it to a root.
                var path: [Int] = []
                var visited = Set<Int>()
                var cursor: DbConversationSummary? = item
                while let node = cursor, !Self.isAssistantConversation(node), visited.insert(node.id).inserted {
                    path.append(node.id)
                    guard let parent = node.parentId else {
                        included.formUnion(path)
                        break
                    }
                    cursor = byId[parent]
                }
            }
        }
        func stamp(_ value: String?) -> TimeInterval {
            ChineseTime.parseDate(value)?.timeIntervalSince1970 ?? 0
        }
        var top: [DbConversationSummary] = []
        var nested: [Int: [DbConversationSummary]] = [:]
        var created: [Int: TimeInterval] = [:]
        var updated: [Int: TimeInterval] = [:]
        var pins: [Int: TimeInterval] = [:]
        for item in byId.values where !Self.isAssistantConversation(item) && (needle.isEmpty || included.contains(item.id)) {
            created[item.id] = stamp(item.createdAt)
            if let parent = item.parentId {
                nested[parent, default: []].append(item)
            } else {
                updated[item.id] = stamp(item.updatedAt)
                if let pin = item.pinnedAt { pins[item.id] = stamp(pin) }
                top.append(item)
            }
        }
        func activity(_ item: DbConversationSummary) -> (TimeInterval, TimeInterval, Int) {
            (updated[item.id] ?? 0, created[item.id] ?? 0, item.id)
        }
        func creation(_ item: DbConversationSummary) -> (TimeInterval, TimeInterval, Int) {
            (created[item.id] ?? 0, updated[item.id] ?? 0, item.id)
        }
        roots = top.sorted { activity($0) > activity($1) }
        pinned = top.filter { $0.pinnedAt != nil }.sorted {
            (pins[$0.id] ?? 0, $0.id) > (pins[$1.id] ?? 0, $1.id)
        }
        recent = roots.filter { $0.pinnedAt == nil }
        projects = recent.sorted { creation($0) > creation($1) }
        children = nested.mapValues { rows in
            rows.sorted { (created[$0.id] ?? 0, $0.id) > (created[$1.id] ?? 0, $1.id) }
        }
    }
}

enum LastViewedDestination: Equatable {
    case chat(conversationId: Int)
    case personalAgent(botId: Int?)
}

enum ShellPhase: String {
    case idle, connecting, online, failed, recovering
}

struct ShellBanner: Equatable {
    var message: String
    var retry = false
    var edit = false
    var back = false
    var note = false
}

/// App-wide server, list, theme, draft preferences, direct attachment handoff, voice, and Live Activity state.
/// Isolated voice & TTS UI state so recording start/stop, streaming transcripts,
/// and TTS playback never trigger re-renders of RootView, ChatView, or the message list.
@MainActor
final class VoiceUIState: ObservableObject {
    @Published var isRecording = false {
        didSet {
            guard oldValue != isRecording else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }
    @Published var recordingID = UUID()
    @Published var isStoppingSpeech = false
    @Published var isPolishingSpeech = false
    @Published var isSpeechDraftUnrevised = false
    @Published var liveTranscription: Bool?
    @Published var speechTranscript = ""
    @Published var speechFinalRevisionToken = UUID()
    @Published var polishedSpeechCandidate: String? = nil
    @Published var polishFailed = false

    func acceptPolish(_ text: String) {
        // An unchanged sentence is still a successful polish for the review overlay.
        polishedSpeechCandidate = text.isEmpty ? nil : text
        polishFailed = text.isEmpty
    }
    @Published var isSpeaking = false
    @Published var speakingTurnId: String?
    @Published var speechError: String?
}

struct ComposerShare {
    let server: UUID
    let session: String?
    let files: [PromptAttachment]
    let text: String

    func matches(server: UUID, session: String?) -> Bool {
        self.server == server && (self.session == nil || self.session == session)
    }
}

struct ComposerWindowDraft {
    var text: String = ""
    var quotedText: String? = nil
    var attachments: [PromptAttachment] = []

    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (quotedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && attachments.isEmpty
    }
}

@MainActor
final class AppModel: ObservableObject {
    private static let appearanceKey = "codeg.ios.appearance"
    private static let draftAgentKey = "codeg.ios.draftAgent"
    private static let draftFolderKey = "codeg.ios.draftFolderId"
    private static let ksInjectKey = "codeg.ios.ksInject"
    private static let ksRewriteKey = "codeg.ios.ksRewrite"

    @Published var appearance: CodegAppearance {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: Self.appearanceKey)
            CodegTheme.apply(appearance)
        }
    }

    @Published var bgKeepAliveEnabled: Bool {
        didSet {
            keepAlive.isEnabled = bgKeepAliveEnabled
        }
    }

    @Published var bgAudioKeepAliveEnabled: Bool {
        didSet {
            keepAlive.isAudioKeepAliveEnabled = bgAudioKeepAliveEnabled
        }
    }

    @Published var liveActivityEnabled: Bool {
        didSet {
            activity.isLiveActivityEnabled = liveActivityEnabled
        }
    }

    let overviewBadge = OverviewBadge()
    private(set) var liveSessions: [LiveActivitySnapshot] = []
    @Published private(set) var servers: [CodegServer] = []
    @Published private(set) var activeServerId: UUID?
    @Published private(set) var phase: ShellPhase = .idle
    @Published var banner: ShellBanner?
    @Published private(set) var serverVersion: String?
    let probes = ServerStatusCache()
    var serverLatencyMs: Int? {
        guard let id = activeServerId else { return nil }
        if let result = probes.results[id] { return result.latencyMs }
        return activeServer?.latencyMs
    }
    @Published private(set) var serverIosSettings: ServerIosSettings?
    @Published private(set) var voiceServerStatus: VoiceServerStatus?
    @Published private(set) var voiceServerSettings: VoiceServerSettings?
    @Published private(set) var folders: [FolderDetail] = []
    @Published private(set) var conversationSummaries: [DbConversationSummary] = [] {
        didSet { conversationListing = ConversationListing(conversationSummaries) }
    }
    private(set) var conversationListing = ConversationListing([])
    var conversations: [DbConversationSummary] { conversationListing.roots }

    func listing(query: String, folders: [Int: String], hits: [DbConversationSummary] = []) -> ConversationListing {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return conversationListing }
        return ConversationListing(conversationSummaries, query: query, folders: folders, hits: hits)
    }
    @Published private(set) var agents: [AcpAgentInfo] = []
    @Published private(set) var assistants: [AssistantInfo] = []
    @Published private(set) var personalBots: [PersonalAgentRosterEntry] = [] {
        didSet { overviewBoard.sync(liveSessions, model: self) }
    }
    @Published private(set) var conversationTags: [ConversationTagInfo] = []
    @Published private(set) var ksRulesByAgent: [String: KsRulesResponse] = [:]
    @Published var pendingInsertText: String?
    @Published var pendingQuoteText: String?
    @Published var pendingOpenAuxOverview = false
    @Published private(set) var isLoadingList = false
    @Published private(set) var listError: String?
    @Published private(set) var inbox: [InboxItem] = []

    // Pre-chat / New Session Preferences
    @Published var draftAgentType: String {
        didSet { UserDefaults.standard.set(draftAgentType, forKey: Self.draftAgentKey) }
    }
    @Published var draftFolderId: Int? {
        didSet {
            if let draftFolderId {
                UserDefaults.standard.set(draftFolderId, forKey: Self.draftFolderKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.draftFolderKey)
            }
        }
    }
    @Published var draftModeId: String?
    @Published var draftConfigValues: [String: String] = [:]
    @Published var draftKeysmithInject: Bool {
        didSet { UserDefaults.standard.set(draftKeysmithInject, forKey: Self.ksInjectKey) }
    }
    @Published var draftKeysmithRewrite: Bool {
        didSet { UserDefaults.standard.set(draftKeysmithRewrite, forKey: Self.ksRewriteKey) }
    }
    @Published private(set) var agentOptionsByType: [String: AgentOptionsSnapshot] = [:]
    @Published private(set) var advertisedCommandNamesByAgent: [String: Set<String>] = [:]
    @Published private(set) var isLoadingAgentOptions = false

    func recordAdvertisedCommands(_ commands: [AvailableCommandInfo], for agentType: String) {
        guard !commands.isEmpty else { return }
        let key = agentType.lowercased()
        var merged = advertisedCommandNamesByAgent[key] ?? []
        let before = merged.count
        for cmd in commands {
            let trimmed = cmd.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                merged.insert(trimmed)
            }
        }
        if merged.count != before || advertisedCommandNamesByAgent[key] == nil {
            advertisedCommandNamesByAgent[key] = merged
        }
    }

    func knownInvocations(for agentType: String, sessionCommands: [AvailableCommandInfo]) -> Set<String> {
        let key = agentType.lowercased()
        let snapshotCommands = agentOptionsByType[agentType]?.availableCommands
            ?? agentOptionsByType[key]?.availableCommands
            ?? []
        let combined = sessionCommands.isEmpty ? snapshotCommands : (sessionCommands + snapshotCommands)
        let cached = advertisedCommandNamesByAgent[key] ?? []
        return SlashCommandCatalog.knownInvocationTokens(
            agentType: agentType,
            advertised: combined,
            cachedNames: cached
        )
    }

    // Direct attachments pushed from Share Extension / "Open with Codeg" / file pickers
    @Published private(set) var pendingShares: [ComposerShare] = []
    private var importingShareIDs = Set<String>()
    private var visibleShareSession: String?
    @Published var pendingComposerAction: String?
    @Published var pendingComposerActionNonce = UUID()
    @Published var pendingOpenConversationId: Int?
    @Published var pendingOpenExternalSessionId: String?
    @Published var pendingOpenNonce = UUID()
    /// 全局全文搜索命中定位目标：打开对应会话后自动滚动到命中轮次。
    struct PendingSearchLocate: Equatable {
        let conversationId: Int
        let matchId: Int64
        let query: String?
        let nonce: UUID
    }

    /// Personal Agent deep-link target (`0` = primary bot, `> 0` = specific bot id).
    @Published var pendingOpenPersonalBotId: Int?
    @Published var pendingOpenPersonalNonce = UUID()
    @Published var pendingSearchLocate: PendingSearchLocate?
    /// In-app bottom slide-up completion toast when App is in foreground (replaces system/Dynamic Island popup).
    @Published var foregroundToast: ForegroundCompletionToast?

    private var foregroundToastDismissTask: Task<Void, Never>?
    private var previousBusyPersonalBotIds: Set<Int> = []
    private weak var observedAssistant: PersonalAgentSession?
    private var windowDrafts: [String: ComposerWindowDraft] = [:]

    // Isolated Voice & TTS state (not @Published on AppModel to avoid full-tree re-renders)
    let voiceUI = VoiceUIState()

    var isRecording: Bool { voiceUI.isRecording }
    var isPolishingSpeech: Bool { voiceUI.isPolishingSpeech }
    var speechTranscript: String { voiceUI.speechTranscript }
    var isSpeaking: Bool { voiceUI.isSpeaking }
    var speakingTurnId: String? { voiceUI.speakingTurnId }
    var speechError: String? { voiceUI.speechError }

    private let store = ServerStore()
    private let voice = VoiceController()
    private let keepAlive = BackgroundKeepAlive()

    func setLabActive(_ active: Bool) {
        keepAlive.setLabActive(active)
    }
    private let openRelay: ActivityOpenRelay
    let overviewBoard = OverviewBoard()
    private let activity: ActivityCoordinator
    private struct BackgroundChatKey: Hashable {
        let serverId: UUID
        let conversationId: Int
    }

    private var client: CodegClient? {
        didSet {
            activeChatSession = nil
            observedAssistant = nil
            previousBusyPersonalBotIds.removeAll()
            personalBots = []
            ksRulesByAgent = [:]
            lastWorkspaceSyncAt = .distantPast
            statusGrace.removeAll()
            keepAlive.endTurn(reason: "client_reset")
            setWorkspaceSyncEnabled(workspaceSyncEnabled)
        }
    }
    private var remoteClients: [UUID: (baseURL: String, token: String, client: CodegClient)] = [:]
    private var workspaceSyncEnabled = true
    private var workspaceSocket: CodegEventSocket?
    private var workspaceReload: Task<Void, Never>?
    private var personalBotsReload: Task<Void, Never>?
    private var workspaceRevision = 0
    private var lastWorkspaceSyncAt: Date = .distantPast
    private var statusGrace = WorkspaceStatusGrace()
    private weak var activeChatSession: ChatSession? {
        didSet { if oldValue !== activeChatSession { objectWillChange.send() } }
    }
    private var overviewLookups = Set<BackgroundChatKey>()
    private var backgroundChats: [BackgroundChatKey: ChatSession] = [:]
    private let remoteActivities = RemoteActivityStreams()

    private func chat(serverId: UUID, id: Int) -> ChatSession? {
        if let active = activeChatSession, active.serverId == serverId, active.conversationId == id {
            return active
        }
        return backgroundChats[BackgroundChatKey(serverId: serverId, conversationId: id)]
    }

    private func chat(for id: Int) -> ChatSession? {
        guard let server = activeServerId else { return nil }
        return chat(serverId: server, id: id)
    }

    func leaveChat(_ session: ChatSession?) {
        guard let session else { return }
        if let id = session.conversationId,
           backgroundChats[BackgroundChatKey(serverId: session.serverId, conversationId: id)] === session {
            return
        }
        guard session === activeChatSession else { return }
        let server = session.serverId
        guard let id = session.conversationId,
              store.server(server) != nil,
              session.turnStartedAtMs != nil || session.isPrompting || session.pendingPermission != nil ||
              session.pendingQuestion != nil || session.pendingPlanApproval != nil else {
            session.stop()
            activeChatSession = nil
            return
        }
        let key = BackgroundChatKey(serverId: server, conversationId: id)
        backgroundChats[key] = session
        session.setKeepAliveInBackground(true)
        activity.retainChat(serverId: server, id: id)
        activeChatSession = nil
        ClientLog.shared.record("activity", "retain server=\(server.uuidString.prefix(8)) id=\(id) backgroundChats=\(backgroundChats.count)")
    }

    private func stopBackgroundChats(for serverId: UUID? = nil) {
        let targets: [BackgroundChatKey]
        if let serverId {
            targets = backgroundChats.keys.filter { $0.serverId == serverId }
        } else {
            targets = Array(backgroundChats.keys)
        }
        for key in targets {
            guard let session = backgroundChats.removeValue(forKey: key) else { continue }
            session.setKeepAliveInBackground(false)
            session.stop()
            activity.releaseChat(serverId: key.serverId, id: key.conversationId, end: true)
        }
    }

    private func finishBackgroundChat(_ session: ChatSession, key: BackgroundChatKey) {
        // A persisted final answer may follow turn_complete after the history request.
        let epoch = session.turnEpoch
        Task { [weak self, weak session] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, let session, self.backgroundChats[key] === session,
                  self.overviewChat !== session, session.turnEpoch == epoch, session.turnStartedAtMs == nil,
                  !session.isPrompting,
                  session.pendingPermission == nil,
                  session.pendingQuestion == nil,
                  session.pendingPlanApproval == nil else { return }
            self.backgroundChats[key] = nil
            session.setKeepAliveInBackground(false)
            session.stop()
            self.activity.releaseChat(serverId: key.serverId, id: key.conversationId, end: false)
            ClientLog.shared.record("activity", "release id=\(key.conversationId) backgroundChats=\(self.backgroundChats.count)")
        }
    }

    private func ensureLiveStreamsAlive() {
        for session in backgroundChats.values {
            session.ensureObserverAlive()
        }
        remoteActivities.ensureAllAlive()
    }
    private var refreshTask: Task<Void, Never>?
    private var voiceKey: String?
    private var speechSettings: VoiceServerSettings?
    private var speechClient: CodegClient?
    private var speechBeforeContext = ""
    private var pendingPolishPrepare: Task<String?, Never>?
    var apiClient: CodegClient? { client }

    var activeServer: CodegServer? {
        guard let id = activeServerId else { return nil }
        return servers.first { $0.id == id }
    }

    var activeToken: String? {
        guard let id = activeServerId else { return nil }
        return store.token(for: id)
    }

    var hasToken: Bool { activeToken != nil }
    var displayServers: [CodegServer] { store.displayOrder() }
    var manualServers: [CodegServer] { store.manualOrder() }

    var draftFolder: FolderDetail? {
        guard let draftFolderId else { return nil }
        return folders.first { $0.id == draftFolderId }
    }

    var draftAgentOptions: AgentOptionsSnapshot? {
        agentOptionsByType[draftAgentType]
    }

    var isSpeechInputAvailable: Bool {
        voiceServerStatus?.ready == true && voiceServerSettings?.enabled != false
    }

    var isTtsAvailable: Bool {
        serverIosSettings?.ttsConfigured == true
    }

    var isSpeechPolishEnabled: Bool {
        voiceServerSettings?.isPolishReady == true
    }

    func agentDisplayName(_ type: String) -> String {
        if let found = agents.first(where: { $0.agentType == type }), !found.name.isEmpty {
            return found.name
        }
        return type.capitalized
    }

    init() {
        let savedTheme = UserDefaults.standard.string(forKey: Self.appearanceKey)
            .flatMap(CodegAppearance.init(rawValue:)) ?? .warm
        self.appearance = savedTheme
        CodegTheme.apply(savedTheme)

        self.bgKeepAliveEnabled = keepAlive.isEnabled
        self.bgAudioKeepAliveEnabled = keepAlive.isAudioKeepAliveEnabled
        self.draftAgentType = UserDefaults.standard.string(forKey: Self.draftAgentKey) ?? "grok"
        let savedFolder = UserDefaults.standard.object(forKey: Self.draftFolderKey) as? Int
        self.draftFolderId = savedFolder
        self.draftKeysmithInject = UserDefaults.standard.bool(forKey: Self.ksInjectKey)
        self.draftKeysmithRewrite = UserDefaults.standard.bool(forKey: Self.ksRewriteKey)

        let relay = ActivityOpenRelay()
        openRelay = relay
        let coordinator = ActivityCoordinator(emit: { type, _, payload in
            relay.open?(type, payload)
        })
        activity = coordinator
        self.liveActivityEnabled = coordinator.isLiveActivityEnabled
        activity.onActiveCountChanged = { [weak self] count in
            guard let self else { return }
            self.keepAlive.setActivityCount(count)
        }
        activity.onForegroundBanner = { [weak self] serverId, sessionId, title, subtitle, isError, isWaiting in
            self?.presentForegroundToast(
                serverId: serverId,
                sessionId: sessionId,
                title: title,
                subtitle: subtitle,
                isError: isError,
                isWaiting: isWaiting
            )
        }
        activity.onTurnClock = { [weak self] server, session, start in
            guard let self, let serverUUID = UUID(uuidString: server), let id = Int(session) else { return }
            self.saveTurnStartedAtMs(start, conversationId: id, serverId: serverUUID)
            if let chat = self.chat(serverId: serverUUID, id: id) {
                chat.synchronizeClock(start)
            }
        }
        activity.onSnapshotsChanged = { [weak self] items in
            guard let self else { return }
            self.liveSessions = items
            self.overviewBoard.sync(items, model: self)
        }
        activity.onOverviewEnd = { [weak self] item in
            self?.overviewBoard.finish(item)
        }
        activity.onBecomeActive = { [weak self] in
            self?.ensureLiveStreamsAlive()
        }
        activity.onInventory = { [weak self] server, entries in
            guard let self else { return }
            let desired = entries.filter { entry in
                guard let id = entry.conversationId else { return false }
                return self.chat(serverId: server, id: id) == nil
            }
            self.remoteActivities.sync(server: server, entries: desired, client: self.clientForServer(server.uuidString))
        }
        remoteActivities.displayNameForAgent = { [weak self] type in
            self?.agentDisplayName(type) ?? type.capitalized
        }
        remoteActivities.emit = { [weak self] server, signal in
            self?.activityUpdate(signal, origin: server)
        }
        remoteActivities.onStatusChanged = { [weak self] server, id, status in
            self?.applyLocalConversationStatus(id: id, status: status, serverId: server)
        }

        openRelay.open = { [weak self] type, payload in
            guard type == Bridge.sessionOpen else { return }
            guard
                let serverId = payload["serverId"] as? String,
                let sessionId = payload["sessionId"] as? String,
                let url = CodegActivityLink.url(
                    sessionId: sessionId,
                    serverId: serverId,
                    turnId: payload["turnId"] as? String,
                    action: payload["action"] as? String
                )
            else { return }
            self?.handleOpenURL(url)
        }

        voice.onTranscriptDelta = { [weak self] delta in
            self?.voiceUI.speechTranscript += delta
        }
        voice.onSpeechMode = { [weak self] live in
            self?.voiceUI.liveTranscription = live
            ClientLog.shared.record("voice", "session live=\(live)")
        }
        voice.onTranscriptPreview = { [weak self] preview in
            self?.voiceUI.speechTranscript = preview
        }
        voice.onFinal = { [weak self] rawText, detectedLanguage in
            guard let self else { return }
            let speechClient = self.speechClient
            let recordingID = self.voiceUI.recordingID
            let beforeContext = self.speechBeforeContext
            let preparedTask = self.pendingPolishPrepare
            self.speechBeforeContext = ""
            self.pendingPolishPrepare = nil
            self.voiceUI.isRecording = false
            self.voiceUI.isStoppingSpeech = false
            self.voiceUI.isSpeechDraftUnrevised = false
            self.keepAlive.setAudioSuspended(false)

            let settings = self.speechSettings
            let language = detectedLanguage ?? settings?.language
            let cleaned = VoiceTextCleaner.clean(
                rawText,
                language: language,
                removeFillers: settings?.removeFillers ?? true,
                terms: settings?.terms ?? [],
                polished: false
            )
            self.voiceUI.speechTranscript = cleaned
            self.voiceUI.speechFinalRevisionToken = UUID()

            guard !cleaned.isEmpty, settings?.isPolishReady == true, let client = speechClient else {
                if let preparedTask {
                    let cancelClient = speechClient
                    Task {
                        if let id = await preparedTask.value {
                            await cancelClient?.cancelVoice(id: id)
                        }
                    }
                }
                return
            }
            let revision = self.voiceUI.speechFinalRevisionToken
            self.voiceUI.isPolishingSpeech = true
            self.voiceUI.polishedSpeechCandidate = nil
            let terms = settings?.terms ?? []
            let removeFillers = settings?.removeFillers ?? true
            Task { @MainActor [weak self] in
                defer {
                    if let ui = self?.voiceUI, ui.recordingID == recordingID, ui.speechFinalRevisionToken == revision {
                        ui.polishFailed = ui.polishedSpeechCandidate == nil
                        ui.isPolishingSpeech = false
                    }
                }
                var polishId = await preparedTask?.value
                if polishId == nil {
                    polishId = try? await client.prepareVoicePolish().polishId
                }
                guard let polishId, !polishId.isEmpty else { return }
                guard self?.voiceUI.recordingID == recordingID, self?.voiceUI.speechFinalRevisionToken == revision, self?.voiceUI.isRecording == false else {
                    await client.cancelVoice(id: polishId)
                    return
                }
                if let resp = try? await client.polishVoice(polishId: polishId, text: cleaned, before: beforeContext) {
                    let finalPolished = VoiceTextCleaner.clean(
                        resp.text,
                        language: language,
                        removeFillers: removeFillers,
                        terms: terms,
                        polished: true
                    )
                    if let ui = self?.voiceUI, ui.recordingID == recordingID,
                       ui.speechFinalRevisionToken == revision, !ui.isRecording {
                        ui.acceptPolish(finalPolished)
                    }
                }
            }
        }
        voice.onState = { [weak self] state in
            guard let self else { return }
            let playing = state == "playing"
            self.voiceUI.isSpeaking = playing
            if !playing {
                self.voiceUI.speakingTurnId = nil
            }
            self.keepAlive.setAudioSuspended(playing || self.voiceUI.isRecording)
        }
        voice.onError = { [weak self] message in
            guard let self else { return }
            self.cancelPendingPolishPrepare()
            self.voiceUI.speechError = message
            self.voiceUI.isRecording = false
            self.voiceUI.isStoppingSpeech = false
            self.voiceUI.isSpeaking = false
            self.voiceUI.speakingTurnId = nil
            self.keepAlive.setAudioSuspended(false)
        }

        registerLiveActivityIntents()
    }

    private func registerLiveActivityIntents() {
        CodegLiveActivityActionBridge.onIslandAction = { [weak self] server, id, connection, action, request in
            guard let self, self.liveActivityEnabled else { return }
            if let index = Int(action), let session = self.islandSession(server, id, connection),
               let pending = session.pendingQuestion, pending.questionId == request, pending.questions.count == 1,
               let spec = pending.questions.first, spec.isSecret != true, !spec.multiSelect, spec.options.indices.contains(index) {
                await session.answerQuestion(answers: [(questionId: spec.id, labels: [spec.options[index].label])], declined: false)
                return
            }
        }
        CodegLiveActivityActionBridge.onRespondPermission = { [weak self] serverId, connectionId, requestId, optionId in
            guard let self, self.liveActivityEnabled else { return }
            let uuid = UUID(uuidString: serverId)
            let activeMatch = (self.activeChatSession?.serverId == uuid && self.activeChatSession?.connectionId == connectionId)
                ? self.activeChatSession : nil
            let bgMatch = self.backgroundChats.values.first {
                $0.serverId == uuid && $0.connectionId == connectionId && $0.pendingPermission?.requestId == requestId
            }
            if let session = activeMatch ?? bgMatch {
                guard session.pendingPermission?.requestId == requestId else { return }
                await session.respondPermission(optionId: optionId)
                return
            }
            guard let client = self.clientForServer(serverId) else { return }
            try? await client.respondPermission(connectionId: connectionId, requestId: requestId, optionId: optionId)
        }
    }

    private func islandSession(_ server: String, _ id: String, _ connection: String) -> ChatSession? {
        guard let uuid = UUID(uuidString: server), let cid = Int(id), cid > 0 else { return nil }
        let local = chat(serverId: uuid, id: cid)
        guard let session = local ?? remoteActivities.session(server: uuid, id: cid), let current = session.connectionId,
              !current.isEmpty, connection == current || connection == id else { return nil }
        return session
    }

    private func clientForServer(_ serverId: String) -> CodegClient? {
        guard let uuid = UUID(uuidString: serverId),
              let server = store.server(uuid),
              let token = store.token(for: uuid) else {
            return nil
        }
        if activeServerId == uuid, let client { return client }
        if let cached = remoteClients[uuid],
           cached.baseURL == server.baseURL,
           cached.token == token {
            return cached.client
        }
        let created = CodegClient(baseURL: server.baseURL, token: token)
        remoteClients[uuid] = (server.baseURL, token, created)
        return created
    }

    func setNotificationRoutingReady(_ ready: Bool) {
        activity.setNotificationRoutingReady(ready)
    }

    func queueOpen(sessionId: String, serverId: String?) {
        guard let serverId, let url = CodegActivityLink.url(sessionId: sessionId, serverId: serverId, turnId: nil) else { return }
        handleOpenURL(url)
    }

    // MARK: - Multi-Session Live Overview

    func sidebarSession(_ id: Int) -> ChatSession? {
        guard let server = activeServerId else { return nil }
        return chat(serverId: server, id: id) ?? remoteActivities.session(server: server, id: id)
    }

    func cachedNativeChildren(_ id: Int) -> [SubagentItem] {
        guard let server = activeServerId else { return [] }
        return client?.recentNativeChildren.object(forKey: HistoryWindow.key(server: server, conversation: id))?.items ?? []
    }

    func nativeChildTurns(server: UUID, provider: String, id: String) async throws -> [MessageTurn] {
        guard let client = clientForServer(server.uuidString) else { throw URLError(.notConnectedToInternet) }
        return try await client.nativeChildTranscript(agentType: provider, sessionId: id).turns
    }

    func liveChatSession(for item: LiveActivitySnapshot) -> ChatSession? {
        guard let cid = item.conversationId else { return nil }
        return chat(serverId: item.serverId, id: cid) ?? remoteActivities.session(server: item.serverId, id: cid)
    }

    func liveConversationSummary(serverId: UUID, conversationId: Int) -> DbConversationSummary? {
        if serverId == activeServerId,
           let local = conversationSummaries.first(where: { $0.id == conversationId }) {
            return local
        }
        return remoteActivities.cachedSummary(server: serverId, id: conversationId)
    }

    func overviewSummary(server: UUID, id: Int) -> DbConversationSummary? {
        let api = server == activeServerId ? client : remoteClients[server]?.client
        return liveConversationSummary(serverId: server, conversationId: id) ?? api?.overviewSummary(id)
    }

    func resolveOverviewSummary(server: UUID, id: Int) {
        let key = BackgroundChatKey(serverId: server, conversationId: id)
        guard let api = clientForServer(server.uuidString), overviewLookups.insert(key).inserted else { return }
        Task { [weak self] in
            defer { self?.overviewLookups.remove(key) }
            let row = try? await api.fetchOverviewSummary(id)
            guard let self, row != nil, self.clientForServer(server.uuidString) === api,
                  self.overviewBoard.visible else { return }
            self.overviewBoard.sync(self.liveSessions, model: self)
        }
    }

    func liveParentConversationId(for item: LiveActivitySnapshot) -> Int? {
        if let parentId = liveChatSession(for: item)?.parentConversationId {
            return parentId
        }
        if let cid = item.conversationId {
            return overviewSummary(server: item.serverId, id: cid)?.parentId
        }
        return nil
    }

    func warmConversationSummary(id: Int) -> DbConversationSummary? {
        guard let serverId = activeServerId else { return nil }
        return liveConversationSummary(serverId: serverId, conversationId: id)
    }

    func hasWarmLiveSession(id: Int) -> Bool {
        guard let serverId = activeServerId else { return false }
        return chat(serverId: serverId, id: id) != nil || remoteActivities.session(server: serverId, id: id) != nil
    }

    func refreshLiveOverview() {
        ensureLiveStreamsAlive()
        remoteActivities.prewarmAllHistories()
        activity.handle("activity.sync", id: UUID().uuidString, payload: [:])
    }

    func prefetchOverview(_ nodes: [OverviewNode]) async {
        var seen = Set<BackgroundChatKey>()
        for node in nodes {
            if Task.isCancelled { return }
            let item = node.item, server = item.serverId
            guard let id = item.conversationId,
                  seen.insert(BackgroundChatKey(serverId: server, conversationId: id)).inserted,
                  chat(serverId: server, id: id) == nil,
                  let client = clientForServer(server.uuidString) else { continue }
            var row = liveConversationSummary(serverId: server, conversationId: id)
            do {
                // Remote observers already fetch history when attached.
                if remoteActivities.session(server: server, id: id) == nil {
                    row = try await client.prefetchOverviewTail(server: server, id: id, known: row)
                }
                guard let row, !Task.isCancelled else { continue }
                if server != activeServerId || !folders.contains(where: { $0.id == row.folderId }) {
                    _ = try await client.overviewFolder(row.folderId)
                }
            } catch { continue } // Opening the card retries through the normal foreground path.
        }
    }

    private weak var overviewChat: ChatSession?

    // A preview borrows the foreground or retained session. It never replaces the active route.
    func openOverviewChat(_ item: LiveActivitySnapshot) async throws -> ChatSession {
        let session = try await resolveOverviewChat(item)
        try Task.checkCancellation()
        overviewChat = session
        return session
    }

    func closeOverviewChat(_ session: ChatSession) {
        guard session === overviewChat else { return }
        overviewChat = nil
        if let id = session.conversationId, !session.isPrompting, session.turnStartedAtMs == nil {
            finishBackgroundChat(session, key: BackgroundChatKey(serverId: session.serverId, conversationId: id))
        }
    }

    private func resolveOverviewChat(_ item: LiveActivitySnapshot) async throws -> ChatSession {
        let server = item.serverId
        guard let id = item.conversationId, let client = clientForServer(server.uuidString) else {
            throw URLError(.notConnectedToInternet)
        }
        let key = BackgroundChatKey(serverId: server, conversationId: id)
        let session: ChatSession
        if let warm = chat(serverId: server, id: id) {
            session = warm
        } else {
            let row: DbConversationSummary
            if let cached = liveConversationSummary(serverId: server, conversationId: id) ?? client.overviewSummary(id) { row = cached }
            else { row = try await client.getFolderConversation(conversationId: id, tailTurns: 1).summary }
            let folder: FolderDetail?
            if server == activeServerId, let local = folders.first(where: { $0.id == row.folderId }) {
                folder = local
            } else {
                folder = try await client.overviewFolder(row.folderId)
            }
            guard row.id == id, store.server(server) != nil, !Task.isCancelled else { throw URLError(.cancelled) }
            if let warm = chat(serverId: server, id: id) { session = warm }
            else {
                if let observer = remoteActivities.take(server: server, id: id) {
                    observer.promoteFromActivityObserver(folder: folder, agentDisplayName: agentDisplayName(row.agentType))
                    session = observer
                } else {
                    session = ChatSession(client: client, serverId: server, agentType: row.agentType,
                                          agentDisplayName: agentDisplayName(row.agentType), conversation: row, folder: folder)
                }
                configureChat(session, serverID: server, isDraft: false)
                backgroundChats[key] = session
                session.setKeepAliveInBackground(true)
                activity.retainChat(serverId: server, id: id)
            }
        }
        return session
    }

    private func continueOverviewChat(_ item: LiveActivitySnapshot, text: String) async -> (ok: Bool, notice: String?) {
        do {
            let session = try await resolveOverviewChat(item)
            guard !session.isPrompting, !session.isCompacting else { return (false, "会话已开始新回合，请确认后再发送") }
            await session.send(text: text, attachments: [])
            if let error = session.errorMessage { return (false, error) }
            return (true, "新指令已发送")
        } catch { return (false, readable(error)) }
    }

    func sendLiveSessionText(_ item: LiveActivitySnapshot, text: String) async -> (ok: Bool, notice: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (false, nil) }
        if CodegActivityState.isTerminal(item.state.activityState) {
            return await continueOverviewChat(item, text: trimmed)
        }
        if let session = liveChatSession(for: item) {
            if session.isCompacting {
                return (false, "正在压缩上下文，请稍候")
            }
            let sent = await session.sendFeedback(text: trimmed, attachments: [])
            return (sent, sent ? "已发送到会话" : (session.noticeMessage ?? "发送失败"))
        }
        guard let conn = item.state.connectionId, !conn.isEmpty,
              let client = clientForServer(item.serverId.uuidString) else {
            return (false, "会话连接尚未就绪")
        }
        do {
            let outcome = try await client.submitSessionFeedback(
                connectionId: conn,
                text: trimmed,
                blocks: nil,
                requestId: UUID().uuidString
            )
            if outcome.kind == "rerouted" {
                return (false, "当前回合无法插话，请点击卡片进入会话发送")
            }
            if outcome.kind == "denied" {
                let reason = outcome.reason?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (false, (reason?.isEmpty == false) ? reason : "插话已被拒绝")
            }
            return (outcome.kind == "submitted", outcome.kind == "submitted" ? "已发送插话" : "插话未被接受")
        } catch {
            return (false, readable(error))
        }
    }

    func stopLiveSession(_ item: LiveActivitySnapshot) async {
        if let session = liveChatSession(for: item) {
            await session.cancel()
            return
        }
        guard let client = clientForServer(item.serverId.uuidString) else { return }
        if let conn = item.state.connectionId, !conn.isEmpty {
            do {
                try await client.cancel(connectionId: conn)
                return
            } catch {
                // 若连接已切换或已过期，尝试按会话 ID 找回当前连接补停。
                if let convId = Int(item.sessionId),
                   let found = try? await client.findConversationConnection(
                    conversationId: convId,
                    agentType: item.state.agentType ?? "claude_code",
                    sessionId: nil,
                    follow: true
                   ),
                   let activeCid = found.connectionId, !activeCid.isEmpty, activeCid != conn {
                    try? await client.cancel(connectionId: activeCid)
                }
            }
        } else if let convId = Int(item.sessionId),
                  let found = try? await client.findConversationConnection(
                    conversationId: convId,
                    agentType: item.state.agentType ?? "claude_code",
                    sessionId: nil,
                    follow: true
                  ),
                  let activeCid = found.connectionId, !activeCid.isEmpty {
            try? await client.cancel(connectionId: activeCid)
        }
    }

    func respondLiveSessionPermission(_ item: LiveActivitySnapshot, requestId: String, optionId: String) async {
        if let session = liveChatSession(for: item), session.pendingPermission?.requestId == requestId {
            await session.respondPermission(optionId: optionId)
            return
        }
        guard let conn = item.state.connectionId, !conn.isEmpty,
              let client = clientForServer(item.serverId.uuidString) else { return }
        try? await client.respondPermission(connectionId: conn, requestId: requestId, optionId: optionId)
    }

    func answerLiveSessionChoice(_ item: LiveActivitySnapshot, requestId: String, optionIndex: Int) async {
        guard let session = liveChatSession(for: item),
              let pending = session.pendingQuestion,
              pending.questionId == requestId,
              pending.questions.count == 1,
              let spec = pending.questions.first,
              spec.isSecret != true,
              !spec.multiSelect,
              spec.options.indices.contains(optionIndex) else { return }
        await session.answerQuestion(
            answers: [(questionId: spec.id, labels: [spec.options[optionIndex].label])],
            declined: false
        )
    }

    func answerLiveSessionQuestion(
        _ item: LiveActivitySnapshot,
        requestId: String,
        answers: [(questionId: String, labels: [String])],
        declined: Bool = false
    ) async {
        guard let session = liveChatSession(for: item),
              session.pendingQuestion?.questionId == requestId else { return }
        await session.answerQuestion(answers: answers, declined: declined)
    }

    func respondLiveSessionPlanApproval(_ item: LiveActivitySnapshot, decision: String, feedback: String? = nil) async {
        guard let session = liveChatSession(for: item), session.pendingPlanApproval != nil else { return }
        await session.answerPlanApproval(decision: decision, feedback: feedback)
    }

    func load() {
        store.load()
        servers = store.servers
        if store.activeId == nil {
            store.activeId = store.displayOrder().first { store.token(for: $0.id) != nil }?.id
            if store.activeId != nil { store.save() }
        }
        activeServerId = store.activeId
        configureForActiveServer()
        syncServerDirectoryForShare()
        Task { await activity.requestNotificationAuthorizationIfNeeded() }
    }

    func select(_ id: UUID) {
        guard store.server(id) != nil else { return }
        let previous = activeServerId
        if previous != id {
            visibleShareSession = nil
            leaveChat(activeChatSession)
            dismissForegroundToast()
            activity.setVisibleSessionId(nil)
        }
        store.previousId = previous
        store.activeId = id
        store.update(id) { $0.lastUsedAt = Date() }
        activeServerId = id
        servers = store.servers
        configureForActiveServer()
        syncServerDirectoryForShare()
        folders = []
        conversationSummaries = []
        agents = []
        serverIosSettings = nil
        voiceServerStatus = nil
        voiceServerSettings = nil
        agentOptionsByType = [:]
        advertisedCommandNamesByAgent = [:]
        serverVersion = nil
        listError = nil
        phase = .connecting
        refreshTask?.cancel()
        refreshTask = Task { await refresh() }
    }

    func setWorkspaceSyncEnabled(_ enabled: Bool) {
        workspaceSyncEnabled = enabled
        workspaceRevision += 1
        workspaceReload?.cancel()
        personalBotsReload?.cancel()
        workspaceSocket?.disconnect()
        workspaceSocket = nil
        guard enabled, let client else { return }
        let socket = CodegEventSocket(baseURL: client.baseURL, token: client.token)
        socket.enableHeartbeat = true
        workspaceSocket = socket
        socket.onFrame = { [weak self, weak socket] frame in
            guard let self, self.workspaceSocket === socket else { return }
            let channel = (frame["channel"] as? String) ?? (frame["event"] as? String) ?? ""
            if channel == "personal-agent://bots" || channel == "personal-agent://changed" {
                self.schedulePersonalBotsReload()
                return
            }
            if channel == "voice://settings" {
                self.refreshVoiceConfiguration()
                return
            }
            guard let change = ConversationChange(frame: frame) else { return }
            self.receiveWorkspaceChange(change)
        }
        socket.onState = { [weak self, weak socket] state in
            guard let self, self.workspaceSocket === socket, state == .open else { return }
            // The global channel has no replay. Reconcile after subscribing, including first open.
            self.scheduleWorkspaceReload()
            self.schedulePersonalBotsReload()
        }
        socket.connect()
    }

    func ensureWorkspaceSyncAlive() {
        guard workspaceSyncEnabled, client != nil else { return }
        if let socket = workspaceSocket {
            if socket.state == .open {
                socket.sendPing()
            } else if socket.state != .connecting {
                socket.connect()
            }
        } else {
            setWorkspaceSyncEnabled(true)
        }
    }

    func handleDrawerOpened() {
        guard client != nil else { return }
        ensureWorkspaceSyncAlive()
        let socketOpen = workspaceSocket?.state == .open
        if !socketOpen || Date().timeIntervalSince(lastWorkspaceSyncAt) >= 1.5 {
            scheduleWorkspaceReload(delayMs: 0)
        }
    }

    func applyLocalConversationStatus(id: Int, status: String, serverId: UUID? = nil) {
        if let server = serverId ?? activeServerId {
            if status == "in_progress", let prompt = (chat(serverId: server, id: id) ?? remoteActivities.session(server: server, id: id))?.pendingUserText {
                overviewBoard.receivePrompt(server: server, id: id, text: prompt)
            } else if status == "cancelled" {
                overviewBoard.receivePrompt(server: server, id: id, text: nil)
            }
        }
        if let serverId, serverId != activeServerId { return }
        statusGrace.record(id: id, status: status)
        workspaceRevision += 1
        var rows = conversationSummaries
        guard ConversationChange.status(id, status).apply(to: &rows) else {
            scheduleWorkspaceReload(delayMs: 120)
            return
        }
        if rows != conversationSummaries { conversationSummaries = rows }
    }

    private func schedulePersonalBotsReload() {
        personalBotsReload?.cancel()
        personalBotsReload = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.refreshPersonalBots()
        }
    }

    private func receiveWorkspaceChange(_ change: ConversationChange) {
        ClientLog.shared.record("workspace", Mirror(reflecting: change).children.first?.label ?? "reload")
        workspaceRevision += 1
        switch change {
        case .status(let id, _), .deleted(let id):
            statusGrace.clear(id: id)
        case .upsert, .activity, .sourceChanged, .sourcesChanged, .reload:
            break
        }
        var rows = conversationSummaries
        guard change.apply(to: &rows) else {
            scheduleWorkspaceReload()
            return
        }
        var needsFollowup = false
        if case .upsert = change {
            needsFollowup = statusGrace.reconcile(&rows) { [weak self] id in
                self?.chat(for: id)?.isPrompting
            }
        }
        if rows != conversationSummaries { conversationSummaries = rows }
        if needsFollowup, workspaceSyncEnabled {
            scheduleWorkspaceReload(delayMs: 1_200)
        }
        switch change {
        case .upsert(let row):
            if !folders.contains(where: { $0.id == row.folderId }) { scheduleWorkspaceReload() }
            let effectiveStatus = rows.first(where: { $0.id == row.id })?.status ?? row.status
            chat(for: row.id)?.syncWorkspaceStatus(id: row.id, status: effectiveStatus)
        case .deleted(let id):
            finishDeletion(id)
        case .status(let id, let status):
            chat(for: id)?.syncWorkspaceStatus(id: id, status: status)
        case .sourceChanged(let source):
            chat(for: source.conversationId)?.applyConversationSource(source)
        case .sourcesChanged:
            if let active = activeChatSession, active.conversationId != nil {
                Task { await active.refreshConversationSource(includeSwitchOptions: false) }
            }
        case .activity, .reload:
            break
        }
    }

    private func scheduleWorkspaceReload(delayMs: UInt64 = 250) {
        workspaceReload?.cancel()
        workspaceReload = Task { [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            }
            guard !Task.isCancelled, let self, let client = self.client else { return }
            let revision = self.workspaceRevision
            do {
                async let list = client.listAllConversations()
                async let directories = client.listAllFolderDetails()
                let (rows, folders) = try await (list, directories)
                guard !Task.isCancelled, self.client === client else { return }
                self.installWorkspace(rows, folders: folders, revision: revision)
            } catch {
                guard !Task.isCancelled, self.client === client else { return }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if !Task.isCancelled { self.scheduleWorkspaceReload() }
            }
        }
    }

    private func installWorkspace(_ rows: [DbConversationSummary], folders: [FolderDetail], revision: Int) {
        // A response started before a broadcast must not restore the old status.
        guard revision == workspaceRevision else {
            if workspaceSyncEnabled { scheduleWorkspaceReload() }
            return
        }
        lastWorkspaceSyncAt = Date()
        var reconciled = rows
        let needsFollowup = statusGrace.reconcile(&reconciled) { [weak self] id in
            self?.chat(for: id)?.isPrompting
        }
        if folders != self.folders { self.folders = folders }
        if let id = activeChatSession?.conversationId, let row = reconciled.first(where: { $0.id == id }) {
            let changed = conversationSummaries.first(where: { $0.id == id }) != row
            activeChatSession?.syncWorkspaceStatus(id: id, status: row.status, detailChanged: changed)
        }
        if reconciled != conversationSummaries { conversationSummaries = reconciled }
        if needsFollowup, workspaceSyncEnabled {
            scheduleWorkspaceReload(delayMs: 1_200)
        }
    }

    private var refreshGeneration = 0

    func refresh() async {
        refreshGeneration += 1
        let ticket = refreshGeneration
        var retries = ChatRetryBudget()
        repeat {
            do {
                try await refreshWorkspace(ticket)
                return
            } catch {
                guard !Task.isCancelled, ticket == refreshGeneration else { return }
                let api = error as? CodegAPIError
                let transient = api?.code == "network" || (api?.status ?? 0) >= 500
                guard transient, let seconds = retries.next() else {
                    phase = .failed
                    listError = transient ? "连接失败，已重试 3 次，请重新连接" : readable(error)
                    return
                }
                phase = .recovering
                try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
            }
        } while !Task.isCancelled && ticket == refreshGeneration
    }

    private func refreshWorkspace(_ ticket: Int) async throws {
        refreshInbox()
        guard let client else {
            phase = .idle
            isLoadingList = false
            return
        }
        let revision = workspaceRevision
        if phase != .recovering { phase = .connecting }
        isLoadingList = true
        defer { if self.client === client, ticket == refreshGeneration { isLoadingList = false } }
        let started = Date()
        do {
            async let folderList = client.listAllFolderDetails()
            async let conversationList = client.listAllConversations()
            async let agentList = client.listAgents()
            async let assistantList = try? client.assistantList()
            async let personalBotList = try? client.listPersonalAgentBots()
            async let tagList = try? client.listConversationTags()
            async let health = try? client.healthInfo()
            async let iosCfg = try? client.getIosServerSettings()
            async let voiceStatus = try? client.getVoiceStatus()
            async let voiceSettings = try? client.getVoiceSettings()
            let (nextFolders, nextConversations, nextAgents, nextAssistants, nextPersonalBots, nextTags, healthInfo, loadedIosCfg, loadedVoiceStatus, loadedVoiceSettings) = try await (
                folderList, conversationList, agentList, assistantList, personalBotList, tagList, health, iosCfg, voiceStatus, voiceSettings
            )
            guard !Task.isCancelled, self.client === client, ticket == refreshGeneration else { return }
            installWorkspace(nextConversations, folders: nextFolders, revision: revision)
            agents = nextAgents
            if let nextAssistants {
                assistants = nextAssistants.sorted { $0.sortOrder < $1.sortOrder }
            }
            if let nextPersonalBots {
                personalBots = nextPersonalBots
            }
            if let nextTags {
                conversationTags = nextTags
            }
            serverVersion = healthInfo?.version
            if let loadedIosCfg {
                serverIosSettings = loadedIosCfg
            }
            if let loadedVoiceStatus {
                voiceServerStatus = loadedVoiceStatus
            }
            if let loadedVoiceSettings {
                voiceServerSettings = loadedVoiceSettings
            }
            let ms = max(1, Int(Date().timeIntervalSince(started) * 1000))
            if let id = activeServerId {
                store.update(id) { $0.latencyMs = ms }
                servers = store.servers
            }
            if !agents.contains(where: { $0.agentType == draftAgentType && $0.enabled && $0.available }),
               let firstEnabled = agents.filter({ $0.enabled && $0.available }).sorted(by: { $0.sortOrder < $1.sortOrder }).first
                ?? agents.filter(\.enabled).sorted(by: { $0.sortOrder < $1.sortOrder }).first {
                draftAgentType = firstEnabled.agentType
            }
            if let savedFolderId = draftFolderId, !nextFolders.contains(where: { $0.id == savedFolderId }) {
                draftFolderId = nil
            }
            phase = .online
            listError = nil
            if let extId = pendingOpenExternalSessionId,
               let matched = conversationSummaries.first(where: { $0.externalId == extId }) {
                pendingOpenExternalSessionId = nil
                pendingOpenConversationId = matched.id
                pendingOpenNonce = UUID()
            }
            syncServerDirectoryForShare(includeSessions: true)
            Task { await loadAgentOptions(agentType: draftAgentType, force: false) }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, self.client === client else { return }
            throw error
        }
    }

    func loadAgentOptions(
        agentType: String,
        workingDir: String? = nil,
        configValues: [String: String]? = nil,
        agentInstance: String? = nil,
        force: Bool = false
    ) async {
        guard let client else { return }
        if !force, configValues == nil, agentInstance == nil, agentOptionsByType[agentType] != nil {
            return
        }
        isLoadingAgentOptions = true
        defer { isLoadingAgentOptions = false }
        do {
            let dir = workingDir ?? draftFolder?.path
            let snapshot = try await client.describeAgentOptions(
                agentType: agentType,
                workingDir: dir,
                configValues: configValues,
                agentInstance: agentInstance
            )
            agentOptionsByType[agentType] = snapshot
            recordAdvertisedCommands(snapshot.availableCommands, for: agentType)
            if agentType == draftAgentType {
                if draftModeId == nil, let mode = snapshot.modes?.currentModeId, !mode.isEmpty {
                    draftModeId = mode
                }
                for opt in snapshot.configOptions {
                    if draftConfigValues[opt.id] == nil {
                        switch opt.kind {
                        case .select(let info):
                            if !info.currentValue.isEmpty { draftConfigValues[opt.id] = info.currentValue }
                        case .boolean(let info):
                            draftConfigValues[opt.id] = info.currentValue ? "true" : "false"
                        }
                    }
                }
            }
        } catch {
            // Silently ignore if agent does not support pre-flight option probing.
        }
    }

    func togglePin(_ conversation: DbConversationSummary) async {
        guard let client else { return }
        let next = conversation.pinnedAt == nil
        do {
            try await client.updateConversationPinned(conversationId: conversation.id, pinned: next)
            await refresh()
        } catch {
            banner = ShellBanner(message: readable(error), note: true)
        }
    }

    let deletedConversation = PassthroughSubject<(id: Int, wasOpen: Bool), Never>()
    var openChatID: Int? { activeChatSession?.conversationId }

    private func finishDeletion(_ id: Int) {
        if loadLastViewedDestination() == .chat(conversationId: id), let server = activeServerId {
            UserDefaults.standard.removeObject(forKey: "codeg.ios.lastDest.\(server.uuidString)")
        }
        deletedConversation.send((id, activeChatSession?.conversationId == id))
        if let server = activeServerId {
            let key = BackgroundChatKey(serverId: server, conversationId: id)
            backgroundChats.removeValue(forKey: key)?.stop()
            activity.releaseChat(serverId: server, id: id, end: true)
        }
        if activeChatSession?.conversationId == id {
            activeChatSession?.stop()
            activeChatSession = nil
            keepAlive.endTurn(reason: "conversation_deleted")
            if let activeServerId { activity.selectActivity(serverId: activeServerId, sessionId: nil) }
        }
    }

    func deleteConversation(_ conversation: DbConversationSummary) async {
        guard let client else { return }
        do {
            try await client.deleteConversation(conversationId: conversation.id)
            guard self.client === client, conversationSummaries.contains(where: { $0.id == conversation.id }) else { return }
            receiveWorkspaceChange(.deleted(conversation.id))
        } catch {
            banner = ShellBanner(message: readable(error), note: true)
        }
    }

    func renameConversation(_ conversation: DbConversationSummary, title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let client else { return }
        do {
            try await client.updateConversationTitle(conversationId: conversation.id, title: trimmed)
            await refresh()
        } catch {
            banner = ShellBanner(message: readable(error), note: true)
        }
    }

    func updateConversationStatus(_ conversation: DbConversationSummary, status: String) async {
        guard let client else { return }
        do {
            try await client.updateConversationStatus(conversationId: conversation.id, status: status)
            await refresh()
        } catch {
            banner = ShellBanner(message: readable(error), note: true)
        }
    }

    func toggleConversationTag(_ conversation: DbConversationSummary, tagId: Int, add: Bool) async {
        guard let client else { return }
        do {
            try await client.updateConversationTags(
                conversationId: conversation.id,
                add: add ? [tagId] : [],
                remove: add ? [] : [tagId]
            )
            await refresh()
        } catch {
            banner = ShellBanner(message: readable(error), note: true)
        }
    }

    func loadKsRules(for agentType: String) async {
        guard agentType == "grok" || agentType == "codex", let client else { return }
        if let rules = try? await client.ksRulesList(agentType: agentType), self.client === client {
            ksRulesByAgent[agentType] = rules
        }
    }

    func ksPreviewRules(for agentType: String) -> [KsPreviewRule] {
        guard let rules = ksRulesByAgent[agentType] else { return [] }
        return KeysmithRewriteEngine.buildPreviewRules(from: rules)
    }

    func matchingKsHits(for text: String, agentType: String) -> [KsRewriteHit] {
        KeysmithRewriteEngine.findRewriteHits(in: text, rules: ksPreviewRules(for: agentType))
    }

    func queueComposerInsert(_ snippet: String) {
        pendingInsertText = snippet
    }

    func queueComposerQuote(_ excerpt: String) {
        let trimmed = excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pendingQuoteText = trimmed
    }

    func refreshOverviewAssistants(server: UUID) async {
        guard overviewBoard.visible else { return }
        if server == activeServerId {
            await refreshPersonalBots()
        } else if let api = clientForServer(server.uuidString),
                  let bots = try? await api.listPersonalAgentBots(), !Task.isCancelled,
                  overviewBoard.visible, clientForServer(server.uuidString) === api, server != activeServerId,
                  let name = servers.first(where: { $0.id == server })?.name {
            overviewBoard.syncAssistants(bots, server: server, name: name, live: liveSessions)
            overviewBoard.sync(liveSessions, model: self)
        }
    }

    func syncOverviewAssistants() {
        guard let server = activeServer else { return }
        overviewBoard.syncAssistants(personalBots, server: server.id, name: server.name, live: liveSessions)
    }

    func refreshPersonalBots() async {
        guard let client else { return }
        if let list = try? await client.listPersonalAgentBots(), self.client === client {
            let previousBusy = previousBusyPersonalBotIds
            var nextBusy = Set<Int>()
            for bot in list {
                if bot.live.isBusy {
                    nextBusy.insert(bot.id)
                } else if previousBusy.contains(bot.id) {
                    // Bot just finished working while user may be in another chat or background
                    let sessionKey = bot.isPrimary ? "pa:0" : "pa:\(bot.id)"
                    // The open assistant already reports its own terminal event from its snapshot.
                    if observedAssistant?.activitySessionId == sessionKey { continue }
                    let excerpt = CodegPlainText.cleanSummary(bot.live.lastLine?.text ?? "", maxChars: 96)
                    activityUpdate(ActivitySignal(
                        sessionId: sessionKey,
                        turnId: "pa-done-\(bot.id)-\(Int(Date().timeIntervalSince1970))",
                        state: CodegActivityState.completed,
                        sessionTitle: bot.displayName,
                        agentName: "个人助手",
                        phaseLabel: "回复已完成",
                        summaryText: excerpt.isEmpty ? "\(bot.displayName) 已回复" : excerpt,
                        pendingActionTitle: nil,
                        pendingRequestId: nil,
                        pendingAllowOptionId: nil,
                        pendingDenyOptionId: nil,
                        connectionId: sessionKey,
                        startedAtMs: nil,
                        forceRefresh: true
                    ))
                }
            }
            previousBusyPersonalBotIds = nextBusy
            personalBots = list
        }
    }

    func observeAssistant(_ session: PersonalAgentSession) {
        observedAssistant = session
        session.onActivity = { [weak self, weak session] signal in
            guard let self, let session, self.observedAssistant === session else { return }
            self.emitPersonalAgentActivity(signal)
        }
        session.onStopped = { [weak self, weak session] in
            guard let self, let session, self.observedAssistant === session else { return }
            self.observedAssistant = nil
            self.keepAlive.endTurn(reason: "pa_session_stop")
        }
    }

    private func emitPersonalAgentActivity(_ signal: ActivitySignal) {
        if signal.state == CodegActivityState.running {
            keepAlive.beginTurn(key: "pa:\(signal.sessionId)", reason: "pa_turn_start")
            Task { await activity.requestNotificationAuthorizationIfNeeded() }
        }
        activityUpdate(signal)
        if CodegActivityState.isTerminal(signal.state) {
            if activity.hasPendingUpdates {
                keepAlive.endTurn(reason: "pa_turn_end") { [weak self] in
                    await self?.activity.flushPendingUpdates()
                }
            } else {
                keepAlive.endTurn(reason: "pa_turn_end")
            }
        }
    }

    func presentForegroundToast(
        serverId: String,
        sessionId: String,
        title: String,
        subtitle: String,
        isError: Bool,
        isWaiting: Bool = false
    ) {
        foregroundToastDismissTask?.cancel()
        foregroundToast = ForegroundCompletionToast(
            serverId: serverId,
            sessionId: sessionId,
            title: title,
            subtitle: subtitle,
            isError: isError,
            isWaiting: isWaiting,
            isPersonalAgent: sessionId.hasPrefix("pa:")
        )
        foregroundToastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_500_000_000)
            guard !Task.isCancelled else { return }
            self?.foregroundToast = nil
        }
    }

    func dismissForegroundToast() {
        foregroundToastDismissTask?.cancel()
        foregroundToastDismissTask = nil
        foregroundToast = nil
    }

    func actPersonalBotRoster(botId: Int, act: String) async {
        guard let client else { return }
        try? await client.actPersonalAgentRoster(botId: botId, act: act)
        await refreshPersonalBots()
    }

    @discardableResult
    func deletePersonalBot(botId: Int, deleteWorkdir: Bool = false) async -> Bool {
        guard let client else { return false }
        do {
            try await client.deletePersonalAgentBot(botId: botId, deleteWorkdir: deleteWorkdir)
            await refreshPersonalBots()
            return true
        } catch {
            banner = ShellBanner(message: "删除助手失败：\(readable(error))", note: true)
            return false
        }
    }

    func openServerFolder(path: String) async -> FolderDetail? {
        guard let client else { return nil }
        do {
            let opened = try await client.openFolder(path: path)
            if let idx = folders.firstIndex(where: { $0.id == opened.id }) {
                folders[idx] = opened
            } else {
                folders.insert(opened, at: 0)
            }
            draftFolderId = opened.id
            return opened
        } catch {
            banner = ShellBanner(message: readable(error), note: true)
            return nil
        }
    }

    func saveServer(_ draft: ServerDraft) async -> String? {
        guard let base = normalizeBaseURL(draft.baseURL) else {
            return "地址无效。需要 http 或 https，不能带账号密码。"
        }
        guard let speech = normalizeSpeechURL(draft.speechURL) else {
            return "语音地址无效。可以留空，或填写 ws 或 wss。"
        }
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmedName.isEmpty ? (URL(string: base)?.host ?? "服务器") : String(trimmedName.prefix(40))
        let typedToken = draft.token.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = draft.id.flatMap { store.server($0) }
        let token: String
        if !typedToken.isEmpty {
            token = typedToken
        } else if let id = existing?.id, let saved = store.token(for: id) {
            token = saved
        } else {
            return "请填写访问令牌"
        }
        let healthy = await CodegClient.health(baseURL: base, token: token)
        if Task.isCancelled { return "已取消" }
        if !healthy { return "无法连接服务器，或访问令牌不正确" }

        let server: CodegServer
        if var current = existing {
            current.name = name
            current.baseURL = base
            current.speechURL = speech
            current.pinned = draft.pinned
            server = current
        } else {
            server = CodegServer(
                id: draft.id ?? UUID(),
                name: name,
                baseURL: base,
                speechURL: speech,
                pinned: draft.pinned,
                sortIndex: 0,
                trusted: false,
                latencyMs: nil,
                lastUsedAt: nil,
                memory: .empty
            )
        }
        remoteClients.removeValue(forKey: server.id)
        stopBackgroundChats(for: server.id)
        remoteActivities.remove(server: server.id)
        probes.invalidate(server.id)
        store.upsert(server)
        store.setToken(token, for: server.id)
        configureActivityServers()
        servers = store.servers
        syncServerDirectoryForShare()
        let shouldSelect = activeServerId == nil || activeServerId == server.id || store.servers.count == 1
        if shouldSelect {
            select(server.id)
        }
        return nil
    }

    func removeServer(_ id: UUID) {
        let removingActive = activeServerId == id
        let fallback = store.displayOrder().first { $0.id != id }?.id
        remoteClients.removeValue(forKey: id)
        stopBackgroundChats(for: id)
        remoteActivities.remove(server: id)
        probes.invalidate(id)
        overviewBoard.forget(server: id)
        store.remove(id)
        configureActivityServers()
        servers = store.servers
        syncServerDirectoryForShare()
        guard removingActive else { return }
        client = nil
        voice.reset()
        voiceKey = nil
        voiceUI.isRecording = false
        voiceUI.isStoppingSpeech = false
        voiceUI.isSpeaking = false
        voiceUI.speakingTurnId = nil
        folders = []
        conversationSummaries = []
        agents = []
        serverIosSettings = nil
        voiceServerStatus = nil
        voiceServerSettings = nil
        if let fallback {
            select(fallback)
        } else {
            activeServerId = nil
            store.activeId = nil
            store.save()
            phase = .idle
            isLoadingList = false
            refreshInbox()
        }
    }

    func applyManualOrder(_ ids: [UUID]) {
        for (index, id) in ids.enumerated() {
            store.update(id) { $0.sortIndex = index }
        }
        servers = store.servers
        syncServerDirectoryForShare()
    }

    func probe(baseURL: String, token: String) async -> String {
        guard let base = normalizeBaseURL(baseURL) else { return "地址无效" }
        let started = Date()
        let ok = await CodegClient.health(baseURL: base, token: token)
        if !ok { return "无法连接或令牌不正确" }
        let ms = max(0, Int(Date().timeIntervalSince(started) * 1000))
        return "连接正常 · \(ms) ms"
    }

    func refreshServerStatuses() {
        for server in store.servers {
            let id = server.id
            guard let ticket = probes.begin(id) else { continue }
            Task { [weak self] in
                guard let self else { return }
                let result = await self.measureServer(id)
                self.probes.finish(id, ticket: ticket, result: result)
            }
        }
    }

    func probeServer(_ id: UUID) async -> ServerProbeState {
        let ticket = probes.begin(id, manual: true)
        let result = await measureServer(id)
        if let ticket { probes.finish(id, ticket: ticket, result: result, manual: true) }
        return result
    }

    private func measureServer(_ id: UUID) async -> ServerProbeState {
        guard let server = store.server(id) else {
            return ServerProbeState(ok: false, message: "找不到服务器")
        }
        guard let token = store.token(for: id), !token.isEmpty else {
            return ServerProbeState(ok: false, message: "未配置访问令牌")
        }
        guard let base = normalizeBaseURL(server.baseURL) else {
            return ServerProbeState(ok: false, message: "地址无效")
        }
        let start = ProcessInfo.processInfo.systemUptime
        guard await CodegClient.health(baseURL: base, token: token) else {
            return ServerProbeState(ok: false, message: "无法连接或令牌失效")
        }
        let ms = max(0, Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
        return ServerProbeState(ok: true, latencyMs: ms, message: "在线 · \(ms) ms")
    }

    func makeSession(
        conversation: DbConversationSummary?,
        agentType: String?,
        folderId overrideFolderId: Int? = nil,
        existingConversationId: Int? = nil
    ) -> ChatSession? {
        guard let client, let server = activeServer, store.token(for: server.id) != nil else {
            return nil
        }
        let targetId = conversation?.id ?? existingConversationId
        leaveChat(activeChatSession)
        let session: ChatSession
        if let id = targetId,
           let retained = backgroundChats.removeValue(forKey: BackgroundChatKey(serverId: server.id, conversationId: id)) {
            remoteActivities.detach(server: server.id, id: id)
            retained.setKeepAliveInBackground(false)
            activity.releaseChat(serverId: server.id, id: id, end: false)
            session = retained
            ClientLog.shared.record("activity", "restore id=\(id) backgroundChats=\(backgroundChats.count)")
        } else if let id = targetId,
                  let promoted = remoteActivities.take(server: server.id, id: id) {
            let folder = (conversation?.folderId ?? promoted.folderId).flatMap { fid in folders.first { $0.id == fid } }
            promoted.promoteFromActivityObserver(
                folder: folder,
                agentDisplayName: agentDisplayName(conversation?.agentType ?? promoted.agentType)
            )
            session = promoted
            ClientLog.shared.record("activity", "promote id=\(id) turns=\(promoted.turns.count) live=\(promoted.liveBlocks.count)")
        } else if let conversation {
            let folder = folders.first { $0.id == conversation.folderId }
            session = ChatSession(
                client: client,
                serverId: server.id,
                agentType: conversation.agentType,
                agentDisplayName: agentDisplayName(conversation.agentType),
                conversation: conversation,
                folder: folder,
                initialKeysmithInject: nil,
                initialKeysmithRewrite: nil,
                initialTurnStartedAtMs: existingTurnStartedAtMs(conversationId: conversation.id)
            )
        } else {
            let agent = agentType ?? draftAgentType
            let targetFolderId = overrideFolderId ?? (existingConversationId == nil ? draftFolderId : nil)
            let folder = targetFolderId.flatMap { fid in folders.first { $0.id == fid } }
            let cached = agentOptionsByType[agent]
            session = ChatSession(
                client: client,
                serverId: server.id,
                agentType: agent,
                agentDisplayName: agentDisplayName(agent),
                conversation: nil,
                folder: folder,
                preferredModeId: draftModeId,
                preferredConfigValues: draftConfigValues,
                initialModes: cached?.modes,
                initialConfigOptions: cached?.configOptions ?? [],
                initialKeysmithInject: UserDefaults.standard.object(forKey: Self.ksInjectKey) == nil ? nil : draftKeysmithInject,
                initialKeysmithRewrite: UserDefaults.standard.object(forKey: Self.ksRewriteKey) == nil ? nil : draftKeysmithRewrite
            )
        }
        configureChat(session, serverID: server.id, isDraft: conversation == nil)
        activity.selectActivity(serverId: server.id, sessionId: targetId.map(String.init))
        if activeChatSession !== session {
            observedAssistant = nil
            keepAlive.endTurn(reason: "session_switched")
        }
        activeChatSession = session
        if session.turnStartedAtMs != nil {
            let key = "chat:\(ObjectIdentifier(session).hashValue):\(session.turnEpoch)"
            keepAlive.beginTurn(key: key, reason: "session_restored")
        }
        return session
    }

    private func configureChat(_ session: ChatSession, serverID: UUID, isDraft: Bool) {
        session.agentNameResolver = { [weak self] type in
            self?.agentDisplayName(type) ?? type
        }
        session.onConversationChanged = { [weak self] in
            Task { @MainActor in await self?.refresh() }
        }
        session.onConversationStatusChanged = { [weak self] id, status in
            self?.applyLocalConversationStatus(id: id, status: status, serverId: serverID)
        }
        session.onActivity = { [weak self, weak session] signal in
            guard let self, let session else { return }
            let visible = self.activeServerId == serverID && self.activeChatSession === session
            let retained = session.conversationId.flatMap {
                self.backgroundChats[BackgroundChatKey(serverId: serverID, conversationId: $0)]
            } === session
            guard visible || retained else { return }
            if visible && (signal.newTurn || (isDraft && session.conversationId != nil)) {
                self.activity.selectActivity(serverId: serverID, sessionId: signal.sessionId)
            }
            self.activityUpdate(signal, origin: serverID)
        }
        session.onTurnStartedChanged = { [weak self, weak session] convId, ms in
            guard let self, let session else { return }
            self.saveTurnStartedAtMs(ms, conversationId: convId, serverId: serverID)
            if self.activeServerId == serverID, ms == nil, let convId,
               self.conversationSummaries.first(where: { $0.id == convId })?.status == "in_progress" {
                self.scheduleWorkspaceReload(delayMs: 350)
            }
            guard self.activeServerId == serverID && self.activeChatSession === session else {
                if ms == nil, let id = session.conversationId {
                    let key = BackgroundChatKey(serverId: serverID, conversationId: id)
                    if self.backgroundChats[key] === session {
                        self.finishBackgroundChat(session, key: key)
                    }
                }
                return
            }
            if ms != nil {
                let key = "chat:\(ObjectIdentifier(session).hashValue):\(session.turnEpoch)"
                self.keepAlive.beginTurn(key: key)
                Task { await self.activity.requestNotificationAuthorizationIfNeeded() }
            } else if self.activity.hasPendingUpdates {
                self.keepAlive.endTurn { [weak self] in
                    await self?.activity.flushPendingUpdates()
                }
            } else {
                self.keepAlive.endTurn()
            }
        }
        session.onStopped = { [weak self, weak session] in
            guard let self, let session, self.activeChatSession === session else { return }
            self.keepAlive.endTurn(reason: "session_stop")
        }
    }

    func uploadAttachment(serverID: UUID? = nil, data: Data, fileName: String, mimeType: String?) async -> PromptAttachment? {
        guard let client = (serverID ?? activeServerId).flatMap({ clientForServer($0.uuidString) }) else {
            banner = ShellBanner(message: "还没有连接服务器", note: true)
            return nil
        }
        do {
            let result = try await client.uploadAttachment(data: data, fileName: fileName, mimeType: mimeType)
            let mime = result.mimeType ?? mimeType
            let isImage = (mime ?? "").hasPrefix("image/")
            return PromptAttachment(
                name: result.name,
                mimeType: mime,
                path: result.path,
                isImage: isImage,
                previewData: isImage ? data : nil
            )
        } catch is CancellationError {
            return nil
        } catch {
            banner = ShellBanner(message: readable(error), note: true)
            return nil
        }
    }

    // MARK: - URL Handling (Deep Links, Direct Share Handoff, System "Open With Codeg")

    func handleOpenURL(_ url: URL) {
        if url.isFileURL {
            Task { await importFileURLDirectly(url) }
            return
        }
        if url.scheme?.lowercased() == "codeg", url.host?.lowercased() == "attach" {
            Task { await importAttachDeepLink(url) }
            return
        }
        // Parse full CodegActivityLink FIRST (includes `serverId`, `turnId`, `action=voice|compose`)
        if let target = CodegActivityLink.parse(url) {
            guard let server = UUID(uuidString: target.serverId), store.server(server) != nil else { return }
            if server != activeServerId { select(server) }
            if target.sessionId.hasPrefix("pa:") {
                let rawBot = String(target.sessionId.dropFirst(3))
                let botNum = Int(rawBot) ?? 0
                pendingOpenConversationId = nil
                pendingOpenExternalSessionId = nil
                pendingOpenPersonalBotId = botNum
                pendingOpenPersonalNonce = UUID()
            } else if let numeric = Int(target.sessionId), numeric > 0 {
                pendingOpenPersonalBotId = nil
                pendingOpenExternalSessionId = nil
                pendingOpenConversationId = numeric
                pendingOpenNonce = UUID()
            } else if !target.sessionId.isEmpty {
                pendingOpenPersonalBotId = nil
                if let matched = conversationSummaries.first(where: { $0.externalId == target.sessionId }) {
                    pendingOpenExternalSessionId = nil
                    pendingOpenConversationId = matched.id
                    pendingOpenNonce = UUID()
                } else if let active = activeChatSession,
                          (active.connectionId == target.sessionId || active.conversationId != nil),
                          let activeId = active.conversationId,
                          active.connectionId == target.sessionId {
                    pendingOpenExternalSessionId = nil
                    pendingOpenConversationId = activeId
                    pendingOpenNonce = UUID()
                } else {
                    pendingOpenExternalSessionId = target.sessionId
                    pendingOpenNonce = UUID()
                    Task { await self.refresh() }
                }
            }
            if let action = target.action, !action.isEmpty {
                pendingComposerAction = action
                pendingComposerActionNonce = UUID()
            }
            return
        }
        // Fallback for bare in-app / markdown session mentions: codeg://session/<conversationId> (no serverId query)
        if url.scheme?.lowercased() == "codeg", url.host?.lowercased() == "session" {
            let trimmed = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let numeric = Int(trimmed), numeric > 0 {
                pendingOpenExternalSessionId = nil
                pendingOpenConversationId = numeric
                pendingOpenNonce = UUID()
                return
            }
        }
    }

    func clearActivityVisibility() { activity.setVisibleSessionId(nil, serverId: activeServerId) }

    private func importFileURLDirectly(_ url: URL) async {
        guard let server = activeServerId else { banner = ShellBanner(message: "请先连接服务器", note: true); return }
        let target = visibleShareSession
        if let attachment = await uploadPickedFile(url, server: server) {
            pendingShares.append(ComposerShare(server: server, session: target, files: [attachment], text: ""))
        }
    }

    func uploadPickedFile(_ url: URL, server: UUID) async -> PromptAttachment? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let staged = try await CodegStaging.stageFile(url, suggestedName: url.lastPathComponent, uti: nil)
            guard let local = staged.fileURL, !staged.oversize else { throw FileFlowError(message: "文件超过 20 MB 上限") }
            defer { try? FileManager.default.removeItem(at: local) }
            let data = try Data(contentsOf: local, options: .mappedIfSafe)
            return await uploadAttachment(serverID: server, data: data, fileName: staged.name, mimeType: staged.mime)
        } catch {
            banner = ShellBanner(message: "\(url.lastPathComponent)：\(error.localizedDescription)", note: true)
            return nil
        }
    }

    private func importAttachDeepLink(_ url: URL) async {
        guard let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let raw = query.first(where: { $0.name == "ids" })?.value else { return }
        let ids = raw.split(separator: ",").map(String.init)
        guard !ids.isEmpty, ids.count <= CodegShared.maxShareItems, Set(ids).count == ids.count,
              ids.allSatisfy(CodegNames.isItemID), importingShareIDs.isDisjoint(with: ids) else { return }
        // The committed manifest owns the destination. A deep link only identifies the batch.
        let items = ids.compactMap { InboxStore.item($0) }
        let resolvedServer: UUID?
        if let rawServer = items.first?.serverId {
            resolvedServer = UUID(uuidString: rawServer)
        } else {
            resolvedServer = activeServerId
        }
        guard let first = items.first, items.count == ids.count,
              let server = resolvedServer,
              store.server(server) != nil, items.allSatisfy({ $0.serverId == first.serverId && $0.sessionId == first.sessionId }),
              items.allSatisfy({ !$0.oversize && InboxStore.verify($0.id) }) else {
            banner = ShellBanner(message: "分享文件或目标服务端不可用，请重新分享", note: true)
            return
        }
        importingShareIDs.formUnion(ids)
        defer { importingShareIDs.subtract(ids); refreshInbox() }
        if server != activeServerId { select(server) }
        let target = first.sessionId ?? visibleShareSession
        if let target { queueOpen(sessionId: target, serverId: server.uuidString) }
        refreshInbox()
        var files: [PromptAttachment] = []
        var snippets: [String] = []
        for item in items {
            if let text = item.text, item.kind != .file { snippets.append(text); continue }
            guard let attachment = await importInboxItem(item, serverID: server, removeAfterUpload: false) else { return }
            files.append(attachment)
        }
        pendingShares.append(ComposerShare(server: server, session: target, files: files, text: snippets.joined(separator: "\n")))
        for id in ids { try? InboxStore.remove(id) }
    }

    func consumeShares(server: UUID, session: String?) -> [ComposerShare] {
        guard server == activeServerId else { return [] }
        let matches = pendingShares.filter { $0.matches(server: server, session: session) }
        if !matches.isEmpty { pendingShares.removeAll { $0.matches(server: server, session: session) } }
        return matches
    }

    func clearPendingOpen() {
        pendingOpenConversationId = nil
        pendingOpenPersonalBotId = nil
    }

    /// 预约在打开指定会话后跳转到全文搜索命中的消息位置。
    func queueSearchLocate(conversationId: Int, matchId: Int64, query: String? = nil) {
        pendingSearchLocate = PendingSearchLocate(
            conversationId: conversationId,
            matchId: matchId,
            query: query,
            nonce: UUID()
        )
    }

    /// 取出并消费指定会话的待定位搜索命中 ID。
    func consumeSearchLocate(for conversationId: Int) -> PendingSearchLocate? {
        guard let pending = pendingSearchLocate, pending.conversationId == conversationId else {
            return nil
        }
        pendingSearchLocate = nil
        return pending
    }

    func setVisibleConversationId(_ id: Int?) {
        setVisibleActivity(id.map(String.init))
        if let id {
            markConversationReadIfNeeded(id)
        }
    }

    /// 进入存在未读回合的会话时，立即向服务端上报已读水位并清除本地未读标记。
    func markConversationReadIfNeeded(_ conversationId: Int) {
        guard let idx = conversationSummaries.firstIndex(where: { $0.id == conversationId }),
              conversationSummaries[idx].isUnread,
              let endedAt = conversationSummaries[idx].turnEndedAt,
              let client = apiClient else { return }
        conversationSummaries[idx].readThroughAt = endedAt
        Task {
            try? await client.markConversationRead(conversationId: conversationId, seenTurnEndedAt: endedAt)
        }
    }

    func setVisiblePersonalBotId(_ botId: Int?) {
        let id = botId ?? 0
        let primary = id <= 0 || personalBots.first(where: { $0.id == id })?.isPrimary == true
        let sessionId = primary ? "pa:0" : "pa:\(id)"
        if let activeServerId { activity.selectActivity(serverId: activeServerId, sessionId: sessionId) }
        setVisibleActivity(sessionId)
    }

    private func setVisibleActivity(_ sessionId: String?) {
        if let server = activeServerId, visibleShareSession != sessionId {
            visibleShareSession = sessionId
            ServerDirectory.setCurrentSession(sessionId, server: server.uuidString)
        }
        activity.setVisibleSessionId(sessionId, serverId: activeServerId)
        if let toast = foregroundToast, UUID(uuidString: toast.serverId) == activeServerId,
           toast.sessionId == sessionId { dismissForegroundToast() }
    }

    // MARK: - Active Turn Start & Last Viewed Window Persistence

    func existingTurnStartedAtMs(conversationId: Int?) -> Int64? {
        guard let conversationId, let serverId = activeServerId?.uuidString else { return nil }
        if let liveMs = activity.activeStartedAtMs(serverId: serverId, sessionId: String(conversationId)), liveMs > 0 {
            return liveMs
        }
        let key = "codeg.ios.turnStart.\(serverId).\(conversationId)"
        let stored = UserDefaults.standard.object(forKey: key) as? Int64
            ?? (UserDefaults.standard.object(forKey: key) as? NSNumber)?.int64Value
        if let stored, stored > 0 {
            let ageMs = Int64(Date().timeIntervalSince1970 * 1000) - stored
            if ageMs >= 0 && ageMs < 6 * 3600 * 1000 {
                return stored
            }
            UserDefaults.standard.removeObject(forKey: key)
        }
        return nil
    }

    func saveTurnStartedAtMs(_ ms: Int64?, conversationId: Int?, serverId: UUID? = nil) {
        guard let conversationId, let serverId = (serverId ?? activeServerId)?.uuidString else { return }
        let key = "codeg.ios.turnStart.\(serverId).\(conversationId)"
        if let ms, ms > 0 {
            UserDefaults.standard.set(NSNumber(value: ms), forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    func saveLastViewedChat(conversationId: Int) {
        guard let sid = activeServerId?.uuidString else { return }
        UserDefaults.standard.set("chat:\(conversationId)", forKey: "codeg.ios.lastDest.\(sid)")
    }

    func saveLastViewedPersonalAgent(botId: Int?) {
        guard let sid = activeServerId?.uuidString else { return }
        let suffix = botId.map(String.init) ?? "primary"
        UserDefaults.standard.set("pa:\(suffix)", forKey: "codeg.ios.lastDest.\(sid)")
    }

    func loadLastViewedDestination() -> LastViewedDestination? {
        guard let sid = activeServerId?.uuidString,
              let raw = UserDefaults.standard.string(forKey: "codeg.ios.lastDest.\(sid)") else {
            return nil
        }
        if raw.hasPrefix("pa:") {
            let tail = String(raw.dropFirst(3))
            if tail == "primary" {
                return .personalAgent(botId: nil)
            }
            return .personalAgent(botId: Int(tail))
        }
        if raw.hasPrefix("chat:"), let cid = Int(raw.dropFirst(5)), cid > 0 {
            return .chat(conversationId: cid)
        }
        return nil
    }

    func consumePendingComposerAction() -> String? {
        let action = pendingComposerAction
        pendingComposerAction = nil
        return action
    }

    // MARK: - Per-Window Composer Drafts (Isolated Per Conversation / Personal Agent Window)

    func loadDraft(forKey key: String) -> ComposerWindowDraft {
        windowDrafts[key] ?? ComposerWindowDraft()
    }

    func saveDraft(_ draft: ComposerWindowDraft, forKey key: String) {
        if draft.isEmpty {
            windowDrafts.removeValue(forKey: key)
        } else {
            windowDrafts[key] = draft
        }
    }

    func clearDraft(forKey key: String) {
        windowDrafts.removeValue(forKey: key)
    }

    /// Resolves a conversation by id even if not yet present in the cached `conversations` list
    /// (e.g. brand-new Grok/Codex session jumped into from Dynamic Island or notification).
    func resolveConversationSummary(id: Int) async -> DbConversationSummary? {
        if let existing = conversationSummaries.first(where: { $0.id == id }) {
            return existing
        }
        guard let client else { return nil }
        if let detail = try? await client.getFolderConversation(conversationId: id, tailTurns: 1) {
            let summary = detail.summary
            if !conversationSummaries.contains(where: { $0.id == summary.id }) {
                conversationSummaries.insert(summary, at: 0)
            }
            return summary
        }
        await refresh()
        return conversationSummaries.first(where: { $0.id == id })
    }

    func refreshInbox() {
        let active = activeServerId?.uuidString.lowercased()
        inbox = InboxStore.list().filter { item in
            guard !importingShareIDs.contains(item.id) else { return false }
            guard let serverId = item.serverId?.lowercased(), !serverId.isEmpty else { return true }
            return serverId == active
        }
    }

    func importInboxItem(_ item: InboxItem, serverID: UUID? = nil, removeAfterUpload: Bool = true) async -> PromptAttachment? {
        guard let server = serverID ?? activeServerId,
              item.serverId == nil || item.serverId.flatMap({ UUID(uuidString: $0) }) == server else {
            banner = ShellBanner(message: "分享目标与当前服务端不一致", note: true)
            return nil
        }
        guard item.kind == .file, !item.oversize else {
            banner = ShellBanner(message: "只能导入未超限的文件", note: true)
            return nil
        }
        guard let url = InboxStore.blobURL(item.id) else {
            banner = ShellBanner(message: "找不到文件内容", note: true)
            return nil
        }
        do {
            let data = try Data(contentsOf: url)
            guard let attachment = await uploadAttachment(serverID: server, data: data, fileName: item.name, mimeType: item.mime) else {
                return nil
            }
            if removeAfterUpload { try? InboxStore.remove(item.id); refreshInbox() }
            return attachment
        } catch is CancellationError {
            return nil
        } catch {
            banner = ShellBanner(message: "读取分享文件失败", note: true)
            return nil
        }
    }

    func dismissInboxItem(_ item: InboxItem) {
        try? InboxStore.remove(item.id)
        refreshInbox()
    }

    // MARK: - Voice & TTS

    private func refreshVoiceConfiguration() {
        guard let client else { return }
        Task { @MainActor [weak self] in
            async let status = try? client.getVoiceStatus()
            async let settings = try? client.getVoiceSettings()
            let (loadedStatus, loadedSettings) = await (status, settings)
            guard let self, self.client === client else { return }
            if let loadedStatus { self.voiceServerStatus = loadedStatus }
            if let loadedSettings { self.voiceServerSettings = loadedSettings }
        }
    }

    private func cancelPendingPolishPrepare() {
        guard let task = pendingPolishPrepare else { return }
        pendingPolishPrepare = nil
        let cancelClient = speechClient
        Task {
            if let id = await task.value {
                await cancelClient?.cancelVoice(id: id)
            }
        }
    }

    func startSpeech(sessionId: String?, before: String = "", serverID: UUID? = nil) {
        let target = serverID ?? activeServerId
        ClientLog.shared.record("voice", "start")
        guard let target, let server = store.server(target), let token = store.token(for: target),
              let api = clientForServer(target.uuidString) else {
            voiceUI.speechError = "还没有可用的服务器令牌"
            return
        }
        guard target != activeServerId || isSpeechInputAvailable else {
            voiceUI.speechError = "服务端尚未启用或配置语音输入"
            return
        }
        cancelPendingPolishPrepare()
        voiceUI.recordingID = UUID()
        speechClient = api
        speechSettings = target == activeServerId ? voiceServerSettings : nil
        if speechSettings == nil {
            let id = voiceUI.recordingID
            Task { @MainActor [weak self] in
                let settings = try? await api.getVoiceSettings()
                guard let self, self.voiceUI.recordingID == id else { return }
                self.speechSettings = settings
            }
        }
        voiceUI.speechError = nil
        voiceUI.isStoppingSpeech = false
        voiceUI.isPolishingSpeech = false
        voiceUI.polishFailed = false
        voiceUI.liveTranscription = nil
        voiceUI.isRecording = true
        voiceUI.isSpeechDraftUnrevised = true
        voiceUI.speechTranscript = ""
        voiceUI.polishedSpeechCandidate = nil
        keepAlive.setAudioSuspended(true)
        speechBeforeContext = String(before.suffix(500))
        voice.start(
            server: server,
            token: token,
            language: speechSettings?.language,
            sessionId: sessionId
        )
    }

    func stopSpeech() {
        ClientLog.shared.record("voice", "stop")
        // Flip UI state immediately so the waveform button animates back on the very first frame (120fps)
        voiceUI.isRecording = false
        voiceUI.isStoppingSpeech = true
        if speechSettings?.isPolishReady == true, let client = speechClient {
            cancelPendingPolishPrepare()
            pendingPolishPrepare = Task {
                try? await client.prepareVoicePolish().polishId
            }
        }
        voice.stop()
    }

    func cancelSpeech() {
        voiceUI.recordingID = UUID()
        voiceUI.isPolishingSpeech = false
        speechBeforeContext = ""
        cancelPendingPolishPrepare()
        speechClient = nil
        speechSettings = nil
        voice.cancel()
        voiceUI.isRecording = false
        voiceUI.isStoppingSpeech = false
        voiceUI.isSpeechDraftUnrevised = false
        voiceUI.polishedSpeechCandidate = nil
        keepAlive.setAudioSuspended(voiceUI.isSpeaking)
    }

    func clearSpeechError() {
        voiceUI.speechError = nil
    }

    func clearPolishedSpeechCandidate() {
        voiceUI.polishedSpeechCandidate = nil
    }

    func speak(_ text: String, turnId: String? = nil) {
        guard let server = activeServer, let token = store.token(for: server.id) else {
            voiceUI.speechError = "还没有可用的服务器令牌"
            return
        }
        guard isTtsAvailable else {
            voiceUI.speechError = "服务端未启用或未配置文字转语音"
            return
        }
        voiceUI.speechError = nil
        voiceUI.isSpeaking = true
        voiceUI.speakingTurnId = turnId
        keepAlive.setAudioSuspended(true)
        voice.speak(text: text, server: server, token: token)
    }

    func stopSpeaking() {
        voice.stopSpeaking()
        voiceUI.isSpeaking = false
        voiceUI.speakingTurnId = nil
        keepAlive.setAudioSuspended(voiceUI.isRecording)
    }

    // MARK: - Internal Helpers

    private func configureActivityServers() {
        activity.configureServers(store.servers.compactMap { server -> [String: Any]? in
            guard let token = store.token(for: server.id), !token.isEmpty else { return nil }
            return ["serverId": server.id.uuidString, "baseURL": server.baseURL, "token": token, "name": server.name]
        })
    }

    private func configureForActiveServer() {
        configureActivityServers()
        refreshGeneration += 1
        guard let server = activeServer, let token = store.token(for: server.id), !token.isEmpty else {
            client = nil
            if voiceKey != nil {
                voice.reset()
                voiceKey = nil
                voiceUI.isRecording = false
                voiceUI.isStoppingSpeech = false
                voiceUI.isSpeaking = false
                voiceUI.speakingTurnId = nil
            }
            return
        }
        if let cached = remoteClients[server.id],
           cached.baseURL == server.baseURL,
           cached.token == token {
            client = cached.client
        } else {
            let created = CodegClient(baseURL: server.baseURL, token: token)
            remoteClients[server.id] = (server.baseURL, token, created)
            client = created
        }
        let key = "\(server.id.uuidString)|\(server.baseURL)|\(server.speechURL)"
        if key != voiceKey {
            voice.reset()
            voiceKey = key
            voiceUI.isRecording = false
            voiceUI.isStoppingSpeech = false
            voiceUI.isSpeaking = false
            voiceUI.speakingTurnId = nil
            voiceUI.speechTranscript = ""
        }

    }

    private func syncServerDirectoryForShare(includeSessions: Bool = false) {
        ServerDirectory.publish(servers: store.summaries())
        ServerDirectory.setActiveServer(activeServerId?.uuidString)
        if includeSessions, let activeId = activeServerId?.uuidString {
            var rows: [[String: Any]] = conversations.prefix(12).map {
                [
                    "id": String($0.id),
                    "name": ($0.title?.isEmpty == false ? $0.title! : "未命名会话"),
                ]
            }
            if let visibleShareSession, let current = conversations.first(where: { String($0.id) == visibleShareSession }) {
                rows.removeAll { ($0["id"] as? String) == visibleShareSession }
                rows.insert(["id": visibleShareSession, "name": current.title ?? "当前会话"], at: 0)
            }
            rows += personalBots.map { ["id": $0.overviewSession, "name": $0.displayName] as [String: Any] }
            ServerDirectory.replaceSessions(rows, serverID: activeId)
        }
    }

    private func activityUpdate(_ signal: ActivitySignal, origin: UUID? = nil) {
        ClientLog.shared.record("activity", "event state=\(signal.state) chars=\(signal.summaryText.count) command=\(signal.commandDescription != nil)")
        guard let id = origin ?? activeServerId, let server = store.server(id) else { return }
        guard CodegActivityLink.isSessionToken(signal.sessionId), CodegActivityLink.isSessionToken(signal.turnId) else {
            return
        }
        var payload: [String: Any] = [
            "serverId": server.id.uuidString,
            "sessionId": signal.sessionId,
            "turnId": signal.turnId,
            "state": signal.state,
            "updatedAt": NSNumber(value: Int(Date().timeIntervalSince1970 * 1000)),
            "sessionTitle": signal.sessionTitle,
            "agentName": signal.agentName,
            "phaseLabel": signal.phaseLabel,
            "summaryText": signal.summaryText,
            "forceRefresh": signal.forceRefresh,
            "newTurn": signal.newTurn,
        ]
        if let detail = signal.detail { payload["islandDetail"] = detail }
        if let type = signal.agentType { payload["agentType"] = type }
        if let command = signal.commandDescription { payload["commandDescription"] = command }
        if let started = signal.startedAtMs, started > 0 {
            payload["startedAt"] = NSNumber(value: started)
        }
        if let suggestion = signal.promptSuggestion, suggestion.utf8.count <= 1200 {
            payload["promptSuggestion"] = suggestion
        }
        if let v = signal.pendingActionTitle { payload["pendingActionTitle"] = v }
        if let v = signal.pendingRequestId { payload["pendingRequestId"] = v }
        if let v = signal.pendingAllowOptionId { payload["pendingAllowOptionId"] = v }
        if let v = signal.pendingDenyOptionId { payload["pendingDenyOptionId"] = v }
        if let v = signal.connectionId { payload["connectionId"] = v }
        activity.handle("activity.update", id: UUID().uuidString, payload: payload)
    }

    private func readable(_ error: Error) -> String {
        if let api = error as? CodegAPIError { return api.message }
        let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "请求失败" : text
    }
}

private final class ActivityOpenRelay {
    var open: ((String, [String: Any]) -> Void)?
}
