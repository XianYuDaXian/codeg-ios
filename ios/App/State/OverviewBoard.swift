import SwiftUI
import Combine

// The board owns the last presentation, never the connection or the active chat route.
@MainActor
final class OverviewNode: ObservableObject, Identifiable {
    nonisolated let id: String
    @Published var item: LiveActivitySnapshot
    @Published var outgoing: String?
    @Published var agent: SubagentItem?
    @Published var assistant: PersonalAgentRosterEntry?
    weak var session: ChatSession?
    var nativeProvider: String?
    var parent: String?
    var frozen: [LiveBlock] = []
    var prompt: String?
    var subscriptions = Set<AnyCancellable>()

    init(_ item: LiveActivitySnapshot, parent: String? = nil, agent: SubagentItem? = nil) {
        id = item.key
        self.item = item
        self.parent = parent
        self.agent = agent
    }

    var ended: Bool { CodegActivityState.isTerminal(item.state.activityState) }

    func capture(_ chat: ChatSession) {
        if !chat.liveBlocks.isEmpty { frozen = chat.liveBlocks }
        if let text = chat.pendingUserText { prompt = text }
    }
}

@MainActor
final class OverviewBoard: ObservableObject {
    @Published private(set) var nodes: [OverviewNode] = []
    private var hidden = Set<String>()
    private var active = Set<String>()
    var visible = false
    var placements: [String: OverviewPlacement] = [:]
    var pan: CGSize = .zero
    var zoom: CGFloat = 1
    var drafts: [String: String] = [:]

    private var assistantIDs: [UUID: Set<Int>] = [:]
    private var dismissedAssistants = Set<String>()
    private var rosters: [UUID: [PersonalAgentRosterEntry]] = [:]

    func syncAssistants(_ bots: [PersonalAgentRosterEntry], server: UUID, name: String,
                        live: [LiveActivitySnapshot] = []) {
        rosters[server] = bots
        let sessions = Set(live.filter { $0.serverId == server }.map(\.sessionId))
        let running = bots.filter { $0.needsOverview || sessions.contains($0.overviewSession) }
        let current = Set(running.map(\.overviewSession))
        let prefix = ActivityCoordinator.activityKey(serverId: server.uuidString, sessionId: "")
        dismissedAssistants = dismissedAssistants.filter { !$0.hasPrefix(prefix) || current.contains(String($0.dropFirst(prefix.count))) }
        let jobs = bots.flatMap { $0.live.workOnHand.compactMap(\.conversationId) }
        if !jobs.isEmpty {
            assistantIDs[server, default: []].formUnion(jobs)
            purgeAssistantChats()
        }
        for node in nodes where node.item.serverId == server && node.assistant != nil && !current.contains(node.item.sessionId) {
            remove(node)
        }
        guard visible else { return }
        for bot in running {
            let key = prefix + bot.overviewSession
            guard !dismissedAssistants.contains(key) else { continue }
            let existing = nodes.first { $0.id == key }
            let waiting = bot.live.attention == "needs_you" || live.contains {
                $0.serverId == server && $0.sessionId == bot.overviewSession && $0.isWaiting
            }
            if let existing, existing.assistant == bot, existing.item.serverName == name, existing.item.isWaiting == waiting { continue }
            let now = Date().timeIntervalSince1970 * 1000
            let state = CodegActivityAttributes.ContentState(turnId: bot.overviewSession,
                activityState: waiting ? CodegActivityState.waiting : CodegActivityState.running,
                startedAt: existing?.item.state.startedAt ?? now, updatedAt: now, sessionTitle: bot.displayName,
                agentName: "个人助手", phaseLabel: waiting ? "等待确认" : "执行", summaryText: bot.latestAction)
            let item = LiveActivitySnapshot(key: key, serverId: server, serverName: name, sessionId: bot.overviewSession,
                conversationId: nil, sessionTitle: bot.displayName, state: state, relevanceScore: 0)
            let node = existing ?? OverviewNode(item)
            node.assistant = bot
            node.item = item
            if existing == nil { nodes.append(node) }
        }
    }

    // Assistant segments are omitted from list_all_conversations. Only a detail summary
    // can reliably distinguish them from an ordinary user chat with the same title.
    func chatItems(_ items: [LiveActivitySnapshot], summary: (UUID, Int) -> DbConversationSummary?) -> [LiveActivitySnapshot] {
        var result: [LiveActivitySnapshot] = []
        let existing = Set(nodes.filter { $0.agent == nil && !$0.ended }.map(\.id))
        for item in items where !item.sessionId.hasPrefix("pa:") {
            guard let id = item.conversationId else { result.append(item); continue }
            let server = item.serverId
            let row = summary(server, id)
            var cursor: Int? = id
            var visited = Set<Int>()
            var internalChat = false
            while let next = cursor, visited.insert(next).inserted {
                if assistantIDs[server]?.contains(next) == true { internalChat = true; break }
                guard let entry = next == id ? row : summary(server, next) else { break }
                if ConversationListing.isAssistantConversation(entry) { internalChat = true; break }
                cursor = entry.parentId
            }
            if internalChat { assistantIDs[server, default: []].formUnion(visited) }
            else if row != nil || existing.contains(item.key) { result.append(item) }
        }
        return result
    }

