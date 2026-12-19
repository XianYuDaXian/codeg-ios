import Combine
import Foundation

/// One agent conversation: history, live stream, and pending cards.
///
/// The socket stays attached for the lifetime of the screen. `start()` is
/// safe to call again after a failure (the chat retry button).
@MainActor
final class ChatSession: ObservableObject {
    enum Phase: Equatable {
        case idle, connecting, connected, failed(String), closed
    }

    let agentType: String
    private(set) var conversationId: Int?
    private(set) var folderId: Int?
    private(set) var title: String?

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var turns: [MessageTurn] = []
    @Published private(set) var liveBlocks: [LiveBlock] = []
    @Published private(set) var pendingPermission: PendingPermission?
    @Published private(set) var pendingQuestion: PendingQuestion?
    @Published private(set) var pendingPlanApproval: PendingPlanApproval?
    @Published private(set) var pendingUserText: String?
    @Published private(set) var isPrompting: Bool = false
    @Published private(set) var errorMessage: String?

    var onConversationChanged: (() -> Void)?
    var onActivity: ((_ sessionId: String, _ turnId: String, _ state: String) -> Void)?

    private let client: CodegClient
    /// Retained so a later credential refresh can tell sessions apart.
    private let serverId: UUID
    private var workingDir: String?
    private var resumeSessionId: String?
    private var agentSessionId: String?
    private var connectionIdValue: String?
    private var socket: CodegEventSocket?
    private var subscriptionId = UUID().uuidString
    private var lastAppliedSeq = 0
    private var hasOpened = false
    private var connecting = false
    /// Set by `stop()` so a late socket callback cannot revive a dismissed chat.
    private var stopped = false
    private var optimisticUserText: String?

    var isConnected: Bool {
        if case .connected = phase { return true }
        return false
    }

    var connectionId: String? { connectionIdValue }

    init(
        client: CodegClient,
        serverId: UUID,
        agentType: String,
        conversation: DbConversationSummary?,
        folder: FolderDetail?
    ) {
        self.client = client
        self.serverId = serverId
        self.agentType = agentType
        workingDir = Self.workingDirectory(folder?.path)
        resumeSessionId = conversation?.externalId
        agentSessionId = conversation?.externalId
        conversationId = conversation?.id
        folderId = conversation?.folderId
        title = conversation?.title
    }

    func start() async {
        stopped = false
        if conversationId != nil {
            await loadHistory()
        }
        if connectionIdValue != nil {
            resumeSocket()
            return
        }
        await connect()
    }

    func loadHistory() async {
        guard !stopped, let id = conversationId else { return }
        do {
            let detail = try await client.getFolderConversation(conversationId: id, tailTurns: 80)
            guard !stopped, conversationId == id else { return }
            turns = detail.turns
            if title == nil { title = detail.summary.title }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = readable(error)
        }
    }

    func send(text: String, attachments: [PromptAttachment]) async {
        do {
            if connectionIdValue == nil || conversationId == nil {
                if conversationId == nil {
                    let created = try await client.createChatConversation(agentType: agentType)
                    conversationId = created.conversationId
                    folderId = created.folderId
                    workingDir = Self.workingDirectory(created.folder.path)
                    if title == nil { title = created.folder.name }
                    onConversationChanged?()
                }
                await connectIfNeeded()
            }
            guard let cid = connectionIdValue else {
                if errorMessage == nil { errorMessage = "尚未连接到代理" }
                return
            }
            let blocks = PromptBlocks.blocks(text: text, attachments: attachments)
            if blocks.isEmpty { return }
            let shown = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let optimistic = shown.isEmpty ? "[附件]" : shown
            pendingUserText = optimistic
            optimisticUserText = optimistic
            isPrompting = true
            errorMessage = nil
            emitActivity(state: "running", turnId: nil)
            try await client.prompt(
                connectionId: cid,
                blocks: blocks,
                folderId: folderId,
                conversationId: conversationId,
                clientMessageId: UUID().uuidString
            )
        } catch is CancellationError {
            return
        } catch {
            isPrompting = false
            pendingUserText = nil
            optimisticUserText = nil
            errorMessage = readable(error)
        }
    }

    func cancel() async {
        guard let cid = connectionIdValue else { return }
        try? await client.cancel(connectionId: cid)
    }

