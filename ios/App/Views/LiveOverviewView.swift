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
    @GestureState private var pull: CGFloat = 0
    var onClose: () -> Void

    @State private var preview: String?
    @State private var selectedServerId: UUID? = nil
    @State private var drafts: [String: String] = [:]
    @State private var voiceTargetKey: String? = nil
    @State private var voiceBaseText: String = ""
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

    private var waitingCount: Int {
        filteredNodes.filter { $0.agent == nil && $0.item.isWaiting }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            Capsule().fill(.white).frame(width: 42, height: 5)
                .shadow(color: .black.opacity(0.3), radius: 1)
                .frame(maxWidth: .infinity).frame(height: 28).contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace: .global)
                    .updating($pull) { value, state, transaction in
                        transaction.animation = .interactiveSpring()
                        state = max(0, value.translation.height)
                    }
                    .onEnded { value in
                        if value.translation.height > 78 || value.predictedEndTranslation.height > 180 {
                            if preview != nil { withAnimation(.easeInOut(duration: 0.21)) { preview = nil } }
                            else { onClose() }
                        }
                    })
                .accessibilityLabel("下拉关闭全览")
            if preview != nil {
                HStack {
                    Text("会话预览").font(.headline).foregroundStyle(palette.text)
                    Spacer()
                    Button {
                        focusedCardKey = nil
                        withAnimation(.easeInOut(duration: 0.21)) { preview = nil }
                    } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }.accessibilityLabel("返回全览")
                }.frame(height: 52).padding(.horizontal, 14)
            } else { topHeader }
            if serverBuckets.count > 1 && preview == nil {
                serverFilterBar
            }
            contentArea
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(palette.borderStrong, lineWidth: 0.7))
        .padding(.horizontal, 5).padding(.top, 8)
        .offset(y: pull)
        .background(Color.black.opacity(0.4).ignoresSafeArea())
        .onAppear { drafts = board.drafts }
        .onDisappear {
            board.drafts = drafts
            if voiceTargetKey != nil && (voiceUI.isRecording || voiceUI.isStoppingSpeech) {
                model.cancelSpeech()
            }
            voiceTargetKey = nil
        }
        .onChange(of: voiceUI.speechTranscript) { _, transcript in
            guard let key = voiceTargetKey else { return }
            let merged = mergeVoiceText(base: voiceBaseText, addition: transcript)
            drafts[key] = merged
        }
        .onChange(of: voiceUI.polishedSpeechCandidate) { _, candidate in
            guard let key = voiceTargetKey, let candidate, !candidate.isEmpty else { return }
            drafts[key] = mergeVoiceText(base: voiceBaseText, addition: candidate)
            model.clearPolishedSpeechCandidate()
        }
        .onChange(of: voiceUI.speechError) { _, error in
            guard let key = voiceTargetKey, let error, !error.isEmpty else { return }
            showFeedback(error, isError: true, for: key)
            model.clearSpeechError()
            voiceTargetKey = nil
        }
        .onChange(of: voiceUI.isRecording) { _, recording in
            if !recording && !voiceUI.isStoppingSpeech && !voiceUI.isPolishingSpeech {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    if !voiceUI.isRecording && !voiceUI.isStoppingSpeech && !voiceUI.isPolishingSpeech {
                        voiceTargetKey = nil
                    }
                }
            }
        }
        .onChange(of: board.nodes.map(\.id)) { _, _ in
            if filteredNodes.isEmpty || serverBuckets.count < 2 { selectedServerId = nil }
        }
    }

    private var topHeader: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("会话全览")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(palette.text)
                    HStack(spacing: 4) {
                        Circle()
                            .fill(filteredNodes.isEmpty ? palette.textTertiary : palette.success)
                            .frame(width: 6, height: 6)
                        Text("\(filteredNodes.count) 张卡片")
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(filteredNodes.isEmpty ? palette.textSecondary : palette.text)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(palette.surface, in: Capsule())
                    .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))

                    if waitingCount > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 10))
                            Text("\(waitingCount) 待处理")
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        }
                        .foregroundStyle(palette.warning)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(palette.warning.opacity(0.15), in: Capsule())
                    }
                }
            }
            Spacer(minLength: 6)
            Button {
                model.refreshLiveOverview()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 34, height: 34)
                    .background(palette.surface, in: Circle())
                    .overlay(Circle().stroke(palette.border, lineWidth: 0.5))
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("刷新进行中会话")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .frame(width: 34, height: 34)
                    .background(palette.surface, in: Circle())
                    .overlay(Circle().stroke(palette.border, lineWidth: 0.5))
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("关闭全览")
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(palette.background)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.border).frame(height: 0.5)
        }
    }

    private var serverFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                filterPill(
                    title: "全部",
                    count: board.nodes.count,
                    selected: selectedServerId == nil
                ) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        selectedServerId = nil
                    }
                }
                ForEach(serverBuckets, id: \.id) { bucket in
                    filterPill(
                        title: bucket.name,
                        count: bucket.count,
                        selected: selectedServerId == bucket.id
                    ) {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            selectedServerId = selectedServerId == bucket.id ? nil : bucket.id
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(palette.background)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.border).frame(height: 0.5)
        }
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
            OverviewCanvas(board: board, nodes: filteredNodes, preview: $preview, focused: focusedCardKey, close: { node in
                if voiceTargetKey == node.id { model.cancelSpeech(); voiceTargetKey = nil }
                drafts[node.id] = nil
                board.close(node)
            }) { node, expanded, open in
                OverviewNodeBody(node: node, expanded: expanded, open: open) { item in
                    cardView(for: item, node: node, expanded: expanded, open: open)
                }
            }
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
        let session = node.ended ? nil : model.liveChatSession(for: item)
        let draftBinding = Binding<String>(
            get: { drafts[item.key] ?? "" },
            set: { drafts[item.key] = $0 }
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
        let showServerBadge = model.servers.count > 1 && !resolvedServerName.isEmpty
        LiveOverviewSessionCard(
            item: resolvedItem,
            node: node,
            expanded: expanded,
            session: session,
            isSubagentCard: node.parent != nil,
            orphanParentId: nil,
            hasConnectedChildren: board.nodes.contains { $0.parent == item.key },
            showServerBadge: showServerBadge,
            draft: draftBinding,
            focusedKey: $focusedCardKey,
            isSending: busySendingKeys.contains(item.key),
            isStopping: busyStoppingKeys.contains(item.key),
            isRecordingVoice: voiceTargetKey == item.key && (voiceUI.isRecording || voiceUI.isStoppingSpeech),
            speechAvailable: model.isSpeechInputAvailable,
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

    private func sendText(for item: LiveActivitySnapshot) {
        let text = (drafts[item.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busySendingKeys.contains(item.key) else { return }
        if voiceTargetKey == item.key && voiceUI.isRecording {
            model.stopSpeech()
        }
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
        if voiceTargetKey == item.key && voiceUI.isRecording {
            model.stopSpeech()
            return
        }
        if voiceUI.isRecording {
            model.cancelSpeech()
        }
        guard model.isSpeechInputAvailable else {
            showFeedback("当前服务端未配置语音输入", isError: true, for: item.key)
            return
        }
        voiceTargetKey = item.key
        voiceBaseText = drafts[item.key] ?? ""
        model.startSpeech(sessionId: item.sessionId)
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
        let trimmedBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAdd = addition.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedBase.isEmpty { return trimmedAdd }
        if trimmedAdd.isEmpty { return trimmedBase }
        return trimmedBase + " " + trimmedAdd
    }
}

private struct LiveOverviewSessionCard: View {
    @Environment(\.codegPalette) private var palette

    let item: LiveActivitySnapshot
    let node: OverviewNode
    let expanded: Bool
    let session: ChatSession?
    let isSubagentCard: Bool
    let orphanParentId: Int?
    let hasConnectedChildren: Bool
    let showServerBadge: Bool
    @Binding var draft: String
    var focusedKey: FocusState<String?>.Binding
    let isSending: Bool
    let isStopping: Bool
    let isRecordingVoice: Bool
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
                isSubagentCard: isSubagentCard,
                orphanParentId: orphanParentId,
                hasConnectedChildren: hasConnectedChildren,
                showServerBadge: showServerBadge,
                draft: $draft,
                focusedKey: focusedKey,
                isSending: isSending,
                isStopping: isStopping,
                isRecordingVoice: isRecordingVoice,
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
                isSubagentCard: isSubagentCard,
                orphanParentId: orphanParentId,
                hasConnectedChildren: hasConnectedChildren,
                showServerBadge: showServerBadge,
                userPromptText: node.ended ? node.prompt : node.outgoing,
                blocks: node.frozen,
                compactionStatus: item.state.compactPhase == "压缩" ? "in_progress" : nil,
                pendingQuestion: nil,
                pendingPermission: nil,
                planApprovalText: nil,
                displayState: item.state,
                draft: $draft,
                focusedKey: focusedKey,
                isSending: isSending,
                isStopping: isStopping,
                isRecordingVoice: isRecordingVoice,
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
    let isSubagentCard: Bool
    let orphanParentId: Int?
    let hasConnectedChildren: Bool
    let showServerBadge: Bool
    @Binding var draft: String
    var focusedKey: FocusState<String?>.Binding
    let isSending: Bool
    let isStopping: Bool
    let isRecordingVoice: Bool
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

    private var compactionStatus: String? {
        var latest: String? = nil
        for block in liveStore.blocks {
            if case .toolCall(let tool) = block.kind, ContextCompaction.matches(tool.title) {
                latest = tool.isError ? "failed" : tool.status
            }
        }
        if let latest { return latest }
        return item.state.compactPhase == "压缩" ? "in_progress" : nil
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
            isSubagentCard: isSubagentCard,
            orphanParentId: orphanParentId,
            hasConnectedChildren: hasConnectedChildren,
            showServerBadge: showServerBadge,
            userPromptText: userPromptText,
            blocks: liveStore.blocks,
            compactionStatus: compactionStatus,
            pendingQuestion: session.pendingQuestion,
            pendingPermission: session.pendingPermission,
            planApprovalText: planApprovalText,
            displayState: item.state,
            draft: $draft,
            focusedKey: focusedKey,
            isSending: isSending,
            isStopping: isStopping,
            isRecordingVoice: isRecordingVoice,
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
    let isSubagentCard: Bool
    let orphanParentId: Int?
    let hasConnectedChildren: Bool
    let showServerBadge: Bool
    let userPromptText: String?
    let blocks: [LiveBlock]
    let compactionStatus: String?
    let pendingQuestion: PendingQuestion?
    let pendingPermission: PendingPermission?
    let planApprovalText: String?
    let displayState: CodegActivityAttributes.ContentState

    @Binding var draft: String
    var focusedKey: FocusState<String?>.Binding
    let isSending: Bool
    let isStopping: Bool
    let isRecordingVoice: Bool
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

    private var isCompactingActive: Bool {
        guard let compactionStatus else { return false }
        return ContextCompaction.active(compactionStatus)
    }

    private var borderStrokeColor: Color {
        if item.isWaiting { return palette.warning.opacity(0.65) }
        if isCompactingActive { return Color.teal.opacity(0.65) }
        if isSubagentCard { return Color.purple.opacity(0.32) }
        if hasConnectedChildren { return palette.accent.opacity(0.35) }
        return palette.borderStrong
    }

    private var cardBackground: Color {
        if isSubagentCard {
            return palette.appearance == .paper ? Color(hex: 0xF7F5FA) : palette.surface
        }
        return palette.elevated
    }

    private var telemetryViewportBackground: Color {
        Color(red: 0.08, green: 0.08, blue: 0.095)
    }

    private var timerStartDate: Date {
        let ms = displayState.startedAt > 0 ? displayState.startedAt : displayState.updatedAt
        return min(Date(timeIntervalSince1970: ms / 1000), Date())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 1. Tappable Header (opens the session on tap)
            Button(action: onTapOpen) {
                HStack(spacing: 8) {
                    DesktopAgentIcon(
                        agent: displayState.agentType ?? (displayState.agentName.isEmpty ? "Codeg" : displayState.agentName),
                        size: isSubagentCard ? 19 : 22
                    )
                    .foregroundStyle(palette.text)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            if showServerBadge {
                                Text(item.serverName)
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(palette.accent)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background(palette.accentSoft, in: Capsule())
                            }
                            if isSubagentCard {
                                HStack(spacing: 2.5) {
                                    Image(systemName: "arrow.turn.down.right")
                                        .font(.system(size: 9, weight: .bold))
                                    Text(orphanParentId.map { "子代理 #\($0)" } ?? "子代理")
                                        .font(.system(size: 10.5, weight: .semibold))
                                }
                                .foregroundStyle(.purple)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(Color.purple.opacity(0.15), in: Capsule())
                            } else if hasConnectedChildren {
                                HStack(spacing: 2.5) {
                                    Image(systemName: "point.3.connected.trianglepath.dotted")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text("主会话")
                                        .font(.system(size: 10.5, weight: .semibold))
                                }
                                .foregroundStyle(palette.info)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(palette.info.opacity(0.14), in: Capsule())
                            }
                            Text(item.sessionTitle.isEmpty ? "Codeg" : item.sessionTitle)
                                .font(.system(size: isSubagentCard ? 13.5 : 14.5, weight: .semibold))
                                .foregroundStyle(palette.text)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 5) {
                        if !node.ended {
                            Text(timerStartDate, style: .timer)
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(palette.textSecondary)
                            .multilineTextAlignment(.trailing)
                            .frame(minWidth: 38, alignment: .trailing)

                        }
                        OverviewPhaseBadge(state: displayState)
                    }
                    .layoutPriority(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            OverviewOutput(node: node, expanded: expanded, prompt: userPromptText, blocks: blocks) {
                if item.isWaiting { interactionSection }
            }

            // 7. Inline toast feedback (after sending text / stopping / voice error)
            if let feedback {
                Text(feedback.text)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(feedback.isError ? palette.destructive : palette.success)
                    .padding(.horizontal, 4)
                    .transition(.opacity)
            }

            // 8. Persistent bottom input + voice + stop bar
            if !node.ended || item.conversationId != nil { actionInputBar }
        }
        .padding(isSubagentCard ? 10 : 12)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: isSubagentCard ? 13 : 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: isSubagentCard ? 13 : 16, style: .continuous)
                .stroke(borderStrokeColor, lineWidth: item.isWaiting ? 1.1 : 0.7)
        )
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
                            .foregroundStyle(.white)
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
                                                .foregroundStyle(picked ? palette.warning : Color.white.opacity(0.6))
                                                .padding(.top, 1)
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(option.label)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(.white)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                            if let desc = option.description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                                                Text(desc)
                                                    .font(.system(size: 11.5))
                                                    .foregroundStyle(Color.white.opacity(0.72))
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                            }
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .background(
                                        picked ? palette.warning.opacity(0.22) : Color.white.opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(picked ? palette.warning.opacity(0.7) : Color.white.opacity(0.1), lineWidth: 0.6)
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
                                .foregroundStyle(ordered.isEmpty ? Color.white.opacity(0.55) : .black)
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .background(
                                    ordered.isEmpty ? Color.white.opacity(0.14) : palette.warning,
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
                                .foregroundStyle(.white)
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
                    Text(planText)
                        .font(.system(size: 13))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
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
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(Color.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            } else {
                Group {
                    Text(verbatim: pendingPermission?.toolCallTitle ?? displayState.displayText)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white)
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
                        (optionId == displayState.pendingAllowOptionId ? .orange : .white)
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
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .padding(.horizontal, 6)
                            .background(Color.white.opacity(0.16), in: Capsule())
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
                    isRecordingVoice ? "正在语音输入…" : (node.ended ? "发送新指令…" : "插话或补充指令…"),
                    text: $draft,
                    axis: .vertical
                )
                .lineLimit(1...3)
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
                Image(systemName: isRecordingVoice ? "waveform.circle.fill" : "mic.fill")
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
            .accessibilityLabel(isRecordingVoice ? "停止语音输入" : "语音输入")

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

private struct OverviewPhaseBadge: View {
    let state: CodegActivityAttributes.ContentState

    private var style: (String, Color) {
        switch state.compactPhase {
        case "读取": return ("doc.text", .blue)
        case "编辑": return ("pencil", .purple)
        case "搜索": return ("magnifyingglass", .cyan)
        case "压缩": return ("archivebox", .teal)
        case "提问", "计划": return ("questionmark.circle", .purple)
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
        .lineLimit(1)
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2.5)
        .background(style.1.opacity(0.15), in: Capsule())
    }
}