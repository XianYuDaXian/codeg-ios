import Combine
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Expressive Personal Agent Face Avatar (Matches Web/Desktop)

struct PersonalAgentAvatarView: View {
    @Environment(\.codegPalette) private var palette
    let avatar: PABotAvatar
    let name: String
    let isPrimary: Bool
    var size: CGFloat = 34
    var isWorking: Bool = false

    private var accentTint: Color {
        switch (avatar.color ?? "").lowercased() {
        case "amber", "orange", "gold": return Color(red: 0.96, green: 0.65, blue: 0.24)
        case "emerald", "green", "mint": return Color(red: 0.26, green: 0.78, blue: 0.56)
        case "sky", "blue", "cyan": return Color(red: 0.30, green: 0.62, blue: 0.98)
        case "violet", "purple", "indigo": return Color(red: 0.64, green: 0.48, blue: 0.96)
        case "rose", "pink", "red": return Color(red: 0.94, green: 0.42, blue: 0.52)
        default: return Color(white: 0.90)
        }
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [accentTint.opacity(0.95), accentTint.opacity(0.72)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: size, height: size)

                if avatar.kind == "emoji", let emoji = avatar.emoji, !emoji.isEmpty {
                    Text(emoji)
                        .font(.system(size: size * 0.54))
                } else {
                    // Expressive dark face inside luminous rim (matching Web/Desktop Personal Agent emblem)
                    Circle()
                        .fill(Color(red: 0.08, green: 0.08, blue: 0.09))
                        .frame(width: size * 0.76, height: size * 0.76)

                    HStack(spacing: size * 0.14) {
                        Capsule()
                            .fill(.white)
                            .frame(width: max(2.2, size * 0.10), height: isWorking ? max(3, size * 0.14) : max(4.5, size * 0.22))
                        Capsule()
                            .fill(.white)
                            .frame(width: max(2.2, size * 0.10), height: isWorking ? max(3, size * 0.14) : max(4.5, size * 0.22))
                    }
                    .offset(y: -size * 0.03)
                }
            }
            .shadow(color: isWorking ? palette.accent.opacity(0.45) : .black.opacity(0.22), radius: isWorking ? 5 : 2, y: 1)

            if isPrimary {
                Image(systemName: "star.fill")
                    .font(.system(size: max(9, size * 0.34), weight: .bold))
                    .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.18))
                    .shadow(color: .black.opacity(0.65), radius: 1.5, y: 0.5)
                    .offset(x: size * 0.08, y: size * 0.08)
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Personal Agent Live Session State

@MainActor
final class PersonalAgentSession: ObservableObject {
    let botId: Int?
    private let client: CodegClient
    private let baseURL: String
    private let token: String

    @Published private(set) var snapshot: PersonalAgentSnapshot?
    @Published private(set) var rows: [PATimelineRow] = []
    @Published private(set) var dispatchesById: [Int: PADispatchInfo] = [:]
    @Published private(set) var hasOlder = false
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingOlder = false
    @Published private(set) var isSending = false
    @Published private(set) var liveReplyRowId: Int?
    @Published private(set) var liveReplyText: String = ""
    @Published private(set) var liveActivityText: String = ""
    @Published private(set) var errorMessage: String?

    var onBotsChanged: (() -> Void)?

    private var cursor: PATimelineCursor?
    private var socket: CodegEventSocket?
    private var keepaliveTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var stopped = false

    var resolvedBotId: Int? {
        botId ?? snapshot?.agent?.id
    }

    var displayName: String {
        snapshot?.agent?.displayName ?? "个人助手"
    }

    var isPrimary: Bool {
        botId == nil || snapshot?.agent?.kind == "primary"
    }

    var isTurnActive: Bool {
        snapshot?.status.turn != nil
    }

    var statusWord: String {
        snapshot?.status.statusWord ?? "空闲"
    }

    init(botId: Int?, client: CodegClient, baseURL: String, token: String) {
        self.botId = botId
        self.client = client
        self.baseURL = baseURL
        self.token = token
    }

    func start() async {
        stopped = false
        isLoading = rows.isEmpty
        errorMessage = nil
        await reloadAll()
        isLoading = false
        startSocket()
        startLoops()
    }

    func stop() {
        stopped = true
        keepaliveTask?.cancel()
        keepaliveTask = nil
        pollTask?.cancel()
        pollTask = nil
        socket?.disconnect()
        socket = nil
    }

    func reloadAll() async {
        do {
            async let snapReq = client.getPersonalAgent(botId: botId)
            async let pageReq = client.getPersonalAgentTimeline(botId: botId, beforeId: nil, limit: 50)
            let (snap, page) = try await (snapReq, pageReq)
            guard !stopped else { return }
            applySnapshot(snap)
            rows = page.rows.sorted { $0.id < $1.id }
            hasOlder = page.hasOlder
            updateCursor(from: rows)
            markLatestSeenIfNeeded()
            await refreshDispatchesForRows(force: true)
        } catch is CancellationError {
            return
        } catch {
            if !stopped {
                errorMessage = readable(error)
            }
        }
    }

    func refreshSnapshotOnly() async {
        do {
            let snap = try await client.getPersonalAgent(botId: botId)
            guard !stopped else { return }
            applySnapshot(snap)
        } catch {
            // Silent background refresh
        }
    }

    func syncTimelineChanges() async {
        do {
            let changes = try await client.getPersonalAgentTimelineChanges(botId: botId, after: cursor)
            guard !stopped else { return }
            if !changes.rows.isEmpty {
                mergeRows(changes.rows)
                markLatestSeenIfNeeded()
            }
            if let next = changes.next {
                cursor = next
            }
        } catch {
            // Ignore transient sync errors
        }
    }

    func loadOlder() async {
        guard !isLoadingOlder, hasOlder, let firstId = rows.first?.id else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        do {
            let page = try await client.getPersonalAgentTimeline(botId: botId, beforeId: firstId, limit: 40)
            guard !stopped else { return }
            mergeRows(page.rows)
            hasOlder = page.hasOlder
        } catch {
            errorMessage = readable(error)
        }
    }

    /// Instant send — ALWAYS allowed even while the assistant is replying!
    /// No interjection vs send mode: personal agent queues and processes every message naturally.
    func send(text: String, attachments: [PromptAttachment], replyTo: Int?) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let blocks = PromptBlocks.blocks(text: trimmed, attachments: attachments)
        guard !trimmed.isEmpty || !blocks.isEmpty else { return }
        isSending = true
        errorMessage = nil
        defer { isSending = false }
        do {
            let row = try await client.sendPersonalAgentMessage(
                botId: botId,
                text: trimmed,
                blocks: attachments.isEmpty ? nil : blocks,
                replyTo: replyTo
            )
            guard !stopped else { return }
            mergeRows([row])
            markLatestSeenIfNeeded()
            await refreshSnapshotOnly()
            onBotsChanged?()
        } catch {
            errorMessage = readable(error)
        }
    }

    func cancelReply() async {
        do {
            try await client.cancelPersonalAgent(botId: botId)
            await refreshSnapshotOnly()
            await syncTimelineChanges()
        } catch {
            errorMessage = readable(error)
        }
    }

    func stopAll() async {
        do {
            try await client.stopAllPersonalAgent(botId: botId)
            await refreshSnapshotOnly()
            await syncTimelineChanges()
        } catch {
            errorMessage = readable(error)
        }
    }

    func compact() async {
        do {
            try await client.compactPersonalAgent(botId: botId)
            await refreshSnapshotOnly()
            await syncTimelineChanges()
        } catch {
            errorMessage = readable(error)
        }
    }

    func startNewSession() async {
        do {
            try await client.newPersonalAgentSession(botId: botId)
            await reloadAll()
            onBotsChanged?()
        } catch {
            errorMessage = readable(error)
        }
    }

    func actNotice(noticeId: Int, action: String, text: String? = nil) async {
        do {
            let updated = try await client.actPersonalAgentNotice(
                botId: botId,
                noticeId: noticeId,
                action: action,
                text: text
            )
            guard !stopped else { return }
            mergeRows([updated])
        } catch {
            errorMessage = readable(error)
        }
    }

    func respondPermission(requestId: String, optionId: String) async {
        do {
            try await client.respondPersonalAgentPermission(
                botId: botId,
                requestId: requestId,
                optionId: optionId
            )
            await refreshSnapshotOnly()
            await syncTimelineChanges()
        } catch {
            errorMessage = readable(error)
        }
    }

    // MARK: - Real-Time Socket & Heartbeat

    private func startSocket() {
        socket?.disconnect()
        let sock = CodegEventSocket(baseURL: baseURL, token: token)
        sock.onFrame = { [weak self] frame in
            self?.handleSocketFrame(frame)
        }
        sock.connect()
        socket = sock
    }

    private func handleSocketFrame(_ frame: [String: Any]) {
        guard !stopped else { return }
        // WebSocket frames on /ws/events carry { event: "personal-agent://changed", payload: { ... } }
        let eventName = (frame["event"] as? String) ?? (frame["type"] as? String) ?? ""
        if eventName == "personal-agent://bots" {
            onBotsChanged?()
            return
        }
        guard eventName == "personal-agent://changed" else { return }
        let payload = (frame["payload"] as? [String: Any]) ?? frame
        if let eventBotId = payload["bot_id"] as? Int,
           let myId = resolvedBotId,
           eventBotId != myId {
            return
        }
        let kind = (payload["kind"] as? String) ?? ""
        switch kind {
        case "reply":
            if let rowId = payload["row_id"] as? Int {
                liveReplyRowId = rowId
            }
            if let textsArr = payload["texts"] as? [[String: Any]] {
                let parts: [(Int, String)] = textsArr.compactMap { item in
                    guard let txt = item["text"] as? String else { return nil }
                    let n = (item["n"] as? Int) ?? 0
                    return (n, txt)
                }
                let joined = parts.sorted { $0.0 < $1.0 }
                    .map(\.1)
                    .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    .joined(separator: "\n\n")
                if !joined.isEmpty {
                    liveReplyText = joined
                }
            } else if let text = payload["text"] as? String, !text.isEmpty {
                liveReplyText = text
            }
            if let cur = payload["current"] as? [String: Any] {
                if let lbl = cur["label"] as? String, !lbl.isEmpty {
                    liveActivityText = lbl
                } else if let d = cur["detail"] as? String, !d.isEmpty {
                    liveActivityText = d
                } else if let k = cur["kind"] as? String, !k.isEmpty {
                    liveActivityText = Self.localizedStepKind(k)
                }
            }
            if snapshot?.status.turn == nil {
                Task { await refreshSnapshotOnly() }
            }
        case "timeline":
            if let rawRows = payload["rows"] as? [[String: Any]],
               let data = try? JSONSerialization.data(withJSONObject: rawRows),
               let decoded = try? CodegJSON.plainDecoder.decode([PATimelineRow].self, from: data) {
                mergeRows(decoded)
                markLatestSeenIfNeeded()
            }
            Task {
                await syncTimelineChanges()
                await refreshSnapshotOnly()
            }
        case "status", "agent", "dispatch":
            Task {
                await refreshSnapshotOnly()
                await syncTimelineChanges()
                await refreshDispatchesForRows(force: true)
                onBotsChanged?()
            }
        default:
            Task {
                await refreshSnapshotOnly()
                await syncTimelineChanges()
            }
        }
    }

    private func startLoops() {
        keepaliveTask?.cancel()
        keepaliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 28_000_000_000)
                guard !Task.isCancelled, let self, !self.stopped else { return }
                try? await self.client.keepalivePersonalAgent(botId: self.botId)
            }
        }

        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, !self.stopped else { return }
                let intervalNs: UInt64 = self.isTurnActive ? 1_800_000_000 : 8_000_000_000
                try? await Task.sleep(nanoseconds: intervalNs)
                guard !Task.isCancelled, !self.stopped else { return }
                await self.refreshSnapshotOnly()
                await self.syncTimelineChanges()
            }
        }
    }

    private func applySnapshot(_ snap: PersonalAgentSnapshot) {
        snapshot = snap
        if let live = snap.status.liveReply {
            liveReplyRowId = live.rowId
            let joined = live.joinedText
            if !joined.isEmpty {
                liveReplyText = joined
            }
            if let cur = live.current {
                if let lbl = cur.label, !lbl.isEmpty {
                    liveActivityText = lbl
                } else if let d = cur.detail, !d.isEmpty {
                    liveActivityText = d
                } else if let k = cur.kind, !k.isEmpty {
                    liveActivityText = Self.localizedStepKind(k)
                }
            }
        } else if snap.status.turn == nil {
            liveReplyRowId = nil
            liveReplyText = ""
            liveActivityText = ""
        }
    }

    private static func localizedStepKind(_ kind: String) -> String {
        switch kind.lowercased() {
        case "thinking", "think": return "正在思考…"
        case "reading", "read": return "正在阅读材料…"
        case "searching", "search": return "正在查找资料…"
        case "writing", "write", "editing", "edit": return "正在整理内容…"
        case "running", "bash", "exec": return "正在执行检查…"
        default: return "正在一点点推进"
        }
    }

    private func mergeRows(_ incoming: [PATimelineRow]) {
        guard !incoming.isEmpty else { return }
        var map: [Int: PATimelineRow] = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        for item in incoming {
            map[item.id] = item
        }
        rows = map.values.sorted { $0.id < $1.id }
        updateCursor(from: rows)
        Task { [weak self] in
            await self?.refreshDispatchesForRows(force: false)
        }
    }

    func refreshDispatchesForRows(force: Bool = false) async {
        let allIds = Set(rows.compactMap { row -> Int? in
            if let did = row.dispatchId, did > 0 { return did }
            if let did = row.data?["dispatch_id"]?.intValue, did > 0 { return did }
            return nil
        })
        guard !allIds.isEmpty else { return }
        let wantIds: [Int]
        if force {
            wantIds = Array(allIds)
        } else {
            wantIds = allIds.filter { id in
                guard let existing = dispatchesById[id] else { return true }
                let st = existing.state.lowercased()
                return st == "queued" || st == "running" || st == "in_progress" || st == "waiting_input"
            }
        }
        guard !wantIds.isEmpty else { return }
        if let list = try? await client.getPersonalAgentDispatches(botId: botId, ids: wantIds), !stopped {
            var next = dispatchesById
            for d in list { next[d.id] = d }
            dispatchesById = next
        }
    }

    private func updateCursor(from list: [PATimelineRow]) {
        guard let latest = list.max(by: {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt < $1.updatedAt }
            return $0.id < $1.id
        }) else { return }
        cursor = PATimelineCursor(updatedAt: latest.updatedAt, id: latest.id)
    }

    private func markLatestSeenIfNeeded() {
        guard let lastId = rows.last?.id else { return }
        Task { [weak self] in
            guard let self else { return }
            try? await self.client.markSeenPersonalAgent(botId: self.botId, upTo: lastId)
        }
    }

    private func readable(_ error: Error) -> String {
        if let api = error as? CodegAPIError { return api.message }
        let msg = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return msg.isEmpty ? "请求失败" : msg
    }
}

