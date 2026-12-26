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

    func insertAssistant(_ node: OverviewNode) { nodes.append(node) }

    func removeAssistant(_ node: OverviewNode) {
        nodes.removeAll { $0.id == node.id }
        placements[node.id] = nil
        for child in nodes where child.parent == node.id { child.parent = nil }
    }

    func close(_ node: OverviewNode) {
        if active.contains(node.id) || node.agent != nil { hidden.insert(node.id) }
        nodes.removeAll { $0.id == node.id }
        placements[node.id] = nil
        drafts[node.id] = nil
    }

    func forget(server: UUID) {
        for node in nodes where node.item.serverId == server { close(node) }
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
        sync(items.filter { !$0.sessionId.hasPrefix("pa:") }, parentID: model.liveParentConversationId(for:), session: model.liveChatSession(for:))
        if visible {
            model.syncOverviewAssistants()
            for parent in nodes where parent.item.serverId != model.activeServerId {
                guard let bot = parent.assistant else { continue }
                for work in bot.currentWork {
                    if let id = work.conversationId, let child = nodes.first(where: { $0.item.serverId == parent.item.serverId && $0.item.conversationId == id }) {
                        link(child, to: parent.id)
                    }
                }
            }
        }
    }

    func sync(_ items: [LiveActivitySnapshot], parentID: (LiveActivitySnapshot) -> Int?,
              session: (LiveActivitySnapshot) -> ChatSession?) {
        guard visible || !nodes.isEmpty || !hidden.isEmpty else { return }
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
        guard !agents.isEmpty || !tasks.isEmpty else { return }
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