    func respondPermission(optionId: String) async {
        guard let pending = pendingPermission, let cid = connectionIdValue else { return }
        do {
            try await client.respondPermission(
                connectionId: cid,
                requestId: pending.requestId,
                optionId: optionId
            )
            if pendingPermission?.requestId == pending.requestId {
                pendingPermission = nil
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = readable(error)
        }
    }

    func answerQuestion(answers: [(questionId: String, labels: [String])], declined: Bool) async {
        guard let pending = pendingQuestion, let cid = connectionIdValue else { return }
        do {
            try await client.answerQuestion(
                connectionId: cid,
                questionId: pending.questionId,
                answers: answers,
                declined: declined
            )
            if pendingQuestion?.questionId == pending.questionId {
                pendingQuestion = nil
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = readable(error)
        }
    }

    func answerPlanApproval(decision: String, feedback: String?) async {
        guard let pending = pendingPlanApproval, let cid = connectionIdValue else { return }
        do {
            try await client.answerPlanApproval(
                connectionId: cid,
                approvalId: pending.approvalId,
                decision: decision,
                feedback: feedback
            )
            if pendingPlanApproval?.approvalId == pending.approvalId {
                pendingPlanApproval = nil
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = readable(error)
        }
    }

    func stop() {
        stopped = true
        if let socket {
            socket.detach(subscriptionId: subscriptionId)
            socket.disconnect()
        }
        socket = nil
        phase = .idle
    }

    // MARK: - Connect

    private func connectIfNeeded() async {
        if connectionIdValue != nil {
            if socket == nil { openSocket() }
            return
        }
        await connect()
    }

    private func connect() async {
        if connectionIdValue != nil {
            resumeSocket()
            return
        }
        if connecting {
            while connecting {
                await Task.yield()
            }
            if connectionIdValue != nil { resumeSocket() }
            return
        }
        connecting = true
        defer { connecting = false }
        phase = .connecting
        errorMessage = nil
        do {
            let cid = try await client.connect(
                agentType: agentType,
                workingDir: workingDir,
                sessionId: resumeSessionId
            )
            connectionIdValue = cid
            openSocket()
        } catch is CancellationError {
            return
        } catch {
            let message = readable(error)
            phase = .failed(message)
            errorMessage = message
        }
    }

    /// Retry path: the agent connection already exists, so only re-attach the socket.
    private func resumeSocket() {
        if socket == nil {
            phase = .connecting
            openSocket()
            return
        }
        switch socket?.state {
        case .open:
            attach(sinceSeq: hasOpened ? lastAppliedSeq : nil)
            phase = .connected
            errorMessage = nil
        case .connecting:
            phase = .connecting
        default:
            phase = .connecting
            socket?.connect()
        }
    }

    private func openSocket() {
        if socket != nil { return }
        let created = CodegEventSocket(baseURL: client.baseURL, token: client.token)
        created.onState = { [weak self] state in
            self?.socketStateChanged(state)
        }
        created.onFrame = { [weak self] frame in
            self?.handleFrame(frame)
        }
        socket = created
        created.connect()
    }

    private func socketStateChanged(_ state: CodegEventSocket.State) {
        guard !stopped else { return }
        switch state {
        case .open:
            let since: Int? = hasOpened ? lastAppliedSeq : nil
            hasOpened = true
            attach(sinceSeq: since)
            phase = .connected
            errorMessage = nil
        case .connecting, .idle, .closed:
            break
        }
    }

    private func attach(sinceSeq: Int?) {
        guard let cid = connectionIdValue else { return }
        socket?.attach(subscriptionId: subscriptionId, connectionId: cid, sinceSeq: sinceSeq)
    }

    // MARK: - Frames

    private func handleFrame(_ frame: [String: Any]) {
        guard !stopped, let type = frame["type"] as? String else { return }
        switch type {
        case "snapshot":
            applySnapshot(frame)
        case "replay":
            applyReplay(frame)
        case "event":
            if let envelope = dictionary(frame["envelope"]) {
                apply(envelope)
            }
        case "detached":
            handleDetached(frame["reason"] as? String)
        default:
            break
        }
    }

    private func applySnapshot(_ frame: [String: Any]) {
        guard let raw = dictionary(frame["snapshot"]) else { return }
        let seq = intValue(frame["event_seq"]) ?? 0
        let snapshot = CodegSnapshotParser.parse(raw, eventSeq: seq)
        lastAppliedSeq = snapshot.eventSeq
        liveBlocks = snapshot.liveBlocks
        pendingPermission = snapshot.pendingPermission
        pendingQuestion = snapshot.pendingQuestion
        pendingPlanApproval = snapshot.pendingPlanApproval
        pendingUserText = joinedUserText(snapshot.pendingUserMessage)
        isPrompting = !snapshot.liveBlocks.isEmpty || snapshot.status == "prompting"
        if conversationId == nil { conversationId = snapshot.conversationId }
        if folderId == nil { folderId = snapshot.folderId }
        if isPrompting {
            emitActivity(state: "running", turnId: nil)
        }
    }

    private func applyReplay(_ frame: [String: Any]) {
        let events = arrayOfDictionaries(frame["events"])
        for envelope in events {
            apply(envelope)
        }
        if let high = intValue(frame["high_water_seq"]), high > lastAppliedSeq {
            lastAppliedSeq = high
        }
    }

    private func handleDetached(_ reason: String?) {
        switch reason {
        case "connection_gone":
            phase = .closed
            errorMessage = "连接已断开"
            isPrompting = false
        case "lagged", "server_shutdown":
            if socket?.state == .open {
                attach(sinceSeq: lastAppliedSeq)
            }
        default:
            if socket?.state == .open {
                attach(sinceSeq: lastAppliedSeq)
            }
        }
    }

    private func apply(_ envelope: [String: Any]) {
        if let seq = intValue(envelope["seq"]) {
            if seq <= lastAppliedSeq { return }
            lastAppliedSeq = seq
        }
        switch AcpEvent.parse(envelope) {
        case .contentDelta(let text, let parent):
            guard parent == nil else { return }
            appendText(text, thinking: false)
            isPrompting = true
            emitActivity(state: "running", turnId: nil)
        case .thinking(let text, let parent):
            guard parent == nil else { return }
            appendText(text, thinking: true)
            isPrompting = true
            emitActivity(state: "running", turnId: nil)
        case .toolCall(let info):
            upsertTool(info)
            isPrompting = true
        case .toolCallUpdate(let toolCallId, let title, let status, let content, let rawInput, let rawOutput, let append):
            updateTool(
                id: toolCallId,
                title: title,
                status: status,
                content: content,
                rawInput: rawInput,
                rawOutput: rawOutput,
                append: append
            )
        case .permissionRequest(let pending):
            pendingPermission = pending
            emitActivity(state: "waiting", turnId: pending.requestId)
        case .permissionResolved(let requestId):
            if pendingPermission?.requestId == requestId { pendingPermission = nil }
            emitActivity(state: "running", turnId: nil)
        case .questionRequest(let pending):
            pendingQuestion = pending
            emitActivity(state: "waiting", turnId: pending.questionId)
        case .questionResolved(let questionId):
            if pendingQuestion?.questionId == questionId { pendingQuestion = nil }
            emitActivity(state: "running", turnId: nil)
        case .planApprovalRequest(let pending):
            pendingPlanApproval = pending
            emitActivity(state: "waiting", turnId: pending.approvalId)
        case .planApprovalResolved(let approvalId):
            if pendingPlanApproval?.approvalId == approvalId { pendingPlanApproval = nil }
            emitActivity(state: "running", turnId: nil)
        case .turnComplete(_, let stopReason):
            isPrompting = false
            liveBlocks = []
            pendingPermission = nil
            pendingQuestion = nil
            pendingPlanApproval = nil
            pendingUserText = nil
            optimisticUserText = nil
            let state: String
            if stopReason == "cancelled" {
                state = "cancelled"
            } else if stopReason == "end_turn" {
                state = "completed"
            } else {
                state = "failed"
            }
            emitActivity(state: state, turnId: nil)
            Task { [weak self] in
                await self?.loadHistory()
                self?.onConversationChanged?()
            }
        case .sessionStarted(let sessionId):
            agentSessionId = sessionId
            resumeSessionId = sessionId
        case .conversationLinked(let linkedId, let linkedFolder):
            var changed = false
            if conversationId == nil {
                conversationId = linkedId
                changed = true
            }
            if folderId == nil, let linkedFolder {
                folderId = linkedFolder
                changed = true
            }
            if changed { onConversationChanged?() }
        case .userMessage(let message):
            let text = joinedUserText(message)
            if let text, text != optimisticUserText {
                pendingUserText = text
            }
        case .error(let message, let code):
            errorMessage = message
            if code != nil {
                emitActivity(state: "failed", turnId: nil)
            }
        case .statusChanged(let status):
            if status == "prompting" {
                isPrompting = true
                emitActivity(state: "running", turnId: nil)
            } else if status == "error" {
                emitActivity(state: "failed", turnId: nil)
            }
        case .planUpdate(let entries):
            replacePlan(entries)
        case .unknown:
            break
        }
    }

    // MARK: - Live blocks

    private func appendText(_ text: String, thinking: Bool) {
        if let index = liveBlocks.indices.last {
            switch liveBlocks[index].kind {
            case .text(let existing) where !thinking:
                liveBlocks[index].kind = .text(existing + text)
                return
            case .thinking(let existing) where thinking:
                liveBlocks[index].kind = .thinking(existing + text)
                return
            default:
                break
            }
        }
        let prefix = thinking ? "thinking" : "text"
        let kind: LiveBlock.Kind = thinking ? .thinking(text) : .text(text)
        liveBlocks.append(LiveBlock(id: "\(prefix)-\(UUID().uuidString)", kind: kind))
    }

    private func upsertTool(_ info: ToolCallInfo) {
        if let index = liveBlocks.firstIndex(where: { block in
            if case .toolCall(let current) = block.kind { return current.id == info.id }
            return false
        }) {
            liveBlocks[index].kind = .toolCall(info)
            return
        }
        liveBlocks.append(LiveBlock(id: info.id, kind: .toolCall(info)))
    }

    private func updateTool(
        id: String,
        title: String?,
        status: String?,
        content: String?,
        rawInput: String?,
        rawOutput: String?,
        append: Bool
    ) {
        guard let index = liveBlocks.firstIndex(where: { block in
            if case .toolCall(let current) = block.kind { return current.id == id }
            return false
        }) else { return }
        guard case .toolCall(var info) = liveBlocks[index].kind else { return }
        if let title { info.title = title }
        if let status { info.status = status }
        if let content { info.content = content }
        if let rawInput { info.rawInput = rawInput }
        if let rawOutput {
            if append {
                info.rawOutput = (info.rawOutput ?? "") + rawOutput
            } else {
                info.rawOutput = rawOutput
            }
        }
        if let status { info.isError = status == "failed" }
        liveBlocks[index].kind = .toolCall(info)
    }

    private func replacePlan(_ entries: [PlanEntry]) {
        if let index = liveBlocks.lastIndex(where: { block in
            if case .plan = block.kind { return true }
            return false
        }) {
            liveBlocks[index].kind = .plan(entries)
            return
        }
        liveBlocks.append(LiveBlock(id: "plan-\(UUID().uuidString)", kind: .plan(entries)))
    }

    private func joinedUserText(_ message: PendingUserMessage?) -> String? {
        guard let message else { return nil }
        var parts: [String] = []
        for block in message.blocks {
            if case .text(let text) = block, !text.isEmpty {
                parts.append(text)
            }
        }
        let joined = parts.joined(separator: "\n")
        return joined.isEmpty ? nil : joined
    }

    private func emitActivity(state: String, turnId: String?) {
        let session = agentSessionId ?? conversationId.map(String.init) ?? "0"
        let turn = turnId ?? connectionIdValue ?? "turn"
        guard CodegActivityLink.isSessionToken(session), CodegActivityLink.isSessionToken(turn) else {
            return
        }
        onActivity?(session, turn, state)
    }

    private static func workingDirectory(_ path: String?) -> String? {
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private func readable(_ error: Error) -> String {
        if let api = error as? CodegAPIError { return api.message }
        let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "请求失败" : text
    }

    private func dictionary(_ value: Any?) -> [String: Any]? {
        if let dict = value as? [String: Any] { return dict }
        guard let dict = value as? NSDictionary else { return nil }
        var out: [String: Any] = [:]
        for (key, item) in dict {
            if let key = key as? String { out[key] = item }
        }
        return out
    }

    private func arrayOfDictionaries(_ value: Any?) -> [[String: Any]] {
        let items: [Any]
        if let list = value as? [Any] {
            items = list
        } else if let list = value as? NSArray {
            items = list.map { $0 }
        } else {
            return []
        }
        return items.compactMap { dictionary($0) }
    }

    private func intValue(_ value: Any?) -> Int? {
        if value is NSNull { return nil }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            return number.intValue
        }
        if let number = value as? Int { return number }
        return nil
    }
}