// MARK: - Dedicated Personal Agent Conversation Window

struct PersonalAgentView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let botId: Int?
    let auxBridge: AuxPanelBridge
    var onOpenDrawer: () -> Void
    var onSwitchBot: (Int?) -> Void
    var onCreateBot: () -> Void
    var onOpenUnderlyingConversation: (Int) -> Void

    @State private var session: PersonalAgentSession?
    @State private var auxController = PAAuxController()
    @State private var showSearch = false
    @State private var scrollTargetRowId: Int?
    @State private var replyToRow: PATimelineRow?
    @State private var selectingTextItem: ShareTextItem?
    @State private var shareTextItem: ShareTextItem?
    @State private var previewSessionRequest: PASessionPreviewRequest?

    private var currentBotEntry: PersonalAgentRosterEntry? {
        if let botId {
            return model.personalBots.first { $0.id == botId }
        }
        return model.personalBots.first(where: \.isPrimary) ?? model.personalBots.first
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                topNavBar
                contentStage
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background.ignoresSafeArea())

            if let session {
                PersonalAgentAuxOverlay(
                    controller: auxController,
                    session: session,
                    botEntry: currentBotEntry,
                    onOpenUnderlyingConversation: { convId in
                        auxController.close()
                        previewSessionRequest = PASessionPreviewRequest(
                            conversationId: convId,
                            title: nil,
                            agentType: nil
                        )
                    },
                    onDeletedBot: {
                        auxController.close()
                        onSwitchBot(nil)
                    }
                )
                .zIndex(10)
            }
        }
        .onAppear {
            auxController.bridge = auxBridge
        }
        .task(id: "\(model.activeServerId?.uuidString ?? "none")-\(botId ?? -1)") {
            auxController.bridge = auxBridge
            auxController.close()
            session?.stop()
            session = nil
            replyToRow = nil
            await bootSession()
        }
        .onDisappear {
            auxController.close()
            session?.stop()
        }
        .sheet(isPresented: $showSearch) {
            if let session {
                PersonalAgentSearchSheet(session: session) { rowId in
                    showSearch = false
                    scrollTargetRowId = rowId
                }
            }
        }
        .sheet(item: $selectingTextItem) { item in
            TextSelectionToolSheet(
                rawText: item.text,
                onQuote: { excerpt in
                    model.queueComposerInsert("> \(CodegPlainText.cleanSummary(excerpt, maxChars: 180))\n\n")
                },
                onAskSubmit: { excerpt, question in
                    let body = "关于以下内容：\n> \(CodegPlainText.cleanSummary(excerpt, maxChars: 200))\n\n\(question)"
                    Task { await session?.send(text: body, attachments: [], replyTo: nil) }
                }
            )
        }
        .sheet(item: $shareTextItem) { item in
            ShareActivitySheet(text: item.text)
        }
        .sheet(item: $previewSessionRequest) { req in
            PersonalAgentSessionPreviewSheet(
                conversationId: req.conversationId,
                initialTitle: req.title,
                initialAgentType: req.agentType,
                onEnterConversation: { convId in
                    previewSessionRequest = nil
                    onOpenUnderlyingConversation(convId)
                }
            )
        }
    }

    private func bootSession() async {
        guard let client = model.apiClient,
              let server = model.activeServer,
              let token = model.activeToken else {
            return
        }
        let created = PersonalAgentSession(
            botId: botId,
            client: client,
            baseURL: server.baseURL,
            token: token
        )
        created.onBotsChanged = { [weak model] in
            Task { await model?.refreshPersonalBots() }
        }
        session = created
        await created.start()
    }

    // MARK: - Top Nav Bar (Matches Web Personal Agent Header)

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

            Menu {
                ForEach(model.personalBots.filter { !$0.hidden || $0.apiBotId == botId }) { bot in
                    Button {
                        onSwitchBot(bot.apiBotId)
                    } label: {
                        HStack {
                            Text(bot.isPrimary ? "\(bot.displayName) ★" : bot.displayName)
                            if bot.apiBotId == botId {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                Divider()
                Button {
                    onCreateBot()
                } label: {
                    Label("新建个人助手", systemImage: "plus")
                }
            } label: {
                HStack(spacing: 7) {
                    PersonalAgentAvatarView(
                        avatar: session?.snapshot?.agent?.avatar ?? currentBotEntry?.avatar ?? PABotAvatar(),
                        name: session?.displayName ?? currentBotEntry?.displayName ?? "个人助手",
                        isPrimary: session?.isPrimary ?? (botId == nil),
                        size: 24,
                        isWorking: session?.isTurnActive == true
                    )
                    Text(session?.displayName ?? currentBotEntry?.displayName ?? "个人助手")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                }
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(palette.elevated, in: Capsule())
                .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))
            }

            if let session {
                PATopStatusLabel(session: session)
            }

            Spacer(minLength: 4)

            HStack(spacing: 2) {
                Button {
                    showSearch = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16.5, weight: .medium))
                        .foregroundStyle(palette.text)
                        .frame(width: 36, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CodegButtonStyle())
                .accessibilityLabel("搜索助手记录")

                Button {
                    auxController.open(tab: .activity)
                } label: {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 17.5, weight: .medium))
                        .foregroundStyle(palette.text)
                        .frame(width: 36, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CodegButtonStyle())
                .accessibilityLabel("打开助手面板")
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
    private var contentStage: some View {
        if let session {
            PersonalAgentContent(
                session: session,
                voiceUI: model.voiceUI,
                replyToRow: $replyToRow,
                scrollTargetRowId: $scrollTargetRowId,
                onSelectText: { text in selectingTextItem = ShareTextItem(text: text) },
                onShareText: { text in shareTextItem = ShareTextItem(text: text) },
                onOpenConversation: { convId, title, agentType in
                    previewSessionRequest = PASessionPreviewRequest(
                        conversationId: convId,
                        title: title,
                        agentType: agentType
                    )
                }
            )
        } else {
            VStack(spacing: 10) {
                ProgressView().tint(palette.accent)
                Text("正在连接个人助手…")
                    .font(CodegTheme.secondary)
                    .foregroundStyle(palette.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct PATopStatusLabel: View {
    @ObservedObject var session: PersonalAgentSession
    @Environment(\.codegPalette) private var palette

    var body: some View {
        HStack(spacing: 5) {
            if session.isTurnActive {
                ProgressView()
                    .controlSize(.mini)
                    .tint(palette.accent)
                    .scaleEffect(0.75)
            }
            Text(session.statusWord)
                .font(CodegTheme.caption.weight(.medium))
                .foregroundStyle(session.isTurnActive ? palette.accent : palette.textTertiary)
                .lineLimit(1)
        }
    }
}

// MARK: - Personal Agent Timeline + Instant-Messaging Composer

private struct PersonalAgentContent: View {
    @ObservedObject var session: PersonalAgentSession
    @ObservedObject var voiceUI: VoiceUIState
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Binding var replyToRow: PATimelineRow?
    @Binding var scrollTargetRowId: Int?
    var onSelectText: (String) -> Void
    var onShareText: (String) -> Void
    var onOpenConversation: (_ conversationId: Int, _ title: String?, _ agentType: String?) -> Void

    @State private var isNearBottom = true
    @State private var didInitialScroll = false

    private enum DisplayEntry: Identifiable {
        case time(key: String, label: String)
        case row(PATimelineRow)
        case replySegment(key: String, replyRow: PATimelineRow, text: String, isConclusion: Bool, isStreaming: Bool)
        case ruleGroup(rule: String, rows: [PATimelineRow])

        var id: String {
            switch self {
            case .time(let key, _): return key
            case .row(let row): return "row-\(row.id)"
            case .replySegment(let key, _, _, _, _): return key
            case .ruleGroup(let rule, let rows): return "rule-\(rule)-\(rows.first?.id ?? 0)"
            }
        }
    }

    /// Dispatch IDs that already have a `result` row in the timeline (guarantees completed dispatches never spin).
    private var completedDispatchStates: [Int: String] {
        var map: [Int: String] = [:]
        for row in session.rows where row.kind == "result" {
            if let did = row.dispatchId ?? row.data?["dispatch_id"]?.intValue {
                let st = row.data?["state"]?.stringValue ?? row.status ?? "completed"
                map[did] = st
            }
        }
        return map
    }

    private var dispatchConversationIds: [Int: Int] {
        var map: [Int: Int] = [:]
        for (id, d) in session.dispatchesById {
            if let cid = d.conversationId, cid > 0 { map[id] = cid }
        }
        for row in session.rows where row.kind == "dispatch" || row.kind == "result" {
            if let did = row.dispatchId ?? row.data?["dispatch_id"]?.intValue,
               let cid = row.data?["conversation_id"]?.intValue, cid > 0 {
                map[did] = cid
            }
        }
        return map
    }

    private var displayEntries: [DisplayEntry] {
        // Mirror Web `message-items.ts`:
        // 1. Never render `marker` rows in chat timeline (run log only).
        // 2. Hide discarded / `[[silent]]` replies.
        // 3. Interleave `dispatch` / `result` / child rows into their parent `reply`'s text runs using `turn_at`!
        // 4. Group consecutive `notice` rule rows of the same `rule` into ONE card ("改动还没提交 · N 条").
        // 5. Insert centered time labels (e.g. "05:47") when > 5 min gap between items.
        let filtered: [PATimelineRow] = session.rows.filter { row in
            if row.kind == "marker" { return false }
            if row.kind == "reply" {
                let state = row.data?["state"]?.stringValue
                if state == "discarded" { return false }
                let trimmed = row.body.trimmingCharacters(in: .whitespacesAndNewlines)
                let isLiveRunning = (state == "running") || (session.liveReplyRowId == row.id)
                if trimmed == "[[silent]]" { return false }
                if trimmed.isEmpty && !isLiveRunning {
                    let hasDataTexts = (row.data?["texts"]?.arrayValue?.isEmpty == false)
                    if !hasDataTexts { return false }
                }
            }
            return true
        }

        // Map child rows attached to a reply via `turn_at` (or same `batch_id` for dispatch/result)
        let replyIds = Set(filtered.filter { $0.kind == "reply" }.map(\.id))
        var replyIdByBatch: [Int: Int] = [:]
        for r in filtered where r.kind == "reply" {
            if let bid = r.batchId { replyIdByBatch[bid] = r.id }
        }
        var childrenByReply: [Int: [(stepN: Int, row: PATimelineRow)]] = [:]
        var consumedChildIds = Set<Int>()
        for row in filtered where row.kind != "reply" {
            if let ta = row.turnAt, replyIds.contains(ta.reply) {
                childrenByReply[ta.reply, default: []].append((ta.n, row))
                consumedChildIds.insert(row.id)
            } else if (row.kind == "dispatch" || row.kind == "result"),
                      let bid = row.batchId,
                      let parentReplyId = replyIdByBatch[bid],
                      let turnN = row.data?["turn"]?["n"]?.intValue {
                childrenByReply[parentReplyId, default: []].append((turnN, row))
                consumedChildIds.insert(row.id)
            }
        }

        // Expand top-level rows in order, interleaving reply text runs and child rows by step ordinal `n`
        enum RawItem {
            case row(PATimelineRow)
            case replySegment(key: String, replyRow: PATimelineRow, text: String, isConclusion: Bool, isStreaming: Bool)
            case ruleGroup(rule: String, rows: [PATimelineRow])

            var anchorCreatedAt: String {
                switch self {
                case .row(let r): return r.createdAt
                case .replySegment(_, let r, _, _, _): return r.createdAt
                case .ruleGroup(_, let rs): return rs.first?.createdAt ?? ""
                }
            }

            var anchorId: Int {
                switch self {
                case .row(let r): return r.id
                case .replySegment(_, let r, _, _, _): return r.id
                case .ruleGroup(_, let rs): return rs.first?.id ?? 0
                }
            }
        }

        var rawItems: [RawItem] = []
        for row in filtered {
            if consumedChildIds.contains(row.id) { continue }

            // Rule notice grouping
            if row.kind == "notice",
               row.data?["notice"]?.stringValue == "rule",
               let rule = row.data?["rule"]?.stringValue, !rule.isEmpty {
                if case .ruleGroup(let prevRule, var prevRows) = rawItems.last, prevRule == rule {
                    prevRows.append(row)
                    rawItems[rawItems.count - 1] = .ruleGroup(rule: rule, rows: prevRows)
                    continue
                }
                rawItems.append(.ruleGroup(rule: rule, rows: [row]))
                continue
            }

            // Step-interleaved reply (has child dispatch/result/notice rows via `turn_at`)
            if row.kind == "reply", let kids = childrenByReply[row.id], !kids.isEmpty {
                let isRowRunning = (row.data?["state"]?.stringValue == "running") || (session.liveReplyRowId == row.id)
                let runs = extractReplyRuns(for: row, liveOverride: (isRowRunning && !session.liveReplyText.isEmpty) ? session.liveReplyText : nil)

                enum StepEntry {
                    case text(n: Int, text: String)
                    case child(n: Int, row: PATimelineRow)
                    var n: Int {
                        switch self {
                        case .text(let n, _): return n
                        case .child(let n, _): return n
                        }
                    }
                    var tieOrder: Int {
                        switch self {
                        case .text: return 0
                        case .child: return 1
                        }
                    }
                    var rowId: Int {
                        switch self {
                        case .text: return 0
                        case .child(_, let r): return r.id
                        }
                    }
                }

                var combined: [StepEntry] = runs.map { .text(n: $0.n, text: $0.text) }
                combined.append(contentsOf: kids.map { .child(n: $0.stepN, row: $0.row) })
                combined.sort {
                    if $0.n != $1.n { return $0.n < $1.n }
                    if $0.tieOrder != $1.tieOrder { return $0.tieOrder < $1.tieOrder }
                    return $0.rowId < $1.rowId
                }

                // Coalesce adjacent text runs between child rows into bubbles
                var segmentTexts: [(id: String, texts: [String])] = []
                var outputQueue: [(isText: Bool, segIdx: Int?, childRow: PATimelineRow?)] = []
                for entry in combined {
                    switch entry {
                    case .text(let n, let txt):
                        if let last = outputQueue.last, last.isText, let idx = last.segIdx {
                            segmentTexts[idx].texts.append(txt)
                        } else {
                            let idx = segmentTexts.count
                            segmentTexts.append(("reply-\(row.id)-seg-\(n)-\(idx)", [txt]))
                            outputQueue.append((true, idx, nil))
                        }
                    case .child(_, let childRow):
                        outputQueue.append((false, nil, childRow))
                    }
                }

                let lastTextSegIdx = segmentTexts.count - 1
                for item in outputQueue {
                    if item.isText, let idx = item.segIdx {
                        let joined = segmentTexts[idx].texts.joined(separator: "\n\n")
                        if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            let isLast = (idx == lastTextSegIdx)
                            rawItems.append(.replySegment(
                                key: segmentTexts[idx].id,
                                replyRow: row,
                                text: joined,
                                isConclusion: isLast,
                                isStreaming: isLast && session.isTurnActive && isRowRunning
                            ))
                        }
                    } else if let childRow = item.childRow {
                        rawItems.append(.row(childRow))
                    }
                }
                continue
            }

            rawItems.append(.row(row))
        }

        var result: [DisplayEntry] = []
        var prevDate: Date? = nil
        for g in rawItems {
            if let curDate = ChineseTime.parseDate(g.anchorCreatedAt) {
                if let last = prevDate, curDate.timeIntervalSince(last) >= 5 * 60 {
                    result.append(.time(key: "time-\(g.anchorId)-\(result.count)", label: formatTimeDivider(curDate)))
                }
                prevDate = curDate
            }
            switch g {
            case .row(let r):
                result.append(.row(r))
            case .replySegment(let key, let replyRow, let text, let isConclusion, let isStreaming):
                result.append(.replySegment(key: key, replyRow: replyRow, text: text, isConclusion: isConclusion, isStreaming: isStreaming))
            case .ruleGroup(let rule, let rs):
                result.append(.ruleGroup(rule: rule, rows: rs))
            }
        }
        return result
    }

    private func extractReplyRuns(for row: PATimelineRow, liveOverride: String?) -> [(n: Int, text: String)] {
        var byN: [Int: String] = [:]
        if let arr = row.data?["texts"]?.arrayValue {
            for item in arr {
                if let txt = item["text"]?.stringValue, !txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let n = item["n"]?.intValue ?? byN.count
                    byN[n] = txt
                }
            }
        }
        let state = row.data?["state"]?.stringValue
        if state == "running", let liveOverride, !liveOverride.isEmpty {
            let maxN = (byN.keys.max() ?? 0) + 1
            byN[maxN] = liveOverride
        }
        let trimmedBody = row.body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBody.isEmpty {
            if let lastN = row.data?["last_text_n"]?.intValue {
                byN[lastN] = row.body
            } else if byN.isEmpty {
                byN[Int.max - 1] = row.body
            } else {
                let sortedVals = byN.keys.sorted().compactMap { byN[$0] }
                if sortedVals.last?.trimmingCharacters(in: .whitespacesAndNewlines) != trimmedBody {
                    byN[(byN.keys.max() ?? 0) + 1] = row.body
                }
            }
        }
        return byN.keys.sorted().compactMap { k in
            guard let t = byN[k], !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return (k, t)
        }
    }

    private func formatTimeDivider(_ date: Date) -> String {
        let df = DateFormatter()
        if Calendar.current.isDateInToday(date) {
            df.dateFormat = "HH:mm"
        } else {
            df.dateFormat = "M月d日 HH:mm"
        }
        return df.string(from: date)
    }

    private var rowsById: [Int: PATimelineRow] {
        Dictionary(uniqueKeysWithValues: session.rows.map { ($0.id, $0) })
    }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                if session.isLoading && session.rows.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView().tint(palette.accent)
                        Text("正在加载助手时间线…")
                            .font(CodegTheme.secondary)
                            .foregroundStyle(palette.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            if session.hasOlder {
                                Button {
                                    Task { await session.loadOlder() }
                                } label: {
                                    HStack(spacing: 6) {
                                        if session.isLoadingOlder {
                                            ProgressView().controlSize(.mini).tint(palette.accent)
                                        } else {
                                            Image(systemName: "clock.arrow.circlepath")
                                                .font(.system(size: 12, weight: .medium))
                                        }
                                        Text(session.isLoadingOlder ? "加载中…" : "加载更早记录")
                                            .font(CodegTheme.caption.weight(.medium))
                                    }
                                    .foregroundStyle(palette.textSecondary)
                                    .padding(.horizontal, 14)
                                    .frame(height: 32)
                                    .background(palette.elevated, in: Capsule())
                                    .overlay(Capsule().stroke(palette.border, lineWidth: 0.6))
                                }
                                .buttonStyle(CodegButtonStyle())
                                .frame(maxWidth: .infinity)
                                .padding(.bottom, 4)
                            }

                            if displayEntries.isEmpty && !session.isTurnActive {
                                emptyPersonalAgentState
                            }

                            ForEach(displayEntries) { entry in
                                switch entry {
                                case .time(_, let label):
                                    Text(label)
                                        .font(CodegTheme.micro.monospacedDigit())
                                        .foregroundStyle(palette.textTertiary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 4)
                                case .ruleGroup(let rule, let groupRows):
                                    PARuleNoticeGroupCard(
                                        rule: rule,
                                        rows: groupRows,
                                        onActNotice: { targetRow, action in
                                            let nid = Int(targetRow.refId ?? "") ?? targetRow.id
                                            Task { await session.actNotice(noticeId: nid, action: action) }
                                        }
                                    )
                                    .id(groupRows.first?.id ?? 0)
                                case .replySegment(_, let replyRow, let segText, let isConclusion, let isStreaming):
                                    PATimelineRowView(
                                        row: replyRow,
                                        quotedRow: nil,
                                        liveOverrideText: segText,
                                        forceOverrideBody: true,
                                        showReplyActions: isConclusion,
                                        isStreamingThisRow: isStreaming,
                                        liveDispatch: nil,
                                        completedDispatchState: nil,
                                        resolvedConversationId: nil,
                                        voiceUI: voiceUI,
                                        onReplyTo: { replyToRow = replyRow },
                                        onSelectText: onSelectText,
                                        onShareText: onShareText,
                                        onCancelReply: { Task { await session.cancelReply() } },
                                        onActNotice: { _ in },
                                        onRespondPermission: { _, _ in },
                                        onOpenConversation: onOpenConversation
                                    )
                                case .row(let row):
                                    let isRowRunning = row.kind == "reply" && (row.data?["state"]?.stringValue == "running" || session.liveReplyRowId == row.id)
                                    let did = row.dispatchId ?? row.data?["dispatch_id"]?.intValue
                                    let liveDispatch = did.flatMap { session.dispatchesById[$0] }
                                    let doneState = did.flatMap { completedDispatchStates[$0] }
                                    let resolvedConvId = row.data?["conversation_id"]?.intValue
                                        ?? liveDispatch?.conversationId
                                        ?? did.flatMap { dispatchConversationIds[$0] }
                                    PATimelineRowView(
                                        row: row,
                                        quotedRow: row.replyTo.flatMap { rowsById[$0] },
                                        liveOverrideText: (isRowRunning && !session.liveReplyText.isEmpty) ? session.liveReplyText : nil,
                                        forceOverrideBody: false,
                                        showReplyActions: true,
                                        isStreamingThisRow: session.isTurnActive && isRowRunning,
                                        liveDispatch: liveDispatch,
                                        completedDispatchState: doneState,
                                        resolvedConversationId: resolvedConvId,
                                        voiceUI: voiceUI,
                                        onReplyTo: { replyToRow = row },
                                        onSelectText: onSelectText,
                                        onShareText: onShareText,
                                        onCancelReply: { Task { await session.cancelReply() } },
                                        onActNotice: { action in
                                            let nid = Int(row.refId ?? "") ?? row.id
                                            Task { await session.actNotice(noticeId: nid, action: action) }
                                        },
                                        onRespondPermission: { reqId, optId in
                                            Task { await session.respondPermission(requestId: reqId, optionId: optId) }
                                        },
                                        onOpenConversation: onOpenConversation
                                    )
                                    .id(row.id)
                                }
                            }

                            // If assistant is streaming a reply whose row hasn't appeared in timeline yet
                            if session.isTurnActive,
                               !session.liveReplyText.isEmpty,
                               (session.liveReplyRowId == nil || rowsById[session.liveReplyRowId!] == nil) {
                                VStack(alignment: .leading, spacing: 8) {
                                    MarkdownText(session.liveReplyText)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                                .padding(.trailing, 24)
                            }

                            Color.clear
                                .frame(height: 1)
                                .id("pa-bottom")
                                .onAppear { isNearBottom = true }
                                .onDisappear { isNearBottom = false }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 14)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: session.rows.count) { oldCount, newCount in
                        if oldCount == 0 && newCount > 0 {
                            proxy.scrollTo("pa-bottom", anchor: .bottom)
                            didInitialScroll = true
                        } else if isNearBottom {
                            scrollToBottom(proxy, animated: true)
                        }
                    }
                    .onChange(of: session.liveReplyText) { _, _ in
                        if isNearBottom {
                            proxy.scrollTo("pa-bottom", anchor: .bottom)
                        }
                    }
                    .onChange(of: scrollTargetRowId) { _, target in
                        guard let target else { return }
                        isNearBottom = false
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                        scrollTargetRowId = nil
                    }
                    .onAppear {
                        if !didInitialScroll && !session.rows.isEmpty {
                            proxy.scrollTo("pa-bottom", anchor: .bottom)
                            didInitialScroll = true
                        }
                    }
                }

                if !isNearBottom && !session.rows.isEmpty {
                    Button {
                        isNearBottom = true
                        scrollToBottom(proxy, animated: true)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 13, weight: .bold))
                            Text("回到最新")
                                .font(CodegTheme.caption.weight(.semibold))
                        }
                        .foregroundStyle(palette.text)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(palette.elevated, in: Capsule())
                        .overlay(Capsule().stroke(palette.borderStrong, lineWidth: 0.7))
                        .shadow(color: .black.opacity(0.24), radius: 8, y: 3)
                    }
                    .buttonStyle(CodegButtonStyle())
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.interactiveSpring(response: 0.25, dampingFraction: 0.85), value: isNearBottom)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 6) {
                if let err = session.errorMessage, !err.isEmpty {
                    Text(err)
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.destructive)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                }

                if session.isTurnActive {
                    PAStatusLineBar(
                        avatar: session.snapshot?.agent?.avatar ?? PABotAvatar(),
                        name: session.displayName,
                        activityText: session.liveActivityText.isEmpty
                            ? (session.snapshot?.status.turn?.kind == "compaction" ? "正在整理上下文…" : "正在一点点推进")
                            : session.liveActivityText,
                        startedAt: ChineseTime.parseDate(session.snapshot?.status.turn?.startedAt),
                        onCancel: {
                            Task { await session.cancelReply() }
                        }
                    )
                }

                PersonalAgentComposerBar(
                    session: session,
                    voiceUI: voiceUI,
                    replyToRow: $replyToRow
                )
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 8)
            .background(palette.background.ignoresSafeArea(edges: .bottom))
        }
    }

    private var streamingFooter: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.mini).tint(palette.accent)
            Text("正在回复…")
                .font(CodegTheme.micro)
                .foregroundStyle(palette.textSecondary)
            Spacer()
            Button {
                Task { await session.cancelReply() }
            } label: {
                Text("停止回复")
                    .font(CodegTheme.micro.weight(.semibold))
                    .foregroundStyle(palette.destructive)
            }
            .buttonStyle(CodegButtonStyle())
        }
    }

    private var emptyPersonalAgentState: some View {
        VStack(spacing: 14) {
            PersonalAgentAvatarView(
                avatar: session.snapshot?.agent?.avatar ?? PABotAvatar(),
                name: session.displayName,
                isPrimary: session.isPrimary,
                size: 62
            )
            Text(session.displayName)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(palette.text)
            Text("随时发消息即可，无需切换目录、权限或思考模式。\n助手会在后台静默调度任务并持续向你汇报。")
                .font(CodegTheme.secondary)
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 52)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        if !animated || reduceMotion {
            proxy.scrollTo("pa-bottom", anchor: .bottom)
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo("pa-bottom", anchor: .bottom)
            }
        }
    }
}

