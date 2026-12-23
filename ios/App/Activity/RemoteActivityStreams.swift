import Foundation

/// The server index supplies identity and lifecycle; the existing ACP owner supplies steps and actions.
@MainActor
final class RemoteActivityStreams {
    private var desired: [UUID: Set<Int>] = [:]
    private var observers: [UUID: [Int: ChatSession]] = [:]
    private var lookups: [UUID: Task<Void, Never>] = [:]
    var emit: ((UUID, ActivitySignal) -> Void)?
    var onStatusChanged: ((UUID, Int, String) -> Void)?

    func session(server: UUID, id: Int) -> ChatSession? { observers[server]?[id] }

    func detach(server: UUID, id: Int) {
        desired[server]?.remove(id)
        observers[server]?.removeValue(forKey: id)?.stop()
    }

    func remove(server: UUID) {
        lookups.removeValue(forKey: server)?.cancel()
        desired[server] = nil
        let sessions = observers.removeValue(forKey: server) ?? [:]
        for session in sessions.values { session.stop() }
    }

    func sync(server: UUID, ids: Set<Int>, client: CodegClient?) {
        guard let client, !ids.isEmpty else { remove(server: server); return }
        desired[server] = ids
        let attached = Set((observers[server] ?? [:]).keys)
        for id in attached.subtracting(ids) { detach(server: server, id: id) }
        let missing = ids.subtracting(attached)
        guard !missing.isEmpty, lookups[server] == nil else { return }
        lookups[server] = Task { [weak self] in
            defer { if !Task.isCancelled { self?.lookups[server] = nil } }
            guard let rows = try? await client.listAllConversations(), !Task.isCancelled else { return }
            for row in rows where missing.contains(row.id) {
                let id = row.id
                guard !Task.isCancelled, self?.desired[server]?.contains(id) == true else { continue }
                guard let connection = try? await client.findConnectionForConversation(
                    conversationId: id, agentType: row.agentType, sessionId: row.externalId),
                    !Task.isCancelled, let self, self.desired[server]?.contains(id) == true else { continue }
                let observer = ChatSession(client: client, serverId: server, agentType: row.agentType,
                    agentDisplayName: row.agentType, conversation: row, folder: nil)
                self.observers[server, default: [:]][id] = observer
                observer.onActivity = { [weak self, weak observer] signal in
                    guard let self, let observer, self.session(server: server, id: id) === observer,
                          signal.sessionId == String(id) else { return }
                    self.emit?(server, signal)
                }
                observer.onConversationStatusChanged = { [weak self, weak observer] cid, status in
                    guard let self, let observer, self.session(server: server, id: id) === observer else { return }
                    self.onStatusChanged?(server, cid, status)
                }
                observer.onStopped = { [weak self, weak observer] in
                    if let observer, self?.session(server: server, id: id) === observer {
                        self?.observers[server]?[id] = nil
                    }
                }
                observer.observeActivity(connection: connection)
            }
        }
    }
}
