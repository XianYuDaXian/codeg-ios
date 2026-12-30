import SwiftUI
import UIKit

struct LiveOverviewGroup: Identifiable, Equatable {
    let primary: LiveActivitySnapshot
    let isOrphanSubagent: Bool
    let orphanParentId: Int?
    let children: [LiveActivitySnapshot]

    var id: String { primary.id }
}

enum LiveOverviewGrouping {
    /// Groups child-conversation subagent snapshots directly beneath their active parent session on the same server.
    static func build(
        items: [LiveActivitySnapshot],
        parentLookup: (LiveActivitySnapshot) -> Int?
    ) -> [LiveOverviewGroup] {
        struct ServerConvKey: Hashable {
            let serverId: UUID
            let conversationId: Int
        }

        var parentByKey: [String: Int] = [:]
        var activeByServerConv: [ServerConvKey: LiveActivitySnapshot] = [:]
        for item in items {
            if let cid = item.conversationId {
                activeByServerConv[ServerConvKey(serverId: item.serverId, conversationId: cid)] = item
            }
            if let pid = parentLookup(item), pid != item.conversationId {
                parentByKey[item.key] = pid
            }
        }

        var childrenByParentKey: [String: [LiveActivitySnapshot]] = [:]
        var attachedChildKeys: Set<String> = []
        for item in items {
            guard let pid = parentByKey[item.key],
                  let parent = activeByServerConv[ServerConvKey(serverId: item.serverId, conversationId: pid)] else {
                continue
            }
            childrenByParentKey[parent.key, default: []].append(item)
            attachedChildKeys.insert(item.key)
        }

        var groups: [LiveOverviewGroup] = []
        for item in items where !attachedChildKeys.contains(item.key) {
            let pid = parentByKey[item.key]
            groups.append(LiveOverviewGroup(
                primary: item,
                isOrphanSubagent: pid != nil,
                orphanParentId: pid,
                children: childrenByParentKey[item.key] ?? []
            ))
        }
        return groups
    }
}