/// Web-identical Personal Agent status line above composer: `(small face) 正在一点点推进 [stop square]`.
private struct PAStatusLineBar: View {
    @Environment(\.codegPalette) private var palette
    let avatar: PABotAvatar
    let name: String
    let activityText: String
    let startedAt: Date?
    var onCancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            PersonalAgentAvatarView(
                avatar: avatar,
                name: name,
                isPrimary: false,
                size: 18,
                isWorking: true
            )
            Text(activityText)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)

            if let startedAt {
                TimelineView(.periodic(from: .now, by: 1.0)) { ctx in
                    let secs = max(0, Int(ctx.date.timeIntervalSince(startedAt)))
                    if secs >= 3 {
                        Text("· \(CodegDurationFormatter.format(seconds: secs))")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(palette.textTertiary)
                    }
                }
            }

            Button(action: onCancel) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .stroke(palette.textSecondary, lineWidth: 1.3)
                    .frame(width: 13, height: 13)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("停止回复")

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
    }
}

/// Grouped rule-notice card matching Web `RuleGroupCard` (e.g., "改动还没提交 · 4 条").
private struct PARuleNoticeGroupCard: View {
    @Environment(\.codegPalette) private var palette
    let rule: String
    let rows: [PATimelineRow]
    var onActNotice: (PATimelineRow, String) -> Void