    private func purgeAssistantChats() {
        var removed = Set<String>()
        for node in nodes {
            if let id = node.item.conversationId, assistantIDs[node.item.serverId]?.contains(id) == true { removed.insert(node.id) }
        }
        guard !removed.isEmpty else { return }
        var count: Int
        repeat {
            count = removed.count
            for node in nodes where node.parent.map(removed.contains) == true { removed.insert(node.id) }
        } while count != removed.count
        for node in nodes where removed.contains(node.id) { remove(node) }
    }

    private func remove(_ node: OverviewNode) {
        node.subscriptions.removeAll()
        nodes.removeAll { $0.id == node.id }
        placements[node.id] = nil
        drafts[node.id] = nil
    }

    func close(_ node: OverviewNode) {
        if active.contains(node.id) || node.agent != nil { hidden.insert(node.id) }
        if node.assistant != nil { dismissedAssistants.insert(node.id) }
        remove(node)
    }

    func forget(server: UUID) {
        for node in nodes where node.item.serverId == server { close(node) }
        assistantIDs[server] = nil
        rosters[server] = nil
        dismissedAssistants = dismissedAssistants.filter { !$0.hasPrefix(server.uuidString.lowercased() + "|") }
        hidden = hidden.filter { !$0.lowercased().hasPrefix(server.uuidString.lowercased() + "|") }
    }

    func receivePrompt(server: UUID, id: Int, text: String?) {
        guard let node = nodes.first(where: { $0.agent == nil && $0.item.serverId == server && $0.item.conversationId == id }) else { return }
        if node.ended || text == nil { node.outgoing = text }
    }

    func finish(_ item: LiveActivitySnapshot) {
        guard !item.sessionId.hasPrefix("pa:"), let node = nodes.first(where: { $0.id == item.key }) else { return }
        if let chat = node.session {
            node.capture(chat)
            updateAgents(chat.subagents, tasks: chat.asyncTasks, parent: node, chat: chat)
        }
        node.subscriptions.removeAll()
        node.outgoing = nil
        node.item = item
    }

    func sync(_ items: [LiveActivitySnapshot], model: AppModel) {
        model.syncOverviewAssistants()
        let chats = chatItems(items, summary: model.overviewSummary(server:id:))
        purgeAssistantChats()
        // Keep provenance across late terminal frames, but release it once activity and cards are gone.
        let tracked = Dictionary(grouping: items + nodes.map(\.item), by: \.serverId)
        for server in assistantIDs.keys {
            let ids = (tracked[server] ?? []).compactMap(\.conversationId)
            let jobs = (rosters[server] ?? []).flatMap { $0.live.workOnHand.compactMap(\.conversationId) }
            assistantIDs[server]?.formIntersection(ids + jobs)
        }
        sync(chats, parentID: model.liveParentConversationId(for:), session: model.liveChatSession(for:))
        let botKeys = Set(items.filter { $0.sessionId.hasPrefix("pa:") }.map(\.key)).union(rosters.flatMap { server, bots in
            bots.filter(\.needsOverview).map { ActivityCoordinator.activityKey(serverId: server.uuidString, sessionId: $0.overviewSession) }
        })
        let waiting = items.contains(where: \.isWaiting) || rosters.values.contains { $0.contains { $0.live.attention == "needs_you" } }
        let unresolved = items.filter { item in
            guard let id = item.conversationId, assistantIDs[item.serverId]?.contains(id) != true else { return false }
            return model.overviewSummary(server: item.serverId, id: id) == nil
        }
        let chatKeys = Set(chats.map(\.key)).union(unresolved.map(\.key))
        model.overviewBadge.update(count: chatKeys.count + botKeys.count, waiting: waiting)
        if visible {
            for item in unresolved {
                if let id = item.conversationId { model.resolveOverviewSummary(server: item.serverId, id: id) }
            }
        }
    }