struct LiveOverviewView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var voiceUI: VoiceUIState
    @Environment(\.codegPalette) private var palette

    @ObservedObject var board: OverviewBoard
    var onClose: () -> Void
    var onNewChat: () -> Void
    var onOpenPersonalAgent: (Int?) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settings = OverviewPreferences.load(UserDefaults.standard.data(forKey: OverviewPreferences.storageKey) ?? Data())
    @State private var showSettings = false
    @State private var layoutRevision = 0
    @State private var preview = OverviewPreviewState()
    @State private var sourceAnchor: OverviewCardAnchor = .zero
    @State private var returnAnchor: OverviewCardAnchor = .zero
    @State private var openTileSnapshot: UIView?
    @State private var boardKeyboardLift: CGFloat = 0
    @State private var flightID = UUID()
    @State private var flightKey: String?
    @State private var returning = false
    @State private var dismissRequestCount = 0
    @State private var scrollTarget = OverviewScrollTarget()
    @State private var selectedServerId: UUID? = nil
    @State private var drafts: [String: String] = [:]
    @State private var voiceTargetKey: String? = nil
    @State private var voiceBaseText: String = ""
    @State private var voiceID: UUID?
    @State private var voiceVersions: [String: SpeechVersions] = [:]
    @State private var busySendingKeys: Set<String> = []
    @State private var busyStoppingKeys: Set<String> = []
    @State private var cardFeedback: [String: (text: String, isError: Bool)] = [:]
    @FocusState private var focusedCardKey: String?

    private var serverBuckets: [(id: UUID, name: String, count: Int)] {
        var counts: [UUID: (name: String, count: Int)] = [:]
        for item in board.nodes.map(\.item) {
            let fallback = model.servers.first { $0.id == item.serverId }?.name ?? "服务器"
            let label = item.serverName.isEmpty ? fallback : item.serverName
            counts[item.serverId] = (label, (counts[item.serverId]?.count ?? 0) + 1)
        }
        let orderedServers = model.displayServers.compactMap { server -> (UUID, String, Int)? in
            guard let entry = counts[server.id] else { return nil }
            return (server.id, entry.name, entry.count)
        }
        if orderedServers.count == counts.count { return orderedServers }
        let existingIds = Set(orderedServers.map(\.0))
        let extras = counts.filter { !existingIds.contains($0.key) }.map { ($0.key, $0.value.name, $0.value.count) }
        return orderedServers + extras.sorted { $0.1 < $1.1 }
    }

    private var filteredNodes: [OverviewNode] {
        guard let selectedServerId else { return board.nodes }
        return board.nodes.filter { $0.item.serverId == selectedServerId }
    }

    var body: some View {
        contentArea
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .overlay(alignment: .top) { topHeader }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
        .environment(\.overviewPreferences, settings)
        .coordinateSpace(name: "overview-page")
        .allowsHitTesting(flightKey == nil || returning)
        .accessibilityHidden(flightKey != nil && !returning)
        .overlay { previewLayer }
        .onChange(of: preview.selected) { _, key in
            if key == nil {
                flightKey = nil
                returning = false
                openTileSnapshot = nil
            }
        }
        .task(id: flightKey == nil ? filteredNodes.map(\.id) : []) {
            guard flightKey == nil else { return }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            await model.prefetchOverview(filteredNodes)
        }
        .sheet(isPresented: $showSettings) {
            OverviewSettings(settings: $settings) { layoutRevision += 1 }
        }
        .onChange(of: settings) { _, value in
            if let encoded = try? JSONEncoder().encode(value) { UserDefaults.standard.set(encoded, forKey: OverviewPreferences.storageKey) }
        }
        .onAppear { drafts = board.drafts }
        .background {
            ForEach(model.displayServers, id: \.id) { server in
                Color.clear.task(id: model.activeServerId) {
                    while !Task.isCancelled {
                        await model.refreshOverviewAssistants(server: server.id)
                        do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    }
                }
            }
        }
        .onDisappear {
            board.drafts = drafts
            if let key = voiceTargetKey { releaseVoice(key) }
        }
        .onChange(of: voiceUI.speechTranscript) { _, transcript in
            guard let key = voiceTargetKey, voiceID == voiceUI.recordingID else { return }
            withAnimation(voiceAnimation) { drafts[key] = mergeVoiceText(base: voiceBaseText, addition: transcript) }
        }
        .onChange(of: voiceUI.polishedSpeechCandidate) { _, candidate in
            guard let key = voiceTargetKey, voiceID == voiceUI.recordingID, let candidate, !candidate.isEmpty else { return }
            let original = mergeVoiceText(base: voiceBaseText, addition: voiceUI.speechTranscript)
            let polished = mergeVoiceText(base: voiceBaseText, addition: candidate)
            guard polished != original else { voiceTargetKey = nil; return }
            guard drafts[key] == original else { return }
            withAnimation(voiceAnimation) {
                voiceVersions[key] = SpeechVersions(original: original, polished: polished)
                drafts[key] = polished
                voiceTargetKey = nil
            }
        }
        .onChange(of: voiceUI.speechError) { _, error in
            guard let key = voiceTargetKey, voiceID == voiceUI.recordingID, let error, !error.isEmpty else { return }
            showFeedback(error, isError: true, for: key)
            model.clearSpeechError()
            voiceTargetKey = nil
        }
        .onChange(of: voiceUI.recordingID) { _, id in
            if id != voiceID { voiceTargetKey = nil }
        }
        .onChange(of: board.nodes.map(\.id)) { _, ids in
            preview.retain(Set(ids))
            voiceVersions = voiceVersions.filter { ids.contains($0.key) }
            if let key = voiceTargetKey, !ids.contains(key) { releaseVoice(key) }
            if filteredNodes.isEmpty { selectedServerId = nil }
        }
    }

    private var topHeader: some View {
        HStack(spacing: 9) {
            Text("全览")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(palette.text)
                .padding(.horizontal, 10).frame(height: 32)
                .background(palette.background.opacity(0.86), in: Capsule())
                .fixedSize()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(serverBuckets, id: \.id) { bucket in
                        filterPill(title: bucket.name, count: bucket.count, selected: selectedServerId == bucket.id) {
                            selectedServerId = selectedServerId == bucket.id ? nil : bucket.id
                        }
                    }
                }
                .background(DisableScrollsToTop())
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .frame(height: 38)
            Button { showSettings = true } label: {
                Image(systemName: "gearshape").font(.system(size: 16, weight: .medium))
                    .foregroundStyle(palette.text).frame(width: 34, height: 34)
                    .background(palette.surface.opacity(0.95), in: Circle())
                    .overlay(Circle().stroke(palette.borderStrong, lineWidth: 0.5))
                    .frame(width: 44, height: 44).contentShape(Circle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("全览设置")
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .frame(width: 34, height: 34)
                    .background(palette.surface.opacity(0.95), in: Circle())
                    .overlay(Circle().stroke(palette.borderStrong, lineWidth: 0.5))
                    .frame(width: 44, height: 44).contentShape(Circle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("关闭全览")
        }
        .padding(.horizontal, 10)
    }

    private func filterPill(title: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                Text("\(count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        selected ? palette.accentForeground.opacity(0.22) : palette.muted,
                        in: Capsule()
                    )
            }
            .foregroundStyle(selected ? palette.accentForeground : palette.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(selected ? palette.accent : palette.surface, in: Capsule())
            .overlay(
                Capsule().stroke(selected ? Color.clear : palette.border, lineWidth: 0.5)
            )
        }
        .buttonStyle(CodegButtonStyle())
    }

    @ViewBuilder private var contentArea: some View {
        if filteredNodes.isEmpty {
            emptyState
        } else {
            OverviewCanvas(board: board, nodes: filteredNodes, layoutRevision: layoutRevision, openPreview: openPreview, focused: focusedCardKey, keyboardLift: $boardKeyboardLift, close: { node in
                releaseVoice(node.id)
                drafts[node.id] = nil
                board.close(node)
            }) { node, open in
                overviewCard(node, open: open)
            }
        }
    }

    private func overviewCard(_ node: OverviewNode, open: @escaping () -> Void) -> some View {
        Group {
            if let bot = node.assistant {
                AssistantOverviewTile(node: node, initial: bot, open: open)
            } else {
                OverviewNodeBody(node: node, expanded: false, open: open) { item in
                    cardView(for: item, node: node, expanded: false, open: open)
                }
            }
        }
    }

    private func openPreview(_ node: OverviewNode, anchor: OverviewCardAnchor) {
        guard (flightKey == nil || returning), board.nodes.contains(where: { $0 === node }) else { return }
        if let bot = node.assistant {
            if node.item.serverId == model.activeServerId { onOpenPersonalAgent(bot.apiBotId) }
            else { model.queueOpen(sessionId: node.item.sessionId, serverId: node.item.serverId.uuidString) }
            return
        }
        // Capture the already-rendered card (including L-grips and exact text) before any overlay appears.
        if !(returning && flightKey == node.id && openTileSnapshot != nil) {
            openTileSnapshot = OverviewSnapshot.captureTile(globalFrame: anchor.globalFrame)
        }
        sourceAnchor = anchor
        returnAnchor = anchor.shiftedY(boardKeyboardLift)
        focusedCardKey = nil
        returning = false
        scrollTarget = OverviewScrollTarget()
        flightID = UUID()
        flightKey = node.id
        preview.open(node.id)
        preview.settle(node.id)
    }

    private func dismissPreview() {
        guard flightKey != nil, !returning else { return }
        dismissRequestCount += 1
    }

    @ViewBuilder
    private var previewLayer: some View {
        if let key = flightKey, let node = board.nodes.first(where: { $0.id == key }) {
            let openingID = flightID
            let cardBg = UIColor(palette.appearance == .paper ? palette.surface : palette.userBubble)
            let pageBg = UIColor(palette.background)
            OverviewZoomOverlay(
                flightID: flightID,
                flightKey: key,
                sourceAnchor: sourceAnchor,
                returnAnchor: returnAnchor,
                tileSnapshot: openTileSnapshot,
                detailReady: preview.selected == preview.mounted && preview.mounted == key,
                dismissRequestCount: dismissRequestCount,
                reduceMotion: reduceMotion,
                cardBackground: cardBg,
                pageBackground: pageBg,
                scrollTarget: scrollTarget,
                onDismissBegin: { closingKey in
                    guard flightKey == closingKey, flightID == openingID else { return }
                    returning = true
                },
                onDismissFinish: { closingKey in
                    guard flightKey == closingKey, flightID == openingID else { return }
                    openTileSnapshot = nil
                    flightKey = nil
                    returning = false
                    preview.close()
                    preview.settle(nil)
                }
            ) {
                OverviewDetail(
                    node: node,
                    dismiss: dismissPreview,
                    onNewChat: onNewChat,
                    onOpenPersonalAgent: onOpenPersonalAgent
                )
                .onAppear { if node.item.conversationId == nil { scrollTarget.showContent?() } }
                .environmentObject(model)
                .environment(\.codegPalette, palette)
                .environment(\.overviewPreferences, settings)
                .environment(\.overviewScrollTarget, scrollTarget)
                .preferredColorScheme(model.appearance.colorScheme)
            }
            .id(flightID)
            .allowsHitTesting(!returning)
            .accessibilityHidden(returning)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "rectangle.stack.badge.play")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(palette.textTertiary)
            VStack(spacing: 5) {
                Text("暂无进行中的会话")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.text)
                Text("所有已配置服务端的运行中或待确认会话都会实时同步到这里")
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            Button {
                model.refreshLiveOverview()
            } label: {
                Label("立即同步", systemImage: "arrow.clockwise")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(palette.surface, in: Capsule())
                    .overlay(Capsule().stroke(palette.border, lineWidth: 0.6))
            }
            .buttonStyle(CodegButtonStyle())
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func cardView(
        for item: LiveActivitySnapshot,
        node: OverviewNode, expanded: Bool, open: @escaping () -> Void
    ) -> some View {
        let session = node.ended ? nil : node.session
        let draftBinding = Binding<String>(
            get: { drafts[item.key] ?? "" },
            set: { value in
                guard value != drafts[item.key] else { return }
                releaseVoice(item.key)
                drafts[item.key] = value
            }
        )
        let resolvedServerName = item.serverName.isEmpty
            ? (model.servers.first { $0.id == item.serverId }?.name ?? "")
            : item.serverName
        let resolvedItem = resolvedServerName == item.serverName ? item : LiveActivitySnapshot(
            key: item.key,
            serverId: item.serverId,
            serverName: resolvedServerName,
            sessionId: item.sessionId,
            conversationId: item.conversationId,
            sessionTitle: item.sessionTitle,
            state: item.state,
            relevanceScore: item.relevanceScore
        )
        LiveOverviewSessionCard(
            item: resolvedItem,
            node: node,
            expanded: expanded,
            session: session,
            draft: draftBinding,
            focusedKey: $focusedCardKey,
            isSending: busySendingKeys.contains(item.key),
            isStopping: busyStoppingKeys.contains(item.key),
            isRecordingVoice: voiceTargetKey == item.key && (voiceUI.isRecording || voiceUI.isStoppingSpeech),
            voiceSwap: voiceVersions[item.key]?.swap(for: draftBinding.wrappedValue),
            polishing: voiceTargetKey == item.key && voiceID == voiceUI.recordingID && voiceUI.isPolishingSpeech,
            speechAvailable: item.serverId != model.activeServerId || model.isSpeechInputAvailable,
            feedback: cardFeedback[item.key],
            onTapOpen: open,
            onSendText: { sendText(for: item) },
            onToggleVoice: { toggleVoice(for: item) },
            onStop: { stopSession(for: item) },
            onPermission: { reqId, optId in
                Task { await model.respondLiveSessionPermission(item, requestId: reqId, optionId: optId) }
            },
            onQuestionChoice: { reqId, idx in
                Task { await model.answerLiveSessionChoice(item, requestId: reqId, optionIndex: idx) }
            },
            onQuestionSubmit: { reqId, specId, labels in
                Task {
                    await model.answerLiveSessionQuestion(
                        item,
                        requestId: reqId,
                        answers: [(questionId: specId, labels: labels)],
                        declined: false
                    )
                }
            },
            onPlanApprove: {
                Task { await model.respondLiveSessionPlanApproval(item, decision: "approve") }
            }
        )
    }

    private var voiceAnimation: Animation {
        reduceMotion ? .linear(duration: 0.1) : .spring(duration: 0.25)
    }

    private func releaseVoice(_ key: String) {
        voiceVersions[key] = nil
        guard voiceTargetKey == key else { return }
        voiceTargetKey = nil
        if voiceID == voiceUI.recordingID && (voiceUI.isRecording || voiceUI.isStoppingSpeech || voiceUI.isPolishingSpeech) {
            model.cancelSpeech()
        }
        voiceID = nil
    }

    private func sendText(for item: LiveActivitySnapshot) {
        let text = (drafts[item.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busySendingKeys.contains(item.key) else { return }
        if voiceTargetKey == item.key && voiceUI.isRecording {
            model.stopSpeech()
            return
        }
        guard voiceTargetKey != item.key || !voiceUI.isStoppingSpeech else { return }
        releaseVoice(item.key)
        let node = board.nodes.first { $0.id == item.key }
        if node?.ended == true { node?.outgoing = text }
        busySendingKeys.insert(item.key)
        Task { @MainActor in
            defer { busySendingKeys.remove(item.key) }
            let result = await model.sendLiveSessionText(item, text: text)
            if !result.ok { node?.outgoing = nil }
            if result.ok {
                if drafts[item.key]?.trimmingCharacters(in: .whitespacesAndNewlines) == text { drafts[item.key] = "" }
                if focusedCardKey == item.key { focusedCardKey = nil }
            }
            if let notice = result.notice, !notice.isEmpty {
                showFeedback(notice, isError: !result.ok, for: item.key)
            }
        }
    }

    private func toggleVoice(for item: LiveActivitySnapshot) {
        if let swap = voiceVersions[item.key]?.swap(for: drafts[item.key] ?? "") {
            withAnimation(voiceAnimation) { drafts[item.key] = swap.replacement }
            return
        }
        if voiceTargetKey == item.key && voiceUI.isRecording { model.stopSpeech(); return }
        guard !voiceUI.isStoppingSpeech else { return }
        if let key = voiceTargetKey { releaseVoice(key) }
        guard !voiceUI.isRecording else { return }
        voiceBaseText = drafts[item.key] ?? ""
        model.startSpeech(sessionId: item.sessionId, before: voiceBaseText, serverID: item.serverId)
        guard voiceUI.isRecording else {
            showFeedback(voiceUI.speechError ?? "当前服务端未配置语音输入", isError: true, for: item.key)
            return
        }
        voiceID = voiceUI.recordingID
        voiceTargetKey = item.key
    }

    private func stopSession(for item: LiveActivitySnapshot) {
        guard !busyStoppingKeys.contains(item.key) else { return }
        busyStoppingKeys.insert(item.key)
        Task { @MainActor in
            await model.stopLiveSession(item)
            showFeedback("已发送停止指令", isError: false, for: item.key)
            try? await Task.sleep(for: .milliseconds(600))
            busyStoppingKeys.remove(item.key)
        }
    }

    private func showFeedback(_ text: String, isError: Bool, for key: String) {
        withAnimation(.easeInOut(duration: 0.18)) {
            cardFeedback[key] = (text, isError)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            if cardFeedback[key]?.text == text {
                withAnimation(.easeOut(duration: 0.2)) {
                    cardFeedback[key] = nil
                }
            }
        }
    }

    private func mergeVoiceText(base: String, addition: String) -> String {
        let trimmedAdd = addition.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedAdd.isEmpty { return base }
        let separator = base.isEmpty || base.last?.isWhitespace == true ? "" : " "
        return base + separator + trimmedAdd
    }
}

private struct LiveOverviewSessionCard: View {
    @Environment(\.codegPalette) private var palette

    let item: LiveActivitySnapshot
    let node: OverviewNode
    let expanded: Bool
    let session: ChatSession?
    @Binding var draft: String
    var focusedKey: FocusState<String?>.Binding
    let isSending: Bool
    let isStopping: Bool
    let isRecordingVoice: Bool
    let voiceSwap: SpeechSwap?
    let polishing: Bool
    let speechAvailable: Bool
    let feedback: (text: String, isError: Bool)?

    var onTapOpen: () -> Void
    var onSendText: () -> Void
    var onToggleVoice: () -> Void
    var onStop: () -> Void
    var onPermission: (_ requestId: String, _ optionId: String) -> Void
    var onQuestionChoice: (_ requestId: String, _ optionIndex: Int) -> Void
    var onQuestionSubmit: (_ requestId: String, _ specId: String, _ labels: [String]) -> Void
    var onPlanApprove: () -> Void

    var body: some View {
        if let session {
            LiveOverviewConnectedCardBody(
                item: item,
                node: node,
                expanded: expanded,
                session: session,
                liveStore: session.liveStore,
                draft: $draft,
                focusedKey: focusedKey,
                isSending: isSending,
                isStopping: isStopping,
                isRecordingVoice: isRecordingVoice,
                voiceSwap: voiceSwap,
                polishing: polishing,
                speechAvailable: speechAvailable,
                feedback: feedback,
                onTapOpen: onTapOpen,
                onSendText: onSendText,
                onToggleVoice: onToggleVoice,
                onStop: onStop,
                onPermission: onPermission,
                onQuestionChoice: onQuestionChoice,
                onQuestionSubmit: onQuestionSubmit,
                onPlanApprove: onPlanApprove
            )
        } else {
            LiveOverviewCardFrame(
                item: item,
                node: node,
                expanded: expanded,
                userPromptText: node.ended ? node.prompt : node.outgoing,
                blocks: node.frozen,
                pendingQuestion: nil,
                pendingPermission: nil,
                planApprovalText: nil,
                displayState: item.state,
                draft: $draft,
                focusedKey: focusedKey,
                isSending: isSending,
                isStopping: isStopping,
                isRecordingVoice: isRecordingVoice,
                voiceSwap: voiceSwap,
                polishing: polishing,
                speechAvailable: speechAvailable,
                feedback: feedback,
                onTapOpen: onTapOpen,
                onSendText: onSendText,
                onToggleVoice: onToggleVoice,
                onStop: onStop,
                onPermission: onPermission,
                onQuestionChoice: onQuestionChoice,
                onQuestionSubmit: onQuestionSubmit,
                onPlanApprove: onPlanApprove
            )
        }
    }
}

private struct LiveOverviewConnectedCardBody: View {
    let item: LiveActivitySnapshot
    let node: OverviewNode
    let expanded: Bool
    @ObservedObject var session: ChatSession
    @ObservedObject var liveStore: LiveBlocksStore
    @Binding var draft: String
    var focusedKey: FocusState<String?>.Binding
    let isSending: Bool
    let isStopping: Bool
    let isRecordingVoice: Bool
    let voiceSwap: SpeechSwap?
    let polishing: Bool
    let speechAvailable: Bool
    let feedback: (text: String, isError: Bool)?

    var onTapOpen: () -> Void
    var onSendText: () -> Void
    var onToggleVoice: () -> Void
    var onStop: () -> Void
    var onPermission: (_ requestId: String, _ optionId: String) -> Void
    var onQuestionChoice: (_ requestId: String, _ optionIndex: Int) -> Void
    var onQuestionSubmit: (_ requestId: String, _ specId: String, _ labels: [String]) -> Void
    var onPlanApprove: () -> Void

    private var userPromptText: String? {
        if let pending = session.pendingUserText?.trimmingCharacters(in: .whitespacesAndNewlines), !pending.isEmpty {
            return pending
        }
        if !session.pendingUserImages.isEmpty { return "[图片]" }
        return node.outgoing
    }

    private var planApprovalText: String? {
        guard let plan = session.pendingPlanApproval else { return nil }
        let trimmed = plan.planMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "请确认执行计划" : trimmed
    }

    var body: some View {
        LiveOverviewCardFrame(
            item: item,
            node: node,
            expanded: expanded,
            userPromptText: userPromptText,
            blocks: liveStore.blocks,
            pendingQuestion: session.pendingQuestion,
            pendingPermission: session.pendingPermission,
            planApprovalText: planApprovalText,
            displayState: item.state,
            draft: $draft,
            focusedKey: focusedKey,
            isSending: isSending,
            isStopping: isStopping,
            isRecordingVoice: isRecordingVoice,
            voiceSwap: voiceSwap,
            polishing: polishing,
            speechAvailable: speechAvailable,
            feedback: feedback,
            onTapOpen: onTapOpen,
            onSendText: onSendText,
            onToggleVoice: onToggleVoice,
            onStop: onStop,
            onPermission: onPermission,
            onQuestionChoice: onQuestionChoice,
            onQuestionSubmit: onQuestionSubmit,
            onPlanApprove: onPlanApprove
        )
    }
}

private struct LiveOverviewCardFrame: View {
    @Environment(\.codegPalette) private var palette

    let item: LiveActivitySnapshot
    let node: OverviewNode
    let expanded: Bool
    let userPromptText: String?
    let blocks: [LiveBlock]
    let pendingQuestion: PendingQuestion?
    let pendingPermission: PendingPermission?
    let planApprovalText: String?
    let displayState: CodegActivityAttributes.ContentState

    @Binding var draft: String
    var focusedKey: FocusState<String?>.Binding
    let isSending: Bool
    let isStopping: Bool
    let isRecordingVoice: Bool
    let voiceSwap: SpeechSwap?
    let polishing: Bool
    let speechAvailable: Bool
    let feedback: (text: String, isError: Bool)?

    var onTapOpen: () -> Void
    var onSendText: () -> Void
    var onToggleVoice: () -> Void
    var onStop: () -> Void
    var onPermission: (_ requestId: String, _ optionId: String) -> Void
    var onQuestionChoice: (_ requestId: String, _ optionIndex: Int) -> Void
    var onQuestionSubmit: (_ requestId: String, _ specId: String, _ labels: [String]) -> Void
    var onPlanApprove: () -> Void

    @State private var selectedMultiLabels: Set<String> = []

    private var telemetryViewportBackground: Color {
        palette.elevated
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            OverviewHeading(item: item, open: onTapOpen)
            OverviewOutput(node: node, expanded: expanded, prompt: userPromptText, blocks: blocks, open: onTapOpen) {
                if item.isWaiting { interactionSection }
            }
            if let feedback {
                Text(feedback.text)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(feedback.isError ? palette.destructive : palette.success)
                    .padding(.horizontal, 4)
                    .transition(.opacity)
            }

            if !node.ended || item.conversationId != nil { actionInputBar }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    @ViewBuilder
    private var interactionSection: some View {
        let actions = displayState.actions
        VStack(alignment: .leading, spacing: 8) {
            if let q = pendingQuestion, q.questions.count == 1, let spec = q.questions.first, spec.isSecret != true {
                Group {
                    VStack(alignment: .leading, spacing: 4) {
                        if let header = spec.header?.trimmingCharacters(in: .whitespacesAndNewlines), !header.isEmpty {
                            Text(header)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.purple.opacity(0.9))
                        }
                        Text(spec.question)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(palette.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .padding(.trailing, 4)
                }

                if !spec.options.isEmpty {
                    Group {
                        VStack(spacing: 6) {
                            ForEach(spec.options.indices, id: \.self) { index in
                                let option = spec.options[index]
                                let picked = selectedMultiLabels.contains(option.label)
                                Button {
                                    if spec.multiSelect {
                                        if picked {
                                            selectedMultiLabels.remove(option.label)
                                        } else {
                                            selectedMultiLabels.insert(option.label)
                                        }
                                    } else {
                                        onQuestionSubmit(q.questionId, spec.id, [option.label])
                                    }
                                } label: {
                                    HStack(alignment: .top, spacing: 8) {
                                        if spec.multiSelect {
                                            Image(systemName: picked ? "checkmark.square.fill" : "square")
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundStyle(picked ? palette.warning : palette.text.opacity(0.6))
                                                .padding(.top, 1)
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(option.label)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(palette.text)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                            if let desc = option.description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                                                Text(desc)
                                                    .font(.system(size: 11.5))
                                                    .foregroundStyle(palette.text.opacity(0.72))
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                            }
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .background(
                                        picked ? palette.warning.opacity(0.22) : palette.text.opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(picked ? palette.warning.opacity(0.7) : palette.text.opacity(0.1), lineWidth: 0.6)
                                    )
                                }
                                .buttonStyle(CodegButtonStyle())
                            }
                        }
                    }

                    if spec.multiSelect {
                        let ordered = spec.options.map(\.label).filter { selectedMultiLabels.contains($0) }
                        Button {
                            guard !ordered.isEmpty else { return }
                            onQuestionSubmit(q.questionId, spec.id, ordered)
                            selectedMultiLabels.removeAll()
                        } label: {
                            Text(ordered.isEmpty ? "请至少选择一项" : "提交所选 (\(ordered.count))")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(ordered.isEmpty ? palette.text.opacity(0.55) : .black)
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .background(
                                    ordered.isEmpty ? palette.text.opacity(0.14) : palette.warning,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(CodegButtonStyle())
                        .disabled(ordered.isEmpty)
                    }
                } else {
                    Button(action: onTapOpen) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.right.circle.fill")
                            Text("点按进入会话回答")
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.warning)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(palette.warning.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            } else if let q = pendingQuestion, q.questions.count > 1 {
                Group {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(q.questions.indices, id: \.self) { idx in
                            Text("\(idx + 1). \(q.questions[idx].question)")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.trailing, 4)
                }

                Button(action: onTapOpen) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.right.circle.fill")
                        Text("进入会话回答 (\(q.questions.count) 题)")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.warning)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(palette.warning.opacity(0.16), in: Capsule())
                }
                .buttonStyle(CodegButtonStyle())
            } else if let planText = planApprovalText {
                Group {
                    MarkdownText(planText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 4)
                }

                HStack(spacing: 8) {
                    Button(action: onPlanApprove) {
                        Text("批准执行")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(palette.warning, in: Capsule())
                    }
                    .buttonStyle(CodegButtonStyle())

                    Button(action: onTapOpen) {
                        Text("进入查看计划")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.text)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(palette.text.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            } else {
                Group {
                    Text(verbatim: pendingPermission?.toolCallTitle ?? displayState.displayText)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(.trailing, 4)
                }

                if !actions.isEmpty, let reqId = displayState.pendingRequestId {
                    let split = actions.count > 3 || (actions.count == 3 && displayState.compactPhase == "提问")
                    if split {
                        interactionButtonsRow(Array(actions.prefix(2)), requestId: reqId)
                        interactionButtonsRow(Array(actions.dropFirst(2)), requestId: reqId)
                    } else {
                        interactionButtonsRow(actions, requestId: reqId)
                    }
                } else {
                    Button(action: onTapOpen) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.right.circle.fill")
                            Text("点按进入会话处理")
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.warning)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(palette.warning.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            }
        }
        .padding(11)
        .background(telemetryViewportBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(palette.warning.opacity(0.35), lineWidth: 0.7)
        )
        .onChange(of: pendingQuestion?.questionId) { _, _ in
            selectedMultiLabels.removeAll()
        }
    }

    private func interactionButtonsRow(_ actions: [IslandAction], requestId: String) -> some View {
        HStack(spacing: 7) {
            ForEach(actions.indices, id: \.self) { index in
                switch actions[index] {
                case .permission(let title, let optionId):
                    let tint: Color = optionId == displayState.pendingDenyOptionId ? .red :
                        (optionId == displayState.pendingAllowOptionId ? palette.warning : palette.text)
                    Button {
                        onPermission(requestId, optionId)
                    } label: {
                        Text(verbatim: title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(tint)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .padding(.horizontal, 6)
                            .background(tint.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(CodegButtonStyle())
                case .choice(let title, let optionIndex):
                    Button {
                        onQuestionChoice(requestId, optionIndex)
                    } label: {
                        Text(verbatim: title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(palette.text)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .padding(.horizontal, 6)
                            .background(palette.text.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            }
        }
    }

    private var actionInputBar: some View {
        let hasDraft = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 6) {
            HStack(spacing: 6) {
                TextField(
                    "", text: $draft,
                    prompt: Text(isRecordingVoice ? "正在语音输入…" : (node.ended ? "发送新指令…" : "插话或补充指令…"))
                        .foregroundColor(palette.textSecondary),
                    axis: .vertical
                )
                .lineLimit(1...2)
                .contentTransition(.opacity)
                .font(.system(size: 13.5))
                .foregroundStyle(palette.text)
                .focused(focusedKey, equals: item.key)
                .submitLabel(.send)
                .onSubmit {
                    if hasDraft { onSendText() }
                }

                if hasDraft {
                    Button(action: onSendText) {
                        if isSending {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(palette.accent)
                                .frame(width: 26, height: 26)
                        } else {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(palette.accent)
                        }
                    }
                    .buttonStyle(CodegButtonStyle())
                    .disabled(isSending)
                    .accessibilityLabel(node.ended ? "发送新指令" : "发送插话")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(
                        focusedKey.wrappedValue == item.key ? palette.accent.opacity(0.6) : palette.border,
                        lineWidth: focusedKey.wrappedValue == item.key ? 1 : 0.6
                    )
            )

            Button(action: onToggleVoice) {
                Image(systemName: voiceSwap.map { $0.restore ? "arrow.uturn.backward" : "sparkles" }
                      ?? (polishing ? "ellipsis" : (isRecordingVoice ? "waveform.circle.fill" : "mic.fill")))
                    .contentTransition(.symbolEffect(.replace))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isRecordingVoice ? .white : (speechAvailable ? palette.text : palette.textTertiary))
                    .frame(width: 36, height: 36)
                    .background(
                        isRecordingVoice ? palette.destructive : palette.surface,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(isRecordingVoice ? Color.clear : palette.border, lineWidth: 0.6)
                    )
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel(voiceSwap.map { $0.restore ? "取消润色" : "恢复润色" }
                                ?? (polishing ? "正在润色" : (isRecordingVoice ? "停止语音输入" : "语音输入")))
            .disabled(polishing)

            if !node.ended {
                Button(action: onStop) {
                    Group {
                        if isStopping {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(palette.destructive)
                        } else {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(palette.destructive)
                        }
                    }
                    .frame(width: 36, height: 36)
                    .background(palette.destructive.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(palette.destructive.opacity(0.28), lineWidth: 0.6)
                    )
                }
                .buttonStyle(CodegButtonStyle())
                .disabled(isStopping)
                .accessibilityLabel("停止当前会话")
            }
        }
    }

}

struct OverviewPhaseBadge: View {
    @Environment(\.codegPalette) private var palette
    let state: CodegActivityAttributes.ContentState

    private var style: (String, Color) {
        switch state.compactPhase {
        case "读取": return ("doc.text", .blue)
        case "编辑": return ("pencil", .purple)
        case "搜索": return ("magnifyingglass", .cyan)
        case "压缩": return ("archivebox", .teal)
        case "计划": return ("checklist", .purple)
        case "提问": return ("questionmark.circle", .purple)
        case "权限": return ("checkmark.shield", .orange)
        case "思考": return ("sun.max", .yellow)
        case "回复": return ("ellipsis.message", .cyan)
        case "已完成": return ("checkmark.circle", .green)
        case "失败": return ("exclamationmark.circle", .red)
        default: return ("terminal", .orange)
        }
    }

    var body: some View {
        let label = state.compactPhase == "命令" ? "工具" : state.compactPhase
        HStack(spacing: 3.5) {
            Image(systemName: style.0)
            Text(label)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(style.1)
        .brightness(palette.appearance == .paper ? -0.24 : 0)
        .lineLimit(1)
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2.5)
        .background(style.1.opacity(0.15), in: Capsule())
    }
}
private struct OverviewDetail: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @ObservedObject var node: OverviewNode
    let dismiss: () -> Void
    let onNewChat: () -> Void
    let onOpenPersonalAgent: (Int?) -> Void
    @State private var bridge = AuxPanelBridge()

    var body: some View {
        if let id = node.item.conversationId {
            ChatView(
                route: ChatRoute(conversationId: id, agentType: node.item.state.agentType ?? "grok", draftNonce: node.item.serverId),
                auxBridge: bridge, onOpenDrawer: dismiss, onNewChat: onNewChat,
                onSwitchDraftConfig: { _, _ in onNewChat() }, onOpenPersonalAgent: onOpenPersonalAgent,
                onOpenConversation: { cid in
                    model.queueOpen(sessionId: String(cid), serverId: node.item.serverId.uuidString)
                }, overviewItem: node.item
            )
        } else if let child = node.agent, let id = child.childSessionId,
                  let provider = node.nativeProvider, ["grok", "codex"].contains(provider) {
            if let session = node.session {
                ChildTranscriptSheet(session: session, childId: id, onClose: dismiss)
            } else {
                NativeChildReader(childId: id, item: child, provider: provider, load: {
                    try await model.nativeChildTurns(server: node.item.serverId, provider: provider, id: id)
                }, close: dismiss)
            }
        } else {
            OverviewNodeBody(node: node, expanded: true, open: dismiss) { item in
                VStack {
                    Button("返回全览", action: dismiss)
                    Text(item.state.displayText)
                }
            }.background(palette.background)
        }
    }
}
