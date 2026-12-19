import Combine
import UIKit
import WebKit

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

private enum SwitchOutcome {
    case switched, cancelled, waitingTrust
}

private struct Outbound {
    var type: String
    var id: String
    var payload: [String: Any]
}

@MainActor
final class CodegWebController: UIViewController, ObservableObject, WKNavigationDelegate, WKUIDelegate, UIGestureRecognizerDelegate {
    @Published private(set) var servers: [CodegServer] = []
    @Published private(set) var activeServerId: UUID?
    @Published private(set) var phase: ShellPhase = .idle
    @Published var banner: ShellBanner?
    @Published private(set) var needsTrust = false
    @Published private(set) var trustName = ""
    @Published private(set) var trustURL = ""
    @Published private(set) var isRecording = false
    @Published private(set) var isLoading = false

    var allowEdgeGestures = true
    private let store = ServerStore()
    private let proxy = BridgeProxy()
    private var nativeEmit: NativeEmit = { _, _, _ in }
    private var bootstrapped = false
    private var webView: WKWebView?
    private var webGeneration = 0
    private var pageReady = false
    private var pageUnavailable = false
    private var bridgeEnabled = false
    private var recoveries = 0
    private var queue: [Outbound] = []
    private var handoff: Outbound?
    private var context = ServerContext()
    private var audio: AudioCoordinator?
    private var files: FileCoordinator?
    private var activity: ActivityCoordinator?
    private var retiringFiles: FileCoordinator?
    private var parkedURL: URL?
    private var pendingTrustId: UUID?
    private var switchTail: Task<SwitchOutcome, Never>?
    private var recordingContinuation: CheckedContinuation<Bool, Never>?
    private var leftPan: UIScreenEdgePanGestureRecognizer?
    private var rightPan: UIScreenEdgePanGestureRecognizer?
    private let haptic = UIImpactFeedbackGenerator(style: .light)
    private var didCommitHaptic = false
    private var wasBackground = false

    init() {
        super.init(nibName: nil, bundle: nil)
        nativeEmit = { [weak self] type, id, payload in
            self?.syncRecording()
            self?.deliver(type, id, payload)
        }
        proxy.owner = self
    }