    @State private var expanded = false

    private var ruleTitle: String {
        switch rule {
        case "uncommitted": return "改动还没提交"
        case "failed": return "任务执行失败"
        case "review": return "有待审阅的改动"
        case "session": return "会话提醒"
        case "pr_review": return "PR 等待审阅"
        case "idle": return "事项搁置提醒"
        case "behind": return "分支落后上游"
        case "undo": return "近期撤销较多"
        case "idle_bot": return "闲置助手提醒"
        default: return rule
        }
    }

    private var ruleIcon: String {
        switch rule {
        case "uncommitted": return "folder.badge.questionmark"
        case "failed": return "exclamationmark.triangle"
        case "review": return "hourglass"
        case "pr_review": return "arrow.triangle.pull"
        case "behind": return "arrow.triangle.branch"
        default: return "bell.badge"
        }
    }

    var body: some View {
        let visible = expanded ? rows : Array(rows.prefix(3))
        let hiddenCount = max(0, rows.count - visible.count)
        let allMuted = rows.allSatisfy {
            let st = $0.data?["state"]?.stringValue ?? $0.status ?? ""
            return st == "muted" || st == "dismissed" || $0.data?["muted"]?.stringValue != nil || $0.data?["muted"]?.boolValue == true
        }
        let purple = Color(red: 0.66, green: 0.48, blue: 0.96)

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: ruleIcon)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(rows.count > 1 ? "\(ruleTitle) · \(rows.count) 条" : ruleTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                Spacer()
            }
            .foregroundStyle(purple)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(purple.opacity(0.14))

            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { idx, item in
                    let facts = item.data?["facts"]?.objectValue ?? [:]
                    let name = facts["name"]?.stringValue
                        ?? facts["title"]?.stringValue
                        ?? facts["summary"]?.stringValue
                        ?? item.body.replacingOccurrences(of: "\(rule):", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let path = facts["path"]?.stringValue
                    let since = item.data?["since"]?.stringValue
                    let st = item.data?["state"]?.stringValue ?? item.status ?? "open"
                    let isClosed = st == "muted" || st == "dismissed" || item.data?["muted"]?.stringValue != nil || item.data?["muted"]?.boolValue == true

                    VStack(alignment: .leading, spacing: 4) {
                        Text(name.isEmpty ? ruleTitle : name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.text)
                        if let since, let sinceText = formatSince(since) {
                            Text("自 \(sinceText)")
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                        if let path, !path.isEmpty {
                            Text(path)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(palette.textTertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if isClosed {
                            Label("已关掉，这类也不再提。", systemImage: "nosign")
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textTertiary)
                                .padding(.top, 2)
                        } else {
                            HStack(spacing: 10) {
                                Button {
                                    onActNotice(item, "dismiss")
                                } label: {
                                    Text("忽略")
                                        .font(CodegTheme.micro.weight(.medium))
                                        .foregroundStyle(palette.textSecondary)
                                        .padding(.horizontal, 9)
                                        .frame(height: 26)
                                        .background(palette.surface, in: Capsule())
                                }
                                .buttonStyle(CodegButtonStyle())
                            }
                            .padding(.top, 2)
                        }
                    }

                    if idx < visible.count - 1 {
                        Divider().overlay(palette.border.opacity(0.6))
                    }
                }

                if hiddenCount > 0 || (expanded && rows.count > 3) {
                    HStack(spacing: 10) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                expanded.toggle()
                            }
                        } label: {
                            Text(expanded ? "收起" : "展开全部")
                                .font(CodegTheme.caption.weight(.semibold))
                                .foregroundStyle(palette.text)
                                .padding(.horizontal, 14)
                                .frame(height: 32)
                                .background(palette.surface, in: Capsule())
                                .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))
                        }
                        .buttonStyle(CodegButtonStyle())

