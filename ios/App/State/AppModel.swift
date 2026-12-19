import Combine
import Foundation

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

/// App-wide server, list, inbox, and voice state. Chat screens own a `ChatSession`.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var servers: [CodegServer] = []
    @Published private(set) var activeServerId: UUID?
    @Published private(set) var phase: ShellPhase = .idle
    @Published var banner: ShellBanner?
    @Published private(set) var folders: [FolderDetail] = []
    @Published private(set) var conversations: [DbConversationSummary] = []
    @Published private(set) var agents: [AcpAgentInfo] = []
    @Published private(set) var isLoadingList = false
    @Published private(set) var listError: String?
    @Published private(set) var inbox: [InboxItem] = []
    @Published private(set) var isRecording = false
    @Published private(set) var speechTranscript = ""
    @Published private(set) var isSpeaking = false
    @Published private(set) var speechError: String?
    @Published var pendingOpenConversationId: Int?

    private let store = ServerStore()
    private let voice = VoiceController()
    private let openRelay: ActivityOpenRelay
    private let activity: ActivityCoordinator
    private var client: CodegClient?
    private var refreshTask: Task<Void, Never>?
    private var voiceKey: String?

    var activeServer: CodegServer? {
        guard let id = activeServerId else { return nil }
        return servers.first { $0.id == id }
    }

    var hasToken: Bool {
        guard let id = activeServerId else { return false }
        return store.token(for: id) != nil
    }

    var displayServers: [CodegServer] { store.displayOrder() }
    var manualServers: [CodegServer] { store.manualOrder() }

    init() {
        let relay = ActivityOpenRelay()
        openRelay = relay
        activity = ActivityCoordinator { type, _, payload in
            relay.open?(type, payload)
        }
        openRelay.open = { [weak self] type, payload in
            guard type == Bridge.sessionOpen else { return }
            guard
                let serverId = payload["serverId"] as? String,
                let sessionId = payload["sessionId"] as? String,
                let url = CodegActivityLink.url(
                    sessionId: sessionId,
                    serverId: serverId,
                    turnId: payload["turnId"] as? String
                )
            else { return }
            self?.handleOpenURL(url)
        }
        voice.onTranscriptDelta = { [weak self] delta in
            self?.speechTranscript += delta
        }
        voice.onFinal = { [weak self] text in
            guard let self else { return }
            self.speechTranscript = text
            self.isRecording = false
        }
        voice.onState = { [weak self] state in
            self?.isSpeaking = state == "playing"
        }
        voice.onError = { [weak self] message in
            guard let self else { return }
            self.speechError = message
            self.isRecording = false
            self.isSpeaking = false
        }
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
    }

    func select(_ id: UUID) {
        guard store.server(id) != nil else { return }
        let previous = activeServerId
        store.previousId = previous
        store.activeId = id
        store.update(id) { $0.lastUsedAt = Date() }
        activeServerId = id
        servers = store.servers
        configureForActiveServer()
        folders = []
        conversations = []
        agents = []
        listError = nil
        phase = .connecting
        refreshTask?.cancel()
        refreshTask = Task { await refresh() }
    }

    func refresh() async {
        refreshInbox()
        guard let client else {
            phase = .idle
            isLoadingList = false
            return
        }
        phase = .connecting
        isLoadingList = true
        defer { isLoadingList = false }
        do {
            async let folderList = client.listAllFolderDetails()
            async let conversationList = client.listAllConversations()
            async let agentList = client.listAgents()
            let (nextFolders, nextConversations, nextAgents) = try await (folderList, conversationList, agentList)
            if Task.isCancelled { return }
            folders = nextFolders
            conversations = nextConversations
            agents = nextAgents
            phase = .online
            listError = nil
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            phase = .failed
            listError = readable(error)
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
        store.upsert(server)
        store.setToken(token, for: server.id)
        servers = store.servers
        let shouldSelect = activeServerId == nil || activeServerId == server.id || store.servers.count == 1
        if shouldSelect {
            select(server.id)
        }
        return nil
    }

    func removeServer(_ id: UUID) {
        let removingActive = activeServerId == id
        let fallback = store.displayOrder().first { $0.id != id }?.id
        store.remove(id)
        servers = store.servers
        guard removingActive else { return }
        client = nil
        voice.reset()
        voiceKey = nil
        isRecording = false
        isSpeaking = false
        folders = []
        conversations = []
        agents = []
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
    }

    func probe(baseURL: String, token: String) async -> String {
        guard let base = normalizeBaseURL(baseURL) else { return "地址无效" }
        let started = Date()
        let ok = await CodegClient.health(baseURL: base, token: token)
        if !ok { return "无法连接或令牌不正确" }
        let ms = max(0, Int(Date().timeIntervalSince(started) * 1000))
        return "连接正常 · \(ms) ms"
    }

    func makeSession(conversation: DbConversationSummary?, agentType: String?) -> ChatSession? {
        guard let client, let server = activeServer, store.token(for: server.id) != nil else {
            return nil
        }
        let session: ChatSession
        if let conversation {
            let folder = folders.first { $0.id == conversation.folderId }
            session = ChatSession(
                client: client,
                serverId: server.id,
                agentType: conversation.agentType,
                conversation: conversation,
                folder: folder
            )
        } else {
            let agent = agentType
                ?? agents.first(where: \.available)?.agentType
                ?? "grok"
            session = ChatSession(
                client: client,
                serverId: server.id,
                agentType: agent,
                conversation: nil,
                folder: nil
            )
        }
        session.onConversationChanged = { [weak self] in
            Task { @MainActor in
                await self?.refresh()
            }
        }
        session.onActivity = { [weak self] sessionId, turnId, state in
            self?.activityUpdate(sessionId: sessionId, turnId: turnId, state: state)
        }
        return session
    }

    func uploadAttachment(data: Data, fileName: String, mimeType: String?) async -> PromptAttachment? {
        guard let client else {
            banner = ShellBanner(message: "还没有连接服务器", note: true)
            return nil
        }
        do {
            let result = try await client.uploadAttachment(data: data, fileName: fileName, mimeType: mimeType)
            let mime = result.mimeType ?? mimeType
            return PromptAttachment(
                name: result.name,
                mimeType: mime,
                path: result.path,
                isImage: (mime ?? "").hasPrefix("image/")
            )
        } catch is CancellationError {
            return nil
        } catch {
            banner = ShellBanner(message: readable(error), note: true)
            return nil
        }
    }

    func handleOpenURL(_ url: URL) {
        guard let target = CodegActivityLink.parse(url) else { return }
        guard let serverId = UUID(uuidString: target.serverId) else { return }
        if activeServerId != serverId, store.server(serverId) != nil {
            select(serverId)
        }
        if let numeric = Int(target.sessionId), numeric > 0 {
            pendingOpenConversationId = numeric
        }
    }

    func clearPendingOpen() {
        pendingOpenConversationId = nil
    }

    func refreshInbox() {
        let active = activeServerId?.uuidString.lowercased()
        inbox = InboxStore.list().filter { item in
            guard let serverId = item.serverId?.lowercased(), !serverId.isEmpty else { return true }
            return serverId == active
        }
    }

    func importInboxItem(_ item: InboxItem) async -> PromptAttachment? {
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
            guard let attachment = await uploadAttachment(data: data, fileName: item.name, mimeType: item.mime) else {
                return nil
            }
            try? InboxStore.remove(item.id)
            refreshInbox()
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

    func startSpeech(sessionId: String?) {
        guard let server = activeServer, let token = store.token(for: server.id) else {
            speechError = "还没有可用的服务器令牌"
            return
        }
        guard !server.speechURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            speechError = "未配置语音服务器地址"
            return
        }
        speechError = nil
        isRecording = true
        speechTranscript = ""
        voice.start(server: server, token: token, sessionId: sessionId)
    }

    func stopSpeech() {
        voice.stop()
    }

    func cancelSpeech() {
        voice.cancel()
        isRecording = false
    }

    func clearSpeechError() {
        speechError = nil
    }

    func speak(_ text: String) {
        guard let server = activeServer, let token = store.token(for: server.id) else {
            speechError = "还没有可用的服务器令牌"
            return
        }
        isSpeaking = true
        voice.speak(text: text, server: server, token: token)
    }

    func stopSpeaking() {
        voice.stopSpeaking()
        isSpeaking = false
    }

    private func configureForActiveServer() {
        guard let server = activeServer, let token = store.token(for: server.id), !token.isEmpty else {
            client = nil
            if voiceKey != nil {
                voice.reset()
                voiceKey = nil
                isRecording = false
                isSpeaking = false
            }
            return
        }
        client = CodegClient(baseURL: server.baseURL, token: token)
        let key = "\(server.id.uuidString)|\(server.baseURL)|\(server.speechURL)"
        if key != voiceKey {
            voice.reset()
            voiceKey = key
            isRecording = false
            isSpeaking = false
            speechTranscript = ""
        }
        activity.handle(
            "activity.configure",
            id: UUID().uuidString,
            payload: [
                "serverId": server.id.uuidString,
                "baseURL": server.baseURL,
                "token": token,
            ]
        )
    }

    private func activityUpdate(sessionId: String, turnId: String, state: String) {
        guard let server = activeServer else { return }
        guard CodegActivityLink.isSessionToken(sessionId), CodegActivityLink.isSessionToken(turnId) else {
            return
        }
        activity.handle(
            "activity.update",
            id: UUID().uuidString,
            payload: [
                "serverId": server.id.uuidString,
                "sessionId": sessionId,
                "turnId": turnId,
                "state": state,
                "updatedAt": NSNumber(value: Int(Date().timeIntervalSince1970 * 1000)),
            ]
        )
    }

    private func readable(_ error: Error) -> String {
        if let api = error as? CodegAPIError { return api.message }
        let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "请求失败" : text
    }
}

/// Holds the open handler assigned after `ActivityCoordinator` is constructed.
/// The coordinator's emit closure captures this box, not `AppModel`.
private final class ActivityOpenRelay {
    var open: ((String, [String: Any]) -> Void)?
}