    required init?(coder: NSCoder) { fatalError("CodegWebController is created in code") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        installGestures()
        Task { self.bootstrap() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationController?.interactivePopGestureRecognizer?.isEnabled = false
        files?.presenter = self
    }

    func orderedServers() -> [CodegServer] { store.displayOrder() }
    func manualServers() -> [CodegServer] { store.manualOrder() }
    var activeServer: CodegServer? { activeServerId.flatMap { store.server($0) } }

    func select(_ id: UUID) {
        Task { _ = await self.switchTo(id, interactive: true, force: false) }
    }

    func retry() {
        guard let id = activeServerId, let server = store.server(id) else { return }
        banner = nil
        if webView == nil {
            Task { _ = await self.switchTo(id, interactive: false, force: true) }
            return
        }
        phase = .connecting
        isLoading = true
        load(server, retry: true)
    }

    func goBackServer() {
        guard let id = store.previousId else { return }
        select(id)
    }

    func acceptTrust() {
        guard let id = pendingTrustId else { return }
        store.update(id) { $0.trusted = true }
        needsTrust = false
        Task { _ = await self.switchTo(id, interactive: true, force: true) }
    }

    func declineTrust() {
        needsTrust = false
        pendingTrustId = nil
        handoff = nil
        banner = ShellBanner(message: "未信任该服务器，没有切换。", note: true)
    }

    func saveServer(_ draft: ServerDraft) -> String? {
        guard let base = normalizeBaseURL(draft.baseURL) else {
            return "地址无效。需要 http 或 https，不能带账号密码。"
        }
        guard let speech = normalizeSpeechURL(draft.speechURL) else {
            return "语音地址无效。可以留空，或填写 ws 或 wss。"
        }
        let trimmed = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? (URL(string: base)?.host ?? "服务器") : String(trimmed.prefix(40))
        if let id = draft.id, var existing = store.server(id) {
            let changed = existing.baseURL != base
            let speechChanged = existing.speechURL != speech
            existing.name = name
            existing.baseURL = base
            existing.speechURL = speech
            existing.pinned = draft.pinned
            if changed {
                if InboxStore.list().contains(where: { $0.serverId?.lowercased() == id.uuidString.lowercased() }) {
                    return "此服务器还有未导入的分享文件。请先处理收件箱，或新增服务器。"
                }
                existing.trusted = false
                existing.memory = .empty
                existing.latencyMs = nil
                store.deleteToken(id)
                clearSiteData(id)
            }
            store.upsert(existing)
            publish()
            Task { _ = await self.switchTo(id, interactive: true, force: changed || speechChanged || self.webView == nil) }
            return nil
        }
        let created = CodegServer(
            id: UUID(), name: name, baseURL: base, speechURL: speech, pinned: draft.pinned,
            sortIndex: 0, trusted: false, latencyMs: nil, lastUsedAt: nil, memory: .empty
        )
        store.upsert(created)
        publish()
        Task { _ = await self.switchTo(created.id, interactive: true, force: true) }
        return nil
    }

    func removeServer(_ id: UUID) {
        clearSiteData(id)
        FileCoordinator.deleteInbox(id)
        let removingActive = activeServerId == id
        let fallback = store.displayOrder().first { $0.id != id }?.id
        store.remove(id)
        publish()
        guard removingActive else { return }
        teardownWeb()
        retireModules()
        audio = nil
        files = nil
        activity = nil
        activeServerId = nil
        pageReady = false
        if let fallback {
            Task { _ = await self.switchTo(fallback, interactive: false, force: true) }
        } else {
            phase = .idle
            isLoading = false
            context = ServerContext()
        }
    }

    func applyManualOrder(_ ids: [UUID]) {
        for (index, id) in ids.enumerated() {
            store.update(id) { $0.sortIndex = index }
        }
        publish()
    }

    func probe(baseURL: String, tokenServerId: UUID?) async -> String {
        guard let base = normalizeBaseURL(baseURL) else { return "地址无效" }
        switch await ServerProbe.ping(base) {
        case .success(let ms):
            if let id = tokenServerId, originKey(store.server(id)?.baseURL ?? "") == originKey(base) {
                store.update(id) { $0.latencyMs = ms }
                publish()
            }
            return "可达，延迟 \(ms) ms"
        case .failure(let error):
            return "连不上。\(error.localizedDescription)。局域网 HTTP 可能被系统拦截。"
        }
    }

    func becameActive() {
        guard wasBackground else { return }
        wasBackground = false
        files?.activate()
        guard pageReady else { return }
        sendNow(Bridge.hello, UUID().uuidString, helloPayload(reason: "foreground"))
    }

    func enteredBackground() {
        wasBackground = true
        store.save()
    }

    func openExternal(_ url: URL) {
        guard bootstrapped else {
            parkedURL = url
            return
        }
        route(url)
    }

    func openSidebar() { postEdge("leading", "ended", 0, 0, 1, true, source: "accessibility") }
    func openAux() { postEdge("trailing", "ended", 0, 0, 1, true, source: "accessibility") }

    private func bootstrap() {
        guard !bootstrapped else { return }
        bootstrapped = true
        store.load()
        publish()
        if let message = store.lastError {
            banner = ShellBanner(message: message, note: true)
        }
        let parked = parkedURL
        parkedURL = nil
        if let id = store.activeId {
            Task {
                _ = await self.switchTo(id, interactive: false, force: true)
                if let parked { self.route(parked) }
            }
        } else if let parked {
            route(parked)
        }
        files?.activate()
    }

    private func route(_ url: URL) {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "codeg" || (ActivityCoordinator.parse(url) != nil && serverMatching(url) != nil) {
            guard !store.servers.isEmpty else {
                parkedURL = url
                banner = ShellBanner(message: "先添加服务器，才能打开这个链接。", note: true)
                return
            }
            openSession(stampServer(url))
            return
        }
        if url.isFileURL {
            guard files != nil else {
                parkedURL = url
                banner = ShellBanner(message: "先添加并信任一台服务器，再导入文件。", note: true)
                return
            }
            files?.open(url)
            return
        }
        if let match = serverMatching(url) {
            select(match.id)
            return
        }
        banner = ShellBanner(message: "这个链接不属于已配置的服务器。", note: true)
    }

    private func openSession(_ url: URL) {
        if let target = ActivityCoordinator.parse(url), let raw = target.serverId,
           let id = UUID(uuidString: raw), store.server(id) != nil {
            var payload: [String: Any] = ["serverId": raw, "sessionId": target.sessionId]
            if let workspaceId = target.workspaceId { payload["workspaceId"] = workspaceId }
            if let agent = target.agent { payload["agent"] = agent }
            Task { await self.handleOutboundSession(id: UUID().uuidString, payload: payload) }
            return
        }
        activity?.open(url)
    }

    private func stampServer(_ url: URL) -> URL {
        guard ActivityCoordinator.parse(url)?.serverId == nil,
              let match = serverMatching(url) ?? activeServer,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = parts.queryItems ?? []
        items.append(URLQueryItem(name: "serverId", value: match.id.uuidString))
        parts.queryItems = items
        return parts.url ?? url
    }

    private func serverMatching(_ url: URL) -> CodegServer? {
        let matches = store.servers.filter { originsMatch(url, $0.baseURL) }
        if let active = matches.first(where: { $0.id == activeServerId }) { return active }
        return matches.first
    }

    @discardableResult
    private func switchTo(_ id: UUID, interactive: Bool, force: Bool) async -> SwitchOutcome {
        let previous = switchTail
        let task = Task { @MainActor in
            _ = await previous?.value
            return await self.performSwitch(id, interactive: interactive, force: force)
        }
        switchTail = task
        return await task.value
    }

    private func performSwitch(_ id: UUID, interactive: Bool, force: Bool) async -> SwitchOutcome {
        guard let server = store.server(id) else { return .cancelled }
        if !server.trusted {
            pendingTrustId = id
            trustName = server.name
            trustURL = server.baseURL
            needsTrust = true
            return .waitingTrust
        }
        if !force, id == activeServerId, webView != nil, !pageUnavailable, !needsTrust {
            return .switched
        }
        if audio?.isCapturing == true {
            if pageUnavailable || !interactive {
                banner = ShellBanner(message: "页面不可用，已取消录音并强制切换。只能恢复最近保存的草稿。", note: true)
                audio?.handle(Bridge.speechCancel, id: UUID().uuidString, payload: modulePayload())
            } else {
                let proceed = await confirmCancelRecording()
                if !proceed {
                    banner = ShellBanner(message: "已取消切换，仍留在当前会话。", note: true)
                    return .cancelled
                }
                audio?.handle(Bridge.speechCancel, id: UUID().uuidString, payload: modulePayload())
            }
        }
        if audio != nil {
            audio?.handle(Bridge.ttsStop, id: UUID().uuidString, payload: modulePayload())
        }
        let draftNote = pageUnavailable
        commit(server, draftNote: draftNote)
        return .switched
    }

    private func commit(_ server: CodegServer, draftNote: Bool) {
        if let previous = activeServerId, previous != server.id {
            store.previousId = previous
        }
        store.activeId = server.id
        store.update(server.id) { $0.lastUsedAt = Date() }
        let fresh = store.server(server.id) ?? server
        activeServerId = fresh.id
        context = .make(fresh)
        pageReady = false
        pageUnavailable = false
        bridgeEnabled = true
        recoveries = 0
        queue = handoff.map { [$0] } ?? []
        handoff = nil
        phase = .connecting
        isLoading = true
        needsTrust = false
        if draftNote {
            banner = ShellBanner(message: "上一页不可用，只能恢复最近保存的草稿。", note: true)
        } else if banner?.retry == true && banner?.note != true {
            banner = nil
        }
        retireModules()
        rebuildModules()
        replaceWebView(fresh)
        load(fresh, retry: false)
        publish()
        haptic.impactOccurred()
    }

    private func rebuildModules() {
        let emit = nativeEmit
        let audio = AudioCoordinator(emit: emit)
        audio.bind(modulePayload())
        audio.onCredential = { [weak self] serverId, token in
            guard let uuid = UUID(uuidString: serverId) else { return }
            self?.store.setToken(token, for: uuid)
        }
        let files = FileCoordinator(emit: emit)
        files.presenter = self
        files.bind(modulePayload())
        files.onCredential = audio.onCredential
        files.onImportTarget = { [weak self] target, staged in
            Task { @MainActor in
                defer { if let file = staged.fileURL { try? FileManager.default.removeItem(at: file) } }
                guard let self, await self.switchTo(target, interactive: true, force: false) == .switched,
                      self.activeServerId == target else { return }
                self.files?.receiveStaged(staged)
            }
        }
        files.publishServers(store.summaries())
        let activity = ActivityCoordinator(emit: emit)
        self.audio = audio
        self.files = files
        self.activity = activity
        AudioBridge.current = audio
        syncRecording()
    }

    private func retireModules() {
        finishRecordingPrompt(false)
        audio?.reset()
        files?.reset()
        activity?.reset()
        retiringFiles = files
        syncRecording()
        Task { @MainActor [files] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if self.retiringFiles === files { self.retiringFiles = nil }
        }
    }

    private func replaceWebView(_ server: CodegServer) {
        teardownWeb()
        webGeneration += 1
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: server.id)
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let content = WKUserContentController()
        proxy.owner = self
        content.add(proxy, name: Bridge.handler)
        configuration.userContentController = content
        let web = WKWebView(frame: view.bounds, configuration: configuration)
        web.allowsBackForwardNavigationGestures = false
        web.navigationDelegate = self
        web.uiDelegate = self
        #if DEBUG
        web.isInspectable = true
        #endif
        web.allowsLinkPreview = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: view.topAnchor),
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
        webView = web
    }

    private func teardownWeb() {
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: Bridge.handler)
        webView?.removeFromSuperview()
        webView = nil
    }

    private func load(_ server: CodegServer, retry: Bool) {
        guard let url = URL(string: server.baseURL) else {
            phase = .failed
            isLoading = false
            pageUnavailable = true
            banner = ShellBanner(message: "「\(server.name)」的地址无效。", retry: false, edit: true, back: store.previousId != nil)
            return
        }
        var request = URLRequest(url: url)
        if retry { request.cachePolicy = .reloadIgnoringLocalCacheData }
        webView?.load(request)
    }

    private func clearSiteData(_ id: UUID) {
        WKWebsiteDataStore(forIdentifier: id).removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        ) { }
    }

    private func publish() {
        servers = store.servers
        activeServerId = store.activeId
        files?.publishServers(store.summaries())
    }

    private func modulePayload() -> [String: Any] {
        [
            "serverId": context.serverId,
            "baseURL": context.baseURL,
            "speechURL": context.speechURL,
        ]
    }

    private func helloPayload(reason: String) -> [String: Any] {
        let memory = activeServer?.memory ?? .empty
        var payload: [String: Any] = [
            "version": Bridge.version,
            "shell": "ios",
            "capabilities": Bridge.types,
            "serverId": context.serverId,
            "serverName": context.name,
            "baseURL": context.baseURL,
            "speechURL": context.speechURL,
            "reason": reason,
        ]
        if let sessionId = memory.sessionId { payload["sessionId"] = sessionId }
        if let workspaceId = memory.workspaceId { payload["workspaceId"] = workspaceId }
        if let draft = memory.draft { payload["draft"] = draft }
        return payload
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        guard message.name == Bridge.handler, message.webView === webView else { return }
        let body = bodyObject(message.body)
        let type = bridgeString(body["type"]) ?? ""
        let id = bridgeString(body["id"]) ?? UUID().uuidString
        let payload = bridgeObject(body["payload"])
        guard message.frameInfo.isMainFrame, bridgeEnabled,
              let page = message.frameInfo.request.url, originsMatch(page, context.baseURL) else {
            sendNow(Bridge.error, id, ["code": "forbidden", "message": "仅受信任站点的主框架可以调用原生桥", "requestType": type])
            return
        }
        guard !type.isEmpty else { return }
        dispatch(type, id: id, payload: payload)
    }

    private func bodyObject(_ body: Any) -> [String: Any] {
        if let text = body as? String, let data = text.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) {
            return bridgeObject(object)
        }
        return bridgeObject(body)
    }

    private func dispatch(_ type: String, id: String, payload: [String: Any]) {
        absorb(type, payload)
        if type == Bridge.sessionOpen {
            Task { await self.handleOutboundSession(id: id, payload: payload) }
            return
        }
        var enriched = payload
        enriched["serverId"] = context.serverId
        enriched["baseURL"] = context.baseURL
        enriched["speechURL"] = context.speechURL
        switch type {
        case Bridge.hello:
            handleHello(id: id)
        case Bridge.menuShow:
            presentMenu(id: id, payload: enriched)
        case Bridge.shareText:
            presentShare(id: id, payload: enriched)
        case Bridge.sidebarOpen, Bridge.auxOpen, Bridge.menuResult, Bridge.error:
            break
        case _ where type.hasPrefix("speech.") || type.hasPrefix("tts."):
            audio?.bind(enriched)
            audio?.handle(type, id: id, payload: enriched)
            syncRecording()
        case _ where type.hasPrefix("files."):
            files?.handle(type, id: id, payload: enriched)
        case Bridge.activityUpdate, "activity.configure", "activity.sync", "activity.suspend":
            activity?.handle(type, id: id, payload: enriched)
        default:
            sendNow(Bridge.error, id, ["code": "unknown_type", "message": type, "requestType": type])
        }
    }

    private func handleHello(id: String) {
        pageReady = true
        pageUnavailable = false
        recoveries = 0
        phase = .online
        isLoading = false
        bridgeEnabled = true
        if banner?.retry == true { banner = nil }
        sendNow(Bridge.hello, id, helloPayload(reason: "hello"))
        flush()
        files?.activate()
    }

    private func absorb(_ type: String, _ payload: [String: Any]) {
        if type == Bridge.sessionOpen {
            let requested = bridgeString(payload["serverId"])
            if let requested, requested != context.serverId { return }
        }
        guard payload["sessionId"] != nil || payload["workspaceId"] != nil || payload["folderId"] != nil || payload["draft"] != nil,
              let id = UUID(uuidString: context.serverId) else { return }
        store.update(id) { server in
            if let sessionId = bridgeString(payload["sessionId"]) { server.memory.sessionId = sessionId }
            if let workspaceId = bridgeString(payload["workspaceId"]) ?? bridgeString(payload["folderId"]) {
                server.memory.workspaceId = workspaceId
            }
            if payload.keys.contains("draft") { server.memory.draft = bridgeString(payload["draft"]) }
        }
    }

    private func handleOutboundSession(id: String, payload: [String: Any]) async {
        guard let sessionId = bridgeString(payload["sessionId"]) else {
            enqueueOrSend(Bridge.error, id, ["code": "bad_session", "message": "缺少会话", "requestType": Bridge.sessionOpen])
            return
        }
        var payload = payload
        payload["sessionId"] = sessionId
        let requested = bridgeString(payload["serverId"])
        let targetId: UUID?
        if let requested {
            guard let uuid = UUID(uuidString: requested), store.server(uuid) != nil else {
                enqueueOrSend(Bridge.error, id, ["code": "unknown_server", "message": "链接指向未配置的服务器", "requestType": Bridge.sessionOpen])
                return
            }
            targetId = uuid
        } else if let current = UUID(uuidString: context.serverId), store.server(current) != nil {
            targetId = current
        } else {
            parkedURL = nil
            banner = ShellBanner(message: "还没有可打开会话的服务器。", note: true)
            return
        }
        guard let targetId else { return }
        payload["serverId"] = targetId.uuidString
        if let workspaceId = bridgeString(payload["workspaceId"]) {
            store.update(targetId) { server in
                server.memory.sessionId = sessionId
                server.memory.workspaceId = workspaceId
            }
        } else {
            store.update(targetId) { $0.memory.sessionId = sessionId }
        }
        let event = Outbound(type: Bridge.sessionOpen, id: id, payload: payload)
        if targetId.uuidString != context.serverId || pageUnavailable || webView == nil {
            handoff = event
            let outcome = await switchTo(targetId, interactive: true, force: pageUnavailable || webView == nil)
            if outcome == .cancelled, handoff?.id == id { handoff = nil }
            return
        }
        enqueueOrSend(Bridge.sessionOpen, id, payload)
    }

    private func deliver(_ type: String, _ id: String, _ payload: [String: Any]) {
        if type == Bridge.sessionOpen {
            Task { await self.handleOutboundSession(id: id, payload: payload) }
            return
        }
        enqueueOrSend(type, id, payload)
    }

    private func enqueueOrSend(_ type: String, _ id: String, _ payload: [String: Any]) {
        if !pageReady || webView == nil {
            queue.append(Outbound(type: type, id: id, payload: payload))
            return
        }
        sendNow(type, id, payload)
    }

    private func flush() {
        let pending = queue
        queue.removeAll()
        for item in pending {
            sendNow(item.type, item.id, item.payload)
        }
    }

    private func sendNow(_ type: String, _ id: String, _ payload: [String: Any]) {
        guard let webView, pageReady || type == Bridge.error else {
            queue.append(Outbound(type: type, id: id, payload: payload))
            return
        }
        guard bridgeEnabled || type == Bridge.hello || type == Bridge.error else { return }
        var payload = payload
        if bridgeString(payload["serverId"]) == nil { payload["serverId"] = context.serverId }
        payload["baseURL"] = context.baseURL
        payload["speechURL"] = context.speechURL
        payload.removeValue(forKey: "token")
        guard let script = dispatchScript(type: type, id: id, payload: payload) else { return }
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    private func syncRecording() {
        isRecording = audio?.isCapturing ?? false
    }

    private func installGestures() {
        let left = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdge(_:)))
        left.edges = .left
        left.delegate = self
        let right = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdge(_:)))
        right.edges = .right
        right.delegate = self
        view.addGestureRecognizer(left)
        view.addGestureRecognizer(right)
        leftPan = left
        rightPan = right
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        allowEdgeGestures && !needsTrust && presentedViewController == nil && webView != nil
    }

    @objc private func handleEdge(_ gesture: UIScreenEdgePanGestureRecognizer) {
        guard pageReady, bridgeEnabled else { return }
        let trailing = rightPan.map { gesture == $0 } ?? false
        let edge = trailing ? "trailing" : "leading"
        let translation = gesture.translation(in: view).x
        let velocity = gesture.velocity(in: view).x
        let signed = trailing ? -translation : translation
        let speed = trailing ? -velocity : velocity
        let span = min(320, max(view.bounds.width, 1) * 0.45)
        let progress = min(1, max(0, signed / span))
        switch gesture.state {
        case .began:
            didCommitHaptic = false
            haptic.prepare()
            postEdge(edge, "began", translation, speed, progress, false, source: "edge")
        case .changed:
            postEdge(edge, "changed", translation, speed, progress, false, source: "edge")
        case .ended:
            let commit = progress > 0.35 || speed > 700
            if commit, !didCommitHaptic {
                haptic.impactOccurred()
                didCommitHaptic = true
            }
            postEdge(edge, "ended", translation, speed, progress, commit, source: "edge")
        case .cancelled, .failed:
            postEdge(edge, "cancelled", translation, speed, progress, false, source: "edge")
        default:
            break
        }
    }

    private func postEdge(_ edge: String, _ phase: String, _ translation: CGFloat, _ velocity: CGFloat, _ progress: CGFloat, _ commit: Bool, source: String) {
        deliver(edge == "leading" ? Bridge.sidebarOpen : Bridge.auxOpen, UUID().uuidString, [
            "phase": phase,
            "edge": edge,
            "translation": Double(translation),
            "velocity": Double(velocity),
            "progress": Double(progress),
            "commit": commit,
            "source": source,
        ])
    }

    private func presentMenu(id: String, payload: [String: Any]) {
        guard let presenter = topPresenter() else {
            sendNow(Bridge.error, id, ["code": "no_presenter", "message": "菜单没有界面", "requestType": Bridge.menuShow])
            return
        }
        let sheet = UIAlertController(
            title: bridgeString(payload["title"]),
            message: bridgeString(payload["message"]),
            preferredStyle: .actionSheet
        )
        var hasCancel = false
        for item in menuItems(payload["actions"]) {
            if item.role == "cancel" { hasCancel = true }
            let style: UIAlertAction.Style = item.role == "destructive" ? .destructive : item.role == "cancel" ? .cancel : .default
            let action = UIAlertAction(title: item.title, style: style) { _ in
                var result: [String: Any] = ["cancelled": item.role == "cancel"]
                if item.role != "cancel" { result["actionId"] = item.id }
                self.deliver(Bridge.menuResult, id, result)
            }
            action.isEnabled = !item.disabled
            sheet.addAction(action)
        }
        if !hasCancel {
            sheet.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
                self.deliver(Bridge.menuResult, id, ["cancelled": true])
            })
        }
        anchor(sheet, to: presenter)
        presenter.present(sheet, animated: true)
    }

    private func menuItems(_ raw: Any?) -> [(id: String, title: String, role: String, disabled: Bool)] {
        let rows = raw as? [Any] ?? []
        return rows.compactMap { row in
            let item = bridgeObject(row)
            guard let id = bridgeString(item["id"]), let title = bridgeString(item["title"]) else { return nil }
            return (id, title, bridgeString(item["role"]) ?? "default", bridgeBool(item["disabled"]))
        }
    }

    private func presentShare(id: String, payload: [String: Any]) {
        guard let text = bridgeString(payload["text"]) else {
            sendNow(Bridge.error, id, ["code": "bad_share", "message": "没有可分享的文本", "requestType": Bridge.shareText])
            return
        }
        guard let presenter = topPresenter() else {
            sendNow(Bridge.error, id, ["code": "no_presenter", "message": "分享没有界面", "requestType": Bridge.shareText])
            return
        }
        let activity = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        activity.completionWithItemsHandler = { [weak self] _, completed, _, error in
            Task { @MainActor in
                var result: [String: Any] = ["completed": completed, "ok": error == nil]
                if error != nil { result["message"] = "分享没有完成" }
                self?.deliver(Bridge.shareText, id, result)
            }
        }
        anchor(activity, to: presenter)
        presenter.present(activity, animated: true)
    }

    private func confirmCancelRecording() async -> Bool {
        guard let presenter = topPresenter() else { return false }
        return await withCheckedContinuation { continuation in
            self.recordingContinuation = continuation
            let alert = UIAlertController(
                title: "正在录音",
                message: "完成并留在这台服务器，或取消录音后再切换。取消后的转写不会进入新会话。",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "留在这里", style: .cancel) { _ in
                self.finishRecordingPrompt(false)
            })
            alert.addAction(UIAlertAction(title: "取消并切换", style: .destructive) { _ in
                self.finishRecordingPrompt(true)
            })
            presenter.present(alert, animated: true)
        }
    }

    private func finishRecordingPrompt(_ proceed: Bool) {
        guard let continuation = recordingContinuation else { return }
        recordingContinuation = nil
        continuation.resume(returning: proceed)
    }

    private func topPresenter() -> UIViewController? {
        var top: UIViewController = self
        while let next = top.presentedViewController { top = next }
        return top.view.window == nil ? self : top
    }

    private func anchor(_ controller: UIViewController, to presenter: UIViewController) {
        controller.popoverPresentationController?.sourceView = presenter.view
        let bounds = presenter.view.bounds
        controller.popoverPresentationController?.sourceRect = CGRect(x: bounds.midX, y: bounds.maxY - 1, width: 1, height: 1)
        controller.popoverPresentationController?.permittedArrowDirections = []
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        phase = .connecting
        isLoading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        let onSite = webView.url.map { originsMatch($0, context.baseURL) } ?? false
        bridgeEnabled = onSite
        phase = .online
        isLoading = false
        if !onSite {
            pageReady = false
            banner = ShellBanner(message: "已离开受信任站点，原生桥已关闭。", retry: true, edit: true, back: store.previousId != nil)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        noteLoadFailure(webView, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        noteLoadFailure(webView, error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        pageReady = false
        pageUnavailable = true
        phase = .recovering
        banner = ShellBanner(message: "页面进程已退出，将恢复最近保存的草稿和会话。", retry: true, edit: true, back: store.previousId != nil)
        guard recoveries < 2, let server = activeServer else {
            phase = .failed
            return
        }
        recoveries += 1
        let generation = webGeneration
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard generation == self.webGeneration else { return }
            self.load(server, retry: true)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard webView === self.webView else {
            decisionHandler(.cancel)
            return
        }
        let scheme = navigationAction.request.url?.scheme?.lowercased() ?? ""
        if navigationAction.targetFrame?.isMainFrame == true,
           let url = navigationAction.request.url, (scheme == "http" || scheme == "https"),
           !originsMatch(url, context.baseURL) || url.path.hasPrefix("/api/") {
            decisionHandler(.cancel)
            if navigationAction.navigationType == .linkActivated { UIApplication.shared.open(url) }
            return
        }
        if scheme == "javascript" {
            decisionHandler(.cancel)
            return
        }
        if scheme == "codeg", let url = navigationAction.request.url {
            decisionHandler(.cancel)
            openSession(stampServer(url))
            return
        }
        if scheme == "file" || scheme == "data" || scheme == "blob" {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let url = navigationAction.request.url else { return nil }
        if originsMatch(url, context.baseURL) {
            webView.load(navigationAction.request)
        } else if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" || scheme == "mailto" || scheme == "tel" {
            UIApplication.shared.open(url)
        }
        return nil
    }

    private func noteLoadFailure(_ webView: WKWebView, _ error: Error) {
        guard webView === self.webView else { return }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        pageReady = false
        pageUnavailable = true
        phase = .failed
        isLoading = false
        banner = ShellBanner(
            message: "连不上「\(context.name)」。可以重试、编辑，或回到上一台。",
            retry: true,
            edit: true,
            back: store.previousId != nil
        )
    }
}

private final class BridgeProxy: NSObject, WKScriptMessageHandler {
    weak var owner: CodegWebController?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.receive(message)
    }
}