                        if hiddenCount > 0 {
                            Text("还有 \(hiddenCount) 条")
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textTertiary)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(14)

            Divider().overlay(palette.border.opacity(0.7))

            HStack(spacing: 10) {
                if allMuted {
                    Label("这类不会再提。在偏好里重新打开", systemImage: "bell.slash")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textTertiary)
                } else if let first = rows.first {
                    Button {
                        onActNotice(first, "mute_kind")
                    } label: {
                        Label("此类不再提醒", systemImage: "bell.slash")
                            .font(CodegTheme.caption.weight(.medium))
                            .foregroundStyle(palette.textSecondary)
                    }
                    .buttonStyle(CodegButtonStyle())
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.6))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func formatSince(_ iso: String) -> String? {
        guard let date = ChineseTime.parseDate(iso) else { return iso }
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "M月d日 EEE HH:mm"
        return df.string(from: date)
    }
}

// MARK: - Timeline Row Renderer (Owner, Reply, Notice, Dispatch, Permission, Marker)

private struct PATimelineRowView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette

    let row: PATimelineRow
    let quotedRow: PATimelineRow?
    let liveOverrideText: String?
    var forceOverrideBody: Bool = false
    var showReplyActions: Bool = true
    let isStreamingThisRow: Bool
    var liveDispatch: PADispatchInfo? = nil
    var completedDispatchState: String? = nil
    var resolvedConversationId: Int? = nil
    @ObservedObject var voiceUI: VoiceUIState
    var onReplyTo: () -> Void
    var onSelectText: (String) -> Void
    var onShareText: (String) -> Void
    var onCancelReply: () -> Void
    var onActNotice: (String) -> Void
    var onRespondPermission: (_ requestId: String, _ optionId: String) -> Void
    var onOpenConversation: (_ conversationId: Int, _ title: String?, _ agentType: String?) -> Void

    @State private var copied = false
    @State private var noticeExpanded = false
    @State private var handoffExpanded = false

    /// Port of Web `turn-texts.ts`: combines ALL intermediate `data.texts` runs in order with the final `row.body`
    /// so every progress update the assistant spoke during the turn stays visible (not just the final paragraph).
    private var effectiveBody: String {
        if forceOverrideBody, let liveOverrideText {
            return liveOverrideText
        }
        var byOrdinal: [Int: String] = [:]
        if let arr = row.data?["texts"]?.arrayValue {
            for item in arr {
                if let txt = item["text"]?.stringValue, !txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let n = item["n"]?.intValue ?? byOrdinal.count
                    byOrdinal[n] = txt
                }
            }
        }
        let state = row.data?["state"]?.stringValue
        if state == "running", let liveOverrideText, !liveOverrideText.isEmpty {
            return liveOverrideText
        }
        let trimmedBody = row.body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBody.isEmpty {
            if let lastN = row.data?["last_text_n"]?.intValue {
                byOrdinal[lastN] = row.body
            } else if byOrdinal.isEmpty {
                return row.body
            } else {
                let sortedValues = byOrdinal.keys.sorted().compactMap { byOrdinal[$0] }
                if sortedValues.last?.trimmingCharacters(in: .whitespacesAndNewlines) != trimmedBody {
                    let nextKey = (byOrdinal.keys.max() ?? 0) + 1
                    byOrdinal[nextKey] = row.body
                }
            }
        }
        if !byOrdinal.isEmpty {
            return byOrdinal.keys.sorted()
                .compactMap { byOrdinal[$0] }
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: "\n\n")
        }
        return liveOverrideText ?? row.body
    }

    var body: some View {
        switch row.kind {
        case "owner":
            ownerBubble
        case "reply":
            replyBubble
        case "notice":
            noticeCard
        case "dispatch":
            dispatchCard
        case "result":
            resultLineView
        case "permission", "question":
            permissionOrQuestionCard
        case "marker", "exchange":
            markerPill
        default:
            if !effectiveBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                replyBubble
            }
        }
    }

    // MARK: Owner Bubble (Right-aligned + optional thumbs-up read reaction matching Screenshot 5)

    private var ownerBubble: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if let quotedRow {
                quoteHeaderPreview(quotedRow)
            }
            ZStack(alignment: .bottomLeading) {
                Text(effectiveBody.isEmpty ? "[附件]" : effectiveBody)
                    .font(CodegTheme.body)
                    .foregroundStyle(palette.userBubbleText)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 10)
                    .background(
                        palette.userBubble,
                        in: UnevenRoundedRectangle(
                            topLeadingRadius: 20,
                            bottomLeadingRadius: 20,
                            bottomTrailingRadius: 6,
                            topTrailingRadius: 20,
                            style: .continuous
                        )
                    )
                    .overlay(
                        UnevenRoundedRectangle(
                            topLeadingRadius: 20,
                            bottomLeadingRadius: 20,
                            bottomTrailingRadius: 6,
                            topTrailingRadius: 20,
                            style: .continuous
                        )
                        .stroke(palette.border, lineWidth: 0.5)
                    )
                    .contextMenu {
                        Button(action: onReplyTo) { Label("引用回复", systemImage: "arrowshape.turn.up.left") }
                        Button { onSelectText(effectiveBody) } label: { Label("自由选择文字", systemImage: "text.cursor") }
                        Button { UIPasteboard.general.string = effectiveBody } label: { Label("复制", systemImage: "doc.on.doc") }
                        Button { onShareText(effectiveBody) } label: { Label("分享", systemImage: "square.and.arrow.up") }
                    }

                let interrupted = row.status == "interrupted"
                let merged = row.data?["merged"]?.boolValue == true && !interrupted
                let received = !interrupted && (row.readAt != nil || merged)
                if received {
                    Text("👍")
                        .font(.system(size: 12))
                        .frame(width: 22, height: 22)
                        .background(palette.background, in: Circle())
                        .overlay(Circle().stroke(palette.border, lineWidth: 0.6))
                        .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
                        .offset(x: -8, y: 8)
                }
            }
            .padding(.bottom, (row.readAt != nil || row.data?["merged"]?.boolValue == true) ? 8 : 0)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 44)
    }

    // MARK: Assistant Reply Bubble (Left-aligned rich Markdown)

    private var replyBubble: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let quotedRow {
                quoteHeaderPreview(quotedRow)
            }
            VStack(alignment: .leading, spacing: 8) {
                if !effectiveBody.isEmpty {
                    MarkdownText(effectiveBody)
                } else if isStreamingThisRow {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini).tint(palette.accent)
                        Text("正在思考并组织回复…")
                            .font(CodegTheme.caption)
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                if isStreamingThisRow {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini).tint(palette.accent)
                        Text("正在回复…")
                            .font(CodegTheme.micro)
                            .foregroundStyle(palette.textSecondary)
                        Spacer()
                        Button(action: onCancelReply) {
                            Text("停止回复")
                                .font(CodegTheme.micro.weight(.semibold))
                                .foregroundStyle(palette.destructive)
                                .padding(.horizontal, 9)
                                .frame(height: 24)
                                .background(palette.destructive.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(CodegButtonStyle())
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(palette.border, lineWidth: 0.5))
            .contextMenu {
                if !effectiveBody.isEmpty {
                    Button(action: onReplyTo) { Label("引用回复", systemImage: "arrowshape.turn.up.left") }
                    Button { onSelectText(effectiveBody) } label: { Label("自由选择文字", systemImage: "text.cursor") }
                    Button {
                        UIPasteboard.general.string = effectiveBody
                        copied = true
                    } label: { Label("复制全文", systemImage: "doc.on.doc") }
                    if model.isTtsAvailable {
                        Button {
                            model.speak(effectiveBody, turnId: "pa-\(row.id)")
                        } label: { Label("朗读内容", systemImage: "speaker.wave.2") }
                    }
                    Button { onShareText(effectiveBody) } label: { Label("分享文本", systemImage: "square.and.arrow.up") }
                }
            }

            if showReplyActions && !effectiveBody.isEmpty && !isStreamingThisRow {
                HStack(spacing: 4) {
                    Button {
                        UIPasteboard.general.string = effectiveBody
                        copied = true
                        Task {
                            try? await Task.sleep(nanoseconds: 1_200_000_000)
                            copied = false
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            Text(copied ? "已复制" : "复制")
                        }
                        .font(CodegTheme.micro)
                        .foregroundStyle(copied ? palette.success : palette.textTertiary)
                        .padding(.horizontal, 7)
                        .frame(minHeight: 28)
                    }
                    .buttonStyle(CodegButtonStyle())

                    Button(action: onReplyTo) {
                        HStack(spacing: 3) {
                            Image(systemName: "arrowshape.turn.up.left")
                            Text("引用")
                        }
                        .font(CodegTheme.micro)
                        .foregroundStyle(palette.textTertiary)
                        .padding(.horizontal, 7)
                        .frame(minHeight: 28)
                    }
                    .buttonStyle(CodegButtonStyle())

                    Button { onSelectText(effectiveBody) } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "text.cursor")
                            Text("选词")
                        }
                        .font(CodegTheme.micro)
                        .foregroundStyle(palette.textTertiary)
                        .padding(.horizontal, 7)
                        .frame(minHeight: 28)
                    }
                    .buttonStyle(CodegButtonStyle())

                    TurnSpeakButton(
                        turnId: "pa-\(row.id)",
                        text: effectiveBody,
                        voiceUI: voiceUI
                    )

                    Spacer()

                    if let ts = shortTime(row.createdAt) {
                        Text(ts)
                            .font(CodegTheme.micro.monospacedDigit())
                            .foregroundStyle(palette.textTertiary)
                    }
                }
                .padding(.horizontal, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 24)
    }

    // MARK: Notice Card (Matches Screenshot 5 — Purple tinted header + expandable items)

    private var noticeCard: some View {
        let title = row.data?["title"]?.stringValue
            ?? row.data?["heading"]?.stringValue
            ?? (effectiveBody.isEmpty ? "提醒" : effectiveBody)
        let items = row.data?["items"]?.arrayValue ?? []
        let muted = row.status == "muted" || row.status == "dismissed" || row.data?["muted"]?.boolValue == true
        let visibleItems = noticeExpanded ? items : Array(items.prefix(3))
        let hiddenCount = max(0, items.count - visibleItems.count)
        let purple = Color(red: 0.62, green: 0.44, blue: 0.92)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "bell.badge")
                    .font(.system(size: 12, weight: .semibold))
                Text(items.isEmpty ? title : "\(title) · \(items.count) 条")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                if let ts = shortTime(row.createdAt) {
                    Text(ts)
                        .font(CodegTheme.micro.monospacedDigit())
                        .opacity(0.75)
                }
            }
            .foregroundStyle(purple)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(purple.opacity(0.14))

            if !visibleItems.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(visibleItems.enumerated()), id: \.offset) { idx, item in
                        let name = item["title"]?.stringValue ?? item["name"]?.stringValue ?? item["label"]?.stringValue ?? "条目 \(idx + 1)"
                        let subtitle = item["subtitle"]?.stringValue ?? item["since"]?.stringValue ?? item["detail"]?.stringValue
                        let path = item["path"]?.stringValue
                        let note = item["note"]?.stringValue ?? item["status"]?.stringValue
                        VStack(alignment: .leading, spacing: 3) {
                            Text(name)
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(palette.text)
                            if let subtitle, !subtitle.isEmpty {
                                Text(subtitle)
                                    .font(CodegTheme.caption)
                                    .foregroundStyle(palette.textSecondary)
                            }
                            if let path, !path.isEmpty {
                                Text(path)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(palette.textTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            if let note, !note.isEmpty {
                                Text(note)
                                    .font(CodegTheme.micro)
                                    .foregroundStyle(palette.textTertiary)
                            }
                        }
                        if idx < visibleItems.count - 1 {
                            Divider().overlay(palette.border.opacity(0.6))
                        }
                    }

                    if hiddenCount > 0 || (noticeExpanded && items.count > 3) {
                        HStack(spacing: 10) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    noticeExpanded.toggle()
                                }
                            } label: {
                                Text(noticeExpanded ? "收起" : "展开全部")
                                    .font(CodegTheme.caption.weight(.semibold))
                                    .foregroundStyle(palette.text)
                                    .padding(.horizontal, 12)
                                    .frame(height: 30)
                                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                            }
                            .buttonStyle(CodegButtonStyle())

                            if hiddenCount > 0 {
                                Text("还有 \(hiddenCount) 条")
                                    .font(CodegTheme.caption)
                                    .foregroundStyle(palette.textTertiary)
                            }
                        }
                    }
                }
                .padding(14)
            } else if !effectiveBody.isEmpty && effectiveBody != title {
                MarkdownText(effectiveBody)
                    .padding(14)
            }

            Divider().overlay(palette.border.opacity(0.7))

            HStack(spacing: 12) {
                if muted {
                    Label("已静音，此类不再提醒", systemImage: "bell.slash")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textTertiary)
                } else {
                    Button { onActNotice("dismiss") } label: {
                        Label("忽略", systemImage: "xmark.circle")
                            .font(CodegTheme.caption.weight(.medium))
                            .foregroundStyle(palette.textSecondary)
                    }
                    .buttonStyle(CodegButtonStyle())

                    Button { onActNotice("mute") } label: {
                        Label("此类不再提醒", systemImage: "bell.slash")
                            .font(CodegTheme.caption.weight(.medium))
                            .foregroundStyle(palette.textSecondary)
                    }
                    .buttonStyle(CodegButtonStyle())
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.6))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: Dispatch Card (Web-parity WorkCard — live state from dispatchesById + 主人原话 + 补充说明 + ↗ 查看执行会话)

    private var dispatchCard: some View {
        let title = liveDispatch?.title
            ?? row.data?["title"]?.stringValue
            ?? (row.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "派出任务" : row.body)
        let convId = resolvedConversationId ?? liveDispatch?.conversationId ?? row.data?["conversation_id"]?.intValue
        let agent = liveDispatch?.agentType ?? row.data?["agent_type"]?.stringValue
        // Authoritative live state: dispatchesById -> matching result row -> row data/status
        let resolvedState = (completedDispatchState
            ?? liveDispatch?.state
            ?? row.data?["state"]?.stringValue
            ?? row.status
            ?? "completed").lowercased()
        let isRunning = (resolvedState == "running" || resolvedState == "in_progress" || resolvedState == "queued")
            && completedDispatchState == nil
        let isFailed = resolvedState == "failed" || resolvedState == "error"
        let isCancelled = resolvedState == "cancelled" || resolvedState == "stopped"

        let handoff = row.data?["handoff"]?.objectValue
        let ownerWords = handoff?["owner"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? row.data?["owner_words"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let notesWords = handoff?["notes"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? row.data?["prompt"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let teal = Color(red: 0.14, green: 0.56, blue: 0.62)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if isRunning {
                    ProgressView().controlSize(.mini).tint(palette.accent)
                } else if isFailed {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.destructive)
                } else if isCancelled {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textTertiary)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.success)
                }
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .lineLimit(2)
                Spacer(minLength: 4)
                if let agent, !agent.isEmpty {
                    Text(model.agentDisplayName(agent))
                        .font(CodegTheme.micro.weight(.medium))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(palette.accentSoft, in: Capsule())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(teal.opacity(0.14))

            if (ownerWords?.isEmpty == false) || (notesWords?.isEmpty == false) {
                VStack(alignment: .leading, spacing: 8) {
                    if let ownerWords, !ownerWords.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("主人原话")
                                .font(CodegTheme.micro.weight(.medium))
                                .foregroundStyle(palette.textTertiary)
                            Text(ownerWords)
                                .font(.system(size: 13.5))
                                .foregroundStyle(palette.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if let notesWords, !notesWords.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("补充说明")
                                .font(CodegTheme.micro.weight(.medium))
                                .foregroundStyle(palette.textTertiary)
                            Text(notesWords)
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(handoffExpanded ? nil : 2)
                                .fixedSize(horizontal: false, vertical: true)
                            if notesWords.count > 44 {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        handoffExpanded.toggle()
                                    }
                                } label: {
                                    HStack(spacing: 3) {
                                        Text(handoffExpanded ? "收起" : "展开")
                                        Image(systemName: handoffExpanded ? "chevron.up" : "chevron.down")
                                            .font(.system(size: 9.5, weight: .semibold))
                                    }
                                    .font(CodegTheme.caption.weight(.medium))
                                    .foregroundStyle(palette.textSecondary)
                                    .padding(.top, 2)
                                }
                                .buttonStyle(CodegButtonStyle())
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }

            if let convId, convId > 0 {
                Divider().overlay(palette.border.opacity(0.65))
                HStack {
                    Button {
                        onOpenConversation(convId, title, agent)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("查看执行会话")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(palette.text)
                        .padding(.horizontal, 13)
                        .frame(height: 32)
                        .background(palette.surface, in: Capsule())
                        .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))
                    }
                    .buttonStyle(CodegButtonStyle())
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.6))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: Result Line (Web-parity compact centered pill: "✓ 工作汇报：新聊天 · 已完成")

    private var resultLineView: some View {
        let title = liveDispatch?.title
            ?? row.data?["title"]?.stringValue
            ?? "任务"
        let convId = resolvedConversationId ?? liveDispatch?.conversationId ?? row.data?["conversation_id"]?.intValue
        let agent = liveDispatch?.agentType ?? row.data?["agent_type"]?.stringValue
        let st = (row.data?["state"]?.stringValue ?? liveDispatch?.state ?? row.status ?? "completed").lowercased()
        let isFailed = st == "failed" || st == "error"
        let isCancelled = st == "cancelled" || st == "stopped"
        let stateLabel = isFailed ? "失败" : (isCancelled ? "已停止" : "已完成")
        let tint: Color = isFailed ? palette.destructive : (isCancelled ? palette.textTertiary : palette.success)
        let iconName = isFailed ? "exclamationmark.circle" : (isCancelled ? "stop.circle" : "checkmark.circle")

        return HStack {
            Spacer(minLength: 8)
            Button {
                if let convId, convId > 0 {
                    onOpenConversation(convId, title, agent)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: iconName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tint)
                    Text("工作汇报：\(title) · \(stateLabel)")
                        .font(CodegTheme.caption.weight(.medium))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .contentShape(Capsule())
            }
            .buttonStyle(CodegButtonStyle())
            .disabled(convId == nil)
            Spacer(minLength: 8)
        }
        .padding(.vertical, 2)
    }

    // MARK: Permission / Question Card

    private var permissionOrQuestionCard: some View {
        let reqId = row.refId ?? row.data?["request_id"]?.stringValue ?? ""
        let options = row.data?["options"]?.arrayValue ?? []
        let resolved = row.status == "resolved" || row.status == "answered" || row.status == "done"

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: row.kind == "permission" ? "shield.lefthalf.filled" : "questionmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.warning)
                Text(row.kind == "permission" ? "需要你的确认" : "助手向你确认")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.text)
                Spacer()
                if resolved {
                    Text("已处理")
                        .font(CodegTheme.micro.weight(.semibold))
                        .foregroundStyle(palette.success)
                }
            }
            if !effectiveBody.isEmpty {
                Text(effectiveBody)
                    .font(CodegTheme.secondary)
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !resolved && !options.isEmpty && !reqId.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(options.enumerated()), id: \.offset) { _, opt in
                        let optId = opt["option_id"]?.stringValue ?? opt["id"]?.stringValue ?? ""
                        let label = opt["name"]?.stringValue ?? opt["label"]?.stringValue ?? optId
                        if !optId.isEmpty {
                            Button {
                                onRespondPermission(reqId, optId)
                            } label: {
                                Text(label)
                                    .font(CodegTheme.caption.weight(.semibold))
                                    .foregroundStyle(palette.accentForeground)
                                    .padding(.horizontal, 12)
                                    .frame(height: 32)
                                    .background(palette.accent, in: Capsule())
                            }
                            .buttonStyle(CodegButtonStyle())
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(palette.warning.opacity(0.45), lineWidth: 0.7))
    }

    // MARK: Marker Pill

    private var markerPill: some View {
        HStack {
            Spacer()
            Text(effectiveBody.isEmpty ? "会话分段" : effectiveBody)
                .font(CodegTheme.micro)
                .foregroundStyle(palette.textTertiary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(palette.surface, in: Capsule())
                .overlay(Capsule().stroke(palette.border.opacity(0.6), lineWidth: 0.5))
            Spacer()
        }
        .padding(.vertical, 2)
    }

    private func quoteHeaderPreview(_ target: PATimelineRow) -> some View {
        HStack(spacing: 6) {
            Capsule()
                .fill(palette.accent)
                .frame(width: 2.5, height: 14)
            Text(CodegPlainText.cleanSummary(target.body, maxChars: 60))
                .font(CodegTheme.micro)
                .foregroundStyle(palette.textTertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(palette.surface, in: Capsule())
    }

    private func shortTime(_ iso: String) -> String? {
        guard let date = ChineseTime.parseDate(iso) else { return nil }
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df.string(from: date)
    }
}

// MARK: - Dedicated Personal Agent Instant Composer (Pure IM — Zero Folder/Model/KS/Mode Clutter)

private struct PersonalAgentComposerBar: View {
    @ObservedObject var session: PersonalAgentSession
    @ObservedObject var voiceUI: VoiceUIState
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Binding var replyToRow: PATimelineRow?

    @State private var text = ""
    @State private var isFocused = false
    @State private var inputHeight: CGFloat = 34
    @State private var attachments: [PromptAttachment] = []
    @State private var showAttachSheet = false
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var uploadCount = 0
    @State private var previewAttachment: PromptAttachment?
    @State private var speechBase = ""
    @State private var applySpeech = false
    @State private var speechLiveDraftTail = ""
    @State private var morphDimmedSuffixCount = 0
    @State private var morphHighlightIndex: Int? = nil
    @State private var morphTask: Task<Void, Never>?
    @State private var pulse = false

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Always enabled whenever there is text or attachment — Personal Agent accepts messages anytime!
    private var canSend: Bool {
        uploadCount == 0 && (!trimmed.isEmpty || !attachments.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if voiceUI.isRecording {
                HStack(spacing: 8) {
                    Circle()
                        .fill(palette.destructive)
                        .frame(width: 7, height: 7)
                        .opacity(reduceMotion || !pulse ? 1 : 0.35)
                    Text("正在听写… 再次点击波形停止")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.destructive)
                }
                .padding(.horizontal, 4)
                .onAppear { pulse = true }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: pulse)
            } else if voiceUI.isStoppingSpeech {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(palette.accent)
                    Text("正在完成语音转写…")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                .padding(.horizontal, 4)
            } else if voiceUI.isPolishingSpeech {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(palette.accent)
                    Text("正在整理排版语音内容…")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.accent)
                }
                .padding(.horizontal, 4)
            }

            if uploadCount > 0 {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(palette.accent)
                    Text("正在上传附件…")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                .padding(.horizontal, 4)
            }

            VStack(alignment: .leading, spacing: 8) {
                if let replyToRow {
                    HStack(spacing: 8) {
                        Capsule()
                            .fill(palette.accent)
                            .frame(width: 3)
                            .frame(minHeight: 24, maxHeight: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("引用消息")
                                .font(CodegTheme.micro.weight(.semibold))
                                .foregroundStyle(palette.accent)
                            Text(CodegPlainText.cleanSummary(replyToRow.body, maxChars: 120))
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 4)
                        Button {
                            self.replyToRow = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(palette.textTertiary)
                                .frame(width: 24, height: 24)
                                .background(palette.surface, in: Circle())
                        }
                        .buttonStyle(CodegButtonStyle())
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                }

                if !attachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(attachments) { item in
                                attachmentChip(item)
                            }
                        }
                    }
                }

                PasteableTextView(
                    text: $text,
                    isFocused: $isFocused,
                    measuredHeight: $inputHeight,
                    placeholder: session.isTurnActive
                        ? "\(session.displayName) 正在处理，你的消息会排在后面"
                        : "随时向\(session.displayName)发话…",
                    textColor: UIColor(palette.text),
                    placeholderColor: UIColor(palette.textTertiary),
                    tintColor: UIColor(palette.accent),
                    dimmedSuffixCount: activeDimmedSuffixCount,
                    highlightCharIndex: morphHighlightIndex,
                    onPastePayloads: { payloads in
                        uploadPasted(payloads)
                    }
                )
                .frame(height: inputHeight)
                .padding(.horizontal, 2)

                HStack(spacing: 8) {
                    Button {
                        showAttachSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.text)
                            .frame(width: 36, height: 36)
                            .background(palette.elevated, in: Circle())
                    }
                    .buttonStyle(CodegButtonStyle())
                    .accessibilityLabel("添加附件")

                    Spacer(minLength: 4)

                    if voiceUI.isPolishingSpeech {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(palette.accent)
                            .frame(width: 36, height: 36)
                            .background(palette.accentSoft, in: Circle())
                            .accessibilityLabel("正在精炼语音文字")
                    } else if let polished = voiceUI.polishedSpeechCandidate, !polished.isEmpty {
                        Button {
                            applySpeech = false
                            let currentTail = text.hasPrefix(speechBase) ? String(text.dropFirst(speechBase.count)) : text
                            let basePrefix = text.hasPrefix(speechBase) ? speechBase : ""
                            model.clearPolishedSpeechCandidate()
                            runCharacterMorph(from: currentTail, to: polished, prefix: basePrefix)
                        } label: {
                            Image(systemName: "sparkles")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(palette.accent)
                                .frame(width: 36, height: 36)
                                .background(palette.accentSoft, in: Circle())
                                .overlay(Circle().stroke(palette.accent.opacity(0.45), lineWidth: 0.8))
                        }
                        .buttonStyle(CodegButtonStyle())
                        .accessibilityLabel("替换为精炼后的语音文字")
                    }

                    if model.isSpeechInputAvailable || voiceUI.isRecording {
                        VoiceWaveformButton(isRecording: voiceUI.isRecording) {
                            toggleSpeech()
                        }
                    }

                    // Always-on Send button — Personal Agent never blocks you while replying!
                    Button(action: sendNow) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(palette.sendForeground)
                            .frame(width: 36, height: 36)
                            .background(palette.sendBackground, in: Circle())
                            .opacity(canSend ? 1 : 0.28)
                    }
                    .buttonStyle(CodegButtonStyle())
                    .disabled(!canSend)
                    .accessibilityLabel("发送")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 10)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(palette.borderStrong, lineWidth: 0.6)
            )
        }
        .onChange(of: voiceUI.speechTranscript) { _, transcript in
            guard applySpeech else { return }
            if voiceUI.isSpeechDraftUnrevised {
                speechLiveDraftTail = transcript
                text = speechBase + transcript
            }
        }
        .onChange(of: voiceUI.speechFinalRevisionToken) { _, _ in
            guard applySpeech else { return }
            let target = voiceUI.speechTranscript
            let oldDraft = speechLiveDraftTail
            applySpeech = false
            speechLiveDraftTail = ""
            runCharacterMorph(from: oldDraft, to: target, prefix: speechBase)
        }
        .onChange(of: model.pendingInsertText) { _, insertion in
            guard let insertion, !insertion.isEmpty else { return }
            model.pendingInsertText = nil
            text = text.isEmpty ? insertion : (text + "\n" + insertion)
            isFocused = true
        }
        .sheet(isPresented: $showAttachSheet) {
            AttachmentPickerSheet(
                workspacePath: session.snapshot?.agent?.workdir,
                workspaceName: session.displayName,
                onPickPhotos: { showPhotoPicker = true },
                onPickFiles: { showFileImporter = true },
                onPasteClipboard: { pasteClipboardImage() },
                onAttachWorkspaceFiles: { picked in
                    attachments.append(contentsOf: picked)
                },
                onImportInboxItem: { item in
                    Task {
                        uploadCount += 1
                        defer { uploadCount -= 1 }
                        if let att = await model.importInboxItem(item) {
                            attachments.append(att)
                        }
                    }
                }
            )
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, maxSelectionCount: 6, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { await loadPhotos(items) }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            importFiles(result)
        }
        .fullScreenCover(item: $previewAttachment) { item in
            if let data = item.previewData, let img = UIImage(data: data) {
                ImageAttachmentLightbox(
                    image: img,
                    title: item.name,
                    onEditImage: { edited in
                        replaceEdited(item, with: edited)
                    },
                    onClose: { previewAttachment = nil }
                )
            }
        }
    }

    private func sendNow() {
        guard canSend else { return }
        applySpeech = false
        if voiceUI.isRecording { model.stopSpeech() }
        model.clearPolishedSpeechCandidate()
        let body = trimmed
        let files = attachments
        let targetReply = replyToRow?.id
        text = ""
        attachments = []
        replyToRow = nil
        speechBase = ""
        isFocused = false
        Task { await session.send(text: body, attachments: files, replyTo: targetReply) }
    }

    private var activeDimmedSuffixCount: Int {
        if morphDimmedSuffixCount > 0 { return morphDimmedSuffixCount }
        if applySpeech && voiceUI.isSpeechDraftUnrevised {
            return max(0, text.count - speechBase.count)
        }
        return 0
    }

    private func runCharacterMorph(from oldTail: String, to newTail: String, prefix: String) {
        morphTask?.cancel()
        morphTask = nil
        if reduceMotion || newTail.isEmpty {
            text = prefix + newTail
            morphDimmedSuffixCount = 0
            morphHighlightIndex = nil
            return
        }
        let targetChars = Array(newTail)
        let oldChars = Array(oldTail)
        let total = targetChars.count
        let stepSize = max(1, total / 24)
        morphTask = Task { @MainActor in
            var revealed = 0
            while revealed < total {
                if Task.isCancelled { return }
                revealed = min(total, revealed + stepSize)
                let committedPart = String(targetChars[0..<revealed])
                let remainingDraft = revealed < oldChars.count ? String(oldChars[revealed..<oldChars.count]) : ""
                text = prefix + committedPart + remainingDraft
                morphDimmedSuffixCount = remainingDraft.count
                morphHighlightIndex = prefix.count + revealed - 1
                try? await Task.sleep(nanoseconds: 22_000_000)
            }
            if !Task.isCancelled {
                text = prefix + newTail
                morphDimmedSuffixCount = 0
                morphHighlightIndex = nil
            }
        }
    }

    private func toggleSpeech() {
        morphTask?.cancel()
        morphTask = nil
        morphDimmedSuffixCount = 0
        morphHighlightIndex = nil
        if voiceUI.isRecording {
            model.stopSpeech()
        } else {
            speechBase = text.isEmpty ? "" : (text.hasSuffix(" ") || text.hasSuffix("\n") ? text : text + " ")
            speechLiveDraftTail = ""
            applySpeech = true
            model.startSpeech(sessionId: nil)
        }
    }

    @ViewBuilder
    private func attachmentChip(_ item: PromptAttachment) -> some View {
        if item.isImage, let data = item.previewData, let thumb = UIImage(data: data) {
            ZStack(alignment: .topTrailing) {
                Button { previewAttachment = item } label: {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(CodegButtonStyle())

                Button { attachments.removeAll { $0.id == item.id } } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 18, height: 18)
                        .background(Color.black.opacity(0.72), in: Circle())
                }
                .offset(x: 4, y: -4)
            }
            .padding(.top, 4)
            .padding(.trailing, 4)
        } else {
            HStack(spacing: 6) {
                Image(systemName: "doc.text")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.accent)
                Text(item.name)
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                    .frame(maxWidth: 120, alignment: .leading)
                Button { attachments.removeAll { $0.id == item.id } } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(palette.textTertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.5))
        }
    }

    private func uploadPasted(_ payloads: [PastedPayload]) {
        Task {
            for p in payloads {
                uploadCount += 1
                defer { uploadCount -= 1 }
                if let att = await model.uploadAttachment(data: p.data, fileName: p.fileName, mimeType: p.mimeType) {
                    attachments.append(att)
                }
            }
        }
    }

    private func pasteClipboardImage() {
        guard let image = UIPasteboard.general.image,
              let data = image.jpegData(compressionQuality: 0.88) else { return }
        Task {
            uploadCount += 1
            defer { uploadCount -= 1 }
            if let att = await model.uploadAttachment(data: data, fileName: "clipboard-\(UUID().uuidString.prefix(6)).jpg", mimeType: "image/jpeg") {
                attachments.append(att)
            }
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            uploadCount += 1
            defer { uploadCount -= 1 }
            if let data = try? await item.loadTransferable(type: Data.self), !data.isEmpty {
                if let att = await model.uploadAttachment(data: data, fileName: "photo-\(UUID().uuidString.prefix(6)).jpg", mimeType: "image/jpeg") {
                    attachments.append(att)
                }
            }
        }
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        Task {
            for url in urls {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url), !data.isEmpty else { continue }
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                uploadCount += 1
                defer { uploadCount -= 1 }
                if let att = await model.uploadAttachment(data: data, fileName: url.lastPathComponent, mimeType: mime) {
                    attachments.append(att)
                }
            }
        }
    }

    private func replaceEdited(_ original: PromptAttachment, with edited: UIImage) {
        guard let data = edited.jpegData(compressionQuality: 0.9) else { return }
        Task {
            uploadCount += 1
            defer { uploadCount -= 1 }
            if let uploaded = await model.uploadAttachment(data: data, fileName: "edited-\(original.name).jpg", mimeType: "image/jpeg") {
                if let idx = attachments.firstIndex(where: { $0.id == original.id }) {
                    attachments[idx] = uploaded
                }
                previewAttachment = uploaded
            }
        }
    }
}

