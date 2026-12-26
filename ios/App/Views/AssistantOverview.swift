import SwiftUI

extension PADispatchInfo {
    var activeWork: Bool { ["running", "queued", "in_progress", "waiting_input", "review"].contains(state) }
}

extension PersonalAgentRosterEntry {
    var overviewSession: String { "pa:\(apiBotId ?? 0)" }
    var currentWork: [PADispatchInfo] { live.workOnHand.filter(\.activeWork) }
    var needsOverview: Bool { live.isBusy || !currentWork.isEmpty || live.attention == "needs_you" }
    var latestAction: String {
        if let step = live.activity?.step { return PAStepFormatter.formatStepLine(step) }
        return currentWork.first?.title ?? live.lastLine?.text ?? "正在处理…"
    }
}

extension OverviewBoard {
    // Dispatch ids belong to one assistant. Conversation ids belong to one server.
    func syncAssistants(_ bots: [PersonalAgentRosterEntry], server: UUID, name: String) {
        let running = bots.filter(\.needsOverview)
        let sessions = Set(running.map(\.overviewSession))
        let stale = nodes.filter { $0.item.serverId == server && $0.assistant != nil && !sessions.contains($0.item.sessionId) }
        for node in stale { removeAssistant(node) }
        var owners: [Int: String] = [:]
        for bot in running {
            let key = ActivityCoordinator.activityKey(serverId: server.uuidString, sessionId: bot.overviewSession)
            let existing = nodes.first { $0.id == key }
            let now = Date().timeIntervalSince1970 * 1000
            let waiting = bot.live.attention == "needs_you"
            let state = CodegActivityAttributes.ContentState(turnId: bot.overviewSession,
                activityState: waiting ? CodegActivityState.waiting : CodegActivityState.running,
                startedAt: existing?.item.state.startedAt ?? now, updatedAt: now, sessionTitle: bot.displayName,
                agentName: "个人助手", phaseLabel: waiting ? "等待确认" : "执行", summaryText: bot.latestAction)
            let item = LiveActivitySnapshot(key: key, serverId: server, serverName: name, sessionId: bot.overviewSession,
                conversationId: nil, sessionTitle: bot.displayName, state: state, relevanceScore: 0)
            let node = existing ?? OverviewNode(item)
            if node.assistant != bot || node.ended { node.assistant = bot; node.item = item }
            if existing == nil { insertAssistant(node) }
            for job in bot.currentWork {
                if let id = job.conversationId { owners[id] = key }
            }
        }
        for child in nodes where child.item.serverId == server && child.agent == nil {
            guard let id = child.item.conversationId else { continue }
            let parent = owners[id]
            if child.parent != parent, parent != nil || child.parent?.contains("|pa:") == true {
                child.parent = parent
                objectWillChange.send()
            }
        }
    }
}

struct AssistantOverviewTile: View {
    @ObservedObject var node: OverviewNode
    let initial: PersonalAgentRosterEntry
    private var bot: PersonalAgentRosterEntry { node.assistant ?? initial }
    let open: () -> Void
    @Environment(\.codegPalette) private var palette
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    AssistantFace(avatar: bot.avatar, name: bot.displayName, star: bot.isPrimary, size: 28, live: bot.live)
                    Text(node.item.serverName + " · " + bot.displayName).font(.headline).lineLimit(1)
                    Spacer()
                    ProgressView().controlSize(.small).tint(palette.accent)
                }
                if let text = bot.live.lastLine?.text, !text.isEmpty {
                    Text(verbatim: text).lineLimit(3).foregroundStyle(palette.textSecondary)
                }
                Label(bot.latestAction, systemImage: "waveform.path.ecg").lineLimit(2)
                ForEach(bot.currentWork.prefix(2)) { work in
                    Label(work.title, systemImage: "arrow.turn.down.right").lineLimit(1).foregroundStyle(palette.accent)
                }
                Spacer(minLength: 0)
                Text(node.item.isWaiting ? "等待你确认" : (bot.currentWork.isEmpty ? "正在处理…" : "执行中 · 已派出 \(bot.currentWork.count) 项任务"))
                    .font(CodegTheme.caption.weight(.semibold)).foregroundStyle(palette.accent)
            }.font(CodegTheme.secondary).foregroundStyle(palette.text).padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