    func sync(_ items: [LiveActivitySnapshot], parentID: (LiveActivitySnapshot) -> Int?,
              session: (LiveActivitySnapshot) -> ChatSession?) {
        guard visible || !nodes.isEmpty || !hidden.isEmpty else { return }
        let items = items.filter { item in
            guard !item.sessionId.hasPrefix("pa:") else { return false }
            guard let id = item.conversationId else { return true }
            return assistantIDs[item.serverId]?.contains(id) != true
        }
        let keys = Set(items.map(\.key))
        hidden.subtract(active.subtracting(keys))
        active = keys
        for item in items where !hidden.contains(item.key) {
            let current = session(item)
            let node: OverviewNode
            if let existing = nodes.first(where: { $0.id == item.key }) {
                node = existing
                if node.ended || node.item.state.startedAt != item.state.startedAt {
                    node.frozen = []
                    node.prompt = nil
                }
                if node.item != item { node.item = item }
                if node.outgoing != nil, current?.pendingUserText != nil { node.outgoing = nil }
            } else {
                guard visible else { continue }
                node = OverviewNode(item)
                nodes.append(node)
            }
            guard let chat = current else {
                if node.session != nil {
                    node.subscriptions.removeAll()
                    node.session = nil
                    node.objectWillChange.send()
                }
                continue
            }
            guard chat !== node.session || node.subscriptions.isEmpty else { continue }
            node.subscriptions.removeAll()
            node.session = chat
            node.objectWillChange.send()
            // Published emits before assignment. Save the completed stream only on reset,
            // avoiding an array copy for every token.
            chat.liveStore.$blocks.sink { [weak node, weak chat] blocks in
                if blocks.isEmpty, let chat { node?.capture(chat) }
            }.store(in: &node.subscriptions)
            chat.$subagents.combineLatest(chat.$asyncTasks).throttle(for: .milliseconds(180), scheduler: RunLoop.main, latest: true)
                .sink { [weak self, weak node, weak chat] agents, tasks in
                    guard let node, let chat else { return }
                    self?.updateAgents(agents, tasks: tasks, parent: node, chat: chat)
                }.store(in: &node.subscriptions)
        }
        let real = nodes.filter { $0.agent == nil && $0.assistant == nil }
        let byKey = Dictionary(uniqueKeysWithValues: real.map { ($0.id, $0) })
        for group in LiveOverviewGrouping.build(items: real.map(\.item), parentLookup: parentID) {
            for child in group.children {
                if let node = byKey[child.key] { link(node, to: group.primary.key) }
            }
        }
        for child in nodes where child.agent != nil {
            guard let cid = child.agent?.childConversationId ?? child.item.conversationId, let parent = child.parent,
                  let joined = real.first(where: { $0.item.serverId == child.item.serverId && $0.item.conversationId == cid }) else { continue }
            link(joined, to: parent)
            close(child)
        }
        for node in real where !node.ended && !keys.contains(node.id) {
            var state = node.item.state
            state.activityState = CodegActivityState.completed
            state.phaseLabel = "已结束"
            finish(node.item.replacing(state: state))
        }
    }

    private func link(_ node: OverviewNode, to parent: String) {
        guard node.id != parent, node.parent != parent else { return }
        node.parent = parent
        objectWillChange.send()
    }

    private func updateAgents(_ agents: [SubagentItem], tasks: [AsyncTaskRecord], parent: OverviewNode, chat: ChatSession) {
        guard nodes.contains(where: { $0 === parent }), !agents.isEmpty || !tasks.isEmpty else { return }
        let tools = Set((chat.liveBlocks.isEmpty ? parent.frozen : chat.liveBlocks).compactMap { block -> String? in
            if case .toolCall(let info) = block.kind { return info.id }; return nil
        })
        let resolved = chat.projectedChildren(agents, tasks: tasks)
        let ids = Set(resolved.map(\.id))
        for node in nodes where node.parent == parent.id && node.agent != nil {
            if let agent = node.agent, !ids.contains(agent.id), agents.contains(where: { $0.id == agent.id }) ||
                resolved.contains(where: { $0.childSessionId != nil && $0.childSessionId == agent.childSessionId }) {
                close(node)
            }
        }
        for agent in resolved {
            let source = parent.item
            let key = parent.id + "/agent/" + agent.id
            let existing = nodes.first { $0.id == key }
            if let cid = agent.childConversationId, hidden.contains("\(source.serverId.uuidString.lowercased())|\(cid)") { continue }
            if let cid = agent.childConversationId, let real = nodes.first(where: {
                $0.agent == nil && $0.item.serverId == source.serverId && $0.item.conversationId == cid
            }) {
                link(real, to: parent.id)
                if let existing { close(existing) }
                continue
            }
            // A delegation receipt represents a real child, never an additional inline session.
            if agent.childConversationId != nil {
                if let existing { close(existing) }
                continue
            }
            guard !hidden.contains(key) else { continue }
            if existing == nil && !agent.isRunning && agent.childSessionId == nil {
                guard case .inlineTool(let id) = agent.source, tools.contains(id) else { continue }
            }
            if let existing {
                existing.session = chat
                existing.nativeProvider = chat.agentType
                if existing.agent != agent { existing.agent = agent }
            } else {
                let item = LiveActivitySnapshot(key: key, serverId: source.serverId, serverName: source.serverName,
                    sessionId: agent.childSessionId ?? agent.id, conversationId: agent.childConversationId,
                    sessionTitle: agent.title, state: source.state, relevanceScore: 0)
                let child = OverviewNode(item, parent: parent.id, agent: agent)
                child.session = chat
                child.nativeProvider = chat.agentType
                nodes.append(child)
            }
        }
    }
}

extension LiveActivitySnapshot {
    func replacing(state: CodegActivityAttributes.ContentState) -> Self {
        Self(key: key, serverId: serverId, serverName: serverName, sessionId: sessionId,
             conversationId: conversationId, sessionTitle: sessionTitle, state: state, relevanceScore: relevanceScore)
    }
}