// MARK: - New Personal Bot Sheet

struct NewPersonalBotSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    var onCreated: (Int?) -> Void

    @State private var name = ""
    @State private var persona = ""
    @State private var useSameAsBrain = true
    @State private var customAgentType = "grok"
    @State private var creating = false
    @State private var error: String?

    private var enabledAgents: [AcpAgentInfo] {
        model.agents.filter(\.enabled).sorted { $0.sortOrder < $1.sortOrder }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    heroHeader
                    formFields
                    if let error {
                        Text(error)
                            .font(CodegTheme.caption)
                            .foregroundStyle(palette.destructive)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    createButton
                }
                .padding(16)
            }
            .background(palette.sheetBackground.ignoresSafeArea())
            .navigationTitle("新建个人助手")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var heroHeader: some View {
        VStack(spacing: 10) {
            PersonalAgentAvatarView(
                avatar: PABotAvatar(kind: "face", color: "sky"),
                name: name.isEmpty ? "新助手" : name,
                isPrimary: false,
                size: 64
            )
            Text("创建专属个人助手")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(palette.text)
            Text("每个助手拥有独立的工作区、记忆、例程与对话时间线，随时发话、后台静默处理。")
                .font(CodegTheme.caption)
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 8)
    }

    private var formFields: some View {
        VStack(alignment: .leading, spacing: 14) {
            fieldSection("助手名称") {
                TextField("例如：代码审查助手、日报助手", text: $name)
                    .font(.system(size: 15))
                    .foregroundStyle(palette.text)
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))
            }

            fieldSection("职责 / 人设描述（可选）") {
                TextEditor(text: $persona)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.text)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 88)
                    .padding(10)
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))
            }

            fieldSection("执行引擎") {
                engineSelector
            }
        }
    }

    private var engineSelector: some View {
        VStack(spacing: 8) {
            engineOption(
                title: "与主助手相同（推荐）",
                subtitle: "自动继承主个人助手的模型与底层引擎配置",
                selected: useSameAsBrain
            ) {
                useSameAsBrain = true
            }

            engineOption(
                title: "自定义智能体",
                subtitle: "为该助手指定独立的底层智能体",
                selected: !useSameAsBrain
            ) {
                useSameAsBrain = false
                if let first = enabledAgents.first {
                    customAgentType = first.agentType
                }
            }

            if !useSameAsBrain && !enabledAgents.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(enabledAgents) { agent in
                            agentChip(agent)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func agentChip(_ agent: AcpAgentInfo) -> some View {
        let picked = customAgentType == agent.agentType
        return Button {
            customAgentType = agent.agentType
        } label: {
            Text(model.agentDisplayName(agent.agentType))
                .font(CodegTheme.caption.weight(picked ? .semibold : .medium))
                .foregroundStyle(picked ? palette.accentForeground : palette.text)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(picked ? palette.accent : palette.elevated, in: Capsule())
                .overlay(Capsule().stroke(picked ? Color.clear : palette.border, lineWidth: 0.5))
        }
        .buttonStyle(CodegButtonStyle())
    }

    private var createButton: some View {
        let isEmptyName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Button {
            Task { await createNow() }
        } label: {
            HStack(spacing: 8) {
                if creating {
                    ProgressView().controlSize(.small).tint(palette.accentForeground)
                }
                Text(creating ? "正在创建…" : "创建并进入对话")
                    .font(.system(size: 15.5, weight: .semibold))
            }
            .foregroundStyle(palette.accentForeground)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(palette.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(CodegButtonStyle())
        .disabled(creating || isEmptyName)
        .opacity(isEmptyName ? 0.5 : 1)
    }

    private func fieldSection<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(CodegTheme.caption.weight(.semibold))
                .foregroundStyle(palette.textSecondary)
            content()
        }
    }

    private func engineOption(title: String, subtitle: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17))
                    .foregroundStyle(selected ? palette.accent : palette.textTertiary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.text)
                    Text(subtitle)
                        .font(CodegTheme.micro)
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
            }
            .padding(12)
            .background(selected ? palette.accentSoft : palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(selected ? palette.accent.opacity(0.45) : palette.border, lineWidth: 0.6))
        }
        .buttonStyle(CodegButtonStyle())
    }

    private func createNow() async {
        guard let client = model.apiClient else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        creating = true
        error = nil
        defer { creating = false }
        do {
            let made = try await client.createPersonalAgentBot(
                name: trimmedName,
                persona: persona,
                workAgentType: useSameAsBrain ? nil : customAgentType
            )
            await model.refreshPersonalBots()
            dismiss()
            onCreated(made.bot?.id)
        } catch let api as CodegAPIError {
            error = api.message
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Personal Agent History Search Sheet

struct PersonalAgentSearchSheet: View {
    @ObservedObject var session: PersonalAgentSession
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    var onJumpToRow: (Int) -> Void

    @State private var query = ""
    @State private var hits: [PAHistoryHit] = []
    @State private var searching = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(palette.textTertiary)
                    TextField("搜索与 \(session.displayName) 的历史对话…", text: $query)
                        .font(.system(size: 14.5))
                        .foregroundStyle(palette.text)
                        .submitLabel(.search)
                        .onSubmit { Task { await runSearch() } }
                    if searching {
                        ProgressView().controlSize(.mini).tint(palette.accent)
                    } else if !query.isEmpty {
                        Button("搜索") { Task { await runSearch() } }
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.accent)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))
                .padding(14)

                Divider().overlay(palette.border)

                if hits.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "text.magnifyingglass")
                            .font(.system(size: 28))
                            .foregroundStyle(palette.textTertiary)
                        Text(query.isEmpty ? "输入关键词搜索历史消息" : "没有找到匹配结果")
                            .font(CodegTheme.secondary)
                            .foregroundStyle(palette.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(hits) { hit in
                                Button {
                                    onJumpToRow(hit.rowId)
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(hit.kind == "owner" ? "你" : session.displayName)
                                                .font(CodegTheme.micro.weight(.semibold))
                                                .foregroundStyle(hit.kind == "owner" ? palette.accent : palette.textSecondary)
                                            Spacer()
                                            Text(hit.createdAt.prefix(16).replacingOccurrences(of: "T", with: " "))
                                                .font(CodegTheme.micro.monospacedDigit())
                                                .foregroundStyle(palette.textTertiary)
                                        }
                                        Text(hit.snippet)
                                            .font(CodegTheme.caption)
                                            .foregroundStyle(palette.text)
                                            .lineLimit(3)
                                            .multilineTextAlignment(.leading)
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                                }
                                .buttonStyle(CodegButtonStyle())
                            }
                        }
                        .padding(14)
                    }
                }
            }
            .background(palette.sheetBackground.ignoresSafeArea())
            .navigationTitle("搜索记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let client = model.apiClient else { return }
        searching = true
        defer { searching = false }
        if let res = try? await client.searchPersonalAgentHistory(botId: session.botId, query: q) {
            hits = res.hits
        }
    }
}

// MARK: - Modal Sub-Session Preview Sheet (Top-Right "进入子会话")

struct PASessionPreviewRequest: Identifiable {
    let id = UUID()
    let conversationId: Int
    let title: String?
    let agentType: String?
}

struct PersonalAgentSessionPreviewSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    let conversationId: Int
    let initialTitle: String?
    let initialAgentType: String?
    var onEnterConversation: (Int) -> Void

    @State private var detail: DbConversationDetail?
    @State private var loading = true
    @State private var error: String?
    @State private var galleryPayload: ImageGalleryPayload?
    @State private var selectingTextItem: ShareTextItem?

    private var displayTitle: String {
        let raw = detail?.summary.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? initialTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
        return raw.isEmpty ? "会话 #\(conversationId)" : raw
    }

    private var agentLabel: String? {
        let raw = detail?.summary.agentType ?? initialAgentType ?? ""
        return raw.isEmpty ? nil : model.agentDisplayName(raw)
    }

    var body: some View {
        NavigationStack {
            Group {
                if loading && detail == nil {
                    VStack(spacing: 10) {
                        ProgressView().tint(palette.accent)
                        Text("正在加载执行会话 #\(conversationId)…")
                            .font(CodegTheme.secondary)
                            .foregroundStyle(palette.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error, detail == nil {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 28))
                            .foregroundStyle(palette.warning)
                        Text(error)
                            .font(CodegTheme.secondary)
                            .foregroundStyle(palette.textSecondary)
                            .multilineTextAlignment(.center)
                        Button("重试") {
                            Task { await loadDetail() }
                        }
                        .font(CodegTheme.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let turns = detail?.turns ?? []
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 16) {
                                // Session summary strip
                                HStack(spacing: 8) {
                                    if let agentLabel {
                                        Text(agentLabel)
                                            .font(CodegTheme.micro.weight(.semibold))
                                            .foregroundStyle(palette.accent)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(palette.accentSoft, in: Capsule())
                                    }
                                    if let modelName = detail?.summary.model, !modelName.isEmpty {
                                        Text(modelName)
                                            .font(CodegTheme.micro)
                                            .foregroundStyle(palette.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if detail?.summary.status == "in_progress" {
                                        HStack(spacing: 5) {
                                            ProgressView().controlSize(.mini).tint(palette.accent)
                                            Text("运行中")
                                                .font(CodegTheme.micro.weight(.semibold))
                                                .foregroundStyle(palette.accent)
                                        }
                                    } else {
                                        Text("#\(conversationId)")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(palette.textTertiary)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))

                                if turns.isEmpty {
                                    Text("该会话暂无消息记录")
                                        .font(CodegTheme.secondary)
                                        .foregroundStyle(palette.textTertiary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 40)
                                } else {
                                    ForEach(turns) { turn in
                                        TurnView(turn: turn)
                                            .id(turn.id)
                                    }
                                }

                                Color.clear.frame(height: 1).id("preview-bottom")
                            }
                            .padding(14)
                        }
                        .refreshable {
                            await loadDetail()
                        }
                        .onChange(of: turns.count) { oldCount, newCount in
                            if oldCount == 0 && newCount > 0 {
                                proxy.scrollTo("preview-bottom", anchor: .bottom)
                            }
                        }
                    }
                    .environment(\.messageActions, MessageInteractionActions(
                        onQuote: nil,
                        onAsk: nil,
                        onSelectText: { txt in selectingTextItem = ShareTextItem(text: txt) },
                        onOpenFile: nil,
                        onOpenImages: { payload in galleryPayload = payload }
                    ))
                }
            }
            .background(palette.background.ignoresSafeArea())
            .navigationTitle(displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                        onEnterConversation(conversationId)
                    } label: {
                        HStack(spacing: 4) {
                            Text("进入子会话")
                                .font(.system(size: 14, weight: .semibold))
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(palette.accent)
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task {
            await loadDetail()
            while !Task.isCancelled {
                guard detail?.summary.status == "in_progress" else { break }
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if Task.isCancelled { break }
                await loadDetail()
            }
        }
        .sheet(item: $selectingTextItem) { item in
            TextSelectionToolSheet(rawText: item.text, onQuote: { _ in }, onAskSubmit: { _, _ in })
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
                    onClose: { galleryPayload = nil }
                )
            }
        }
    }

    private func loadDetail() async {
        guard let client = model.apiClient else {
            loading = false
            error = "尚未连接服务器"
            return
        }
        if detail == nil { loading = true }
        error = nil
        defer { loading = false }
        do {
            let loaded = try await client.getFolderConversation(conversationId: conversationId, tailTurns: 60)
            detail = loaded
        } catch let api as CodegAPIError {
            error = api.message
        } catch {
            self.error = error.localizedDescription
        }
    }
}
