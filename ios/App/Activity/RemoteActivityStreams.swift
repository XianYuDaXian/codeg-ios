import Foundation

/// The server index supplies identity and lifecycle; the existing ACP owner supplies steps and actions.
@MainActor
final class RemoteActivityStreams {
    private var desired: [UUID: [Int: RemoteActivityEntry]] = [:]
    private var observers: [UUID: [Int: ChatSession]] = [:]
    private var detachTasks: [UUID: [Int: Task<Void, Never>]] = [:]
    private var lookups: [UUID: Task<Void, Never>] = [:]
    private var metadataTasks: [UUID: Task<Void, Never>] = [:]
    private var metadataCache: [UUID: (fetchedAt: Date, rows: [Int: DbConversationSummary])] = [:]
    var emit: ((UUID, ActivitySignal) -> Void)?
    var onStatusChanged: ((UUID, Int, String) -> Void)?
    var displayNameForAgent: ((String) -> String)?

    func session(server: UUID, id: Int) -> ChatSession? { observers[server]?[id] }

    func cachedSummary(server: UUID, id: Int) -> DbConversationSummary? {
        metadataCache[server]?.rows[id]
    }

    func detach(server: UUID, id: Int) {
        desired[server]?.removeValue(forKey: id)
        detachTasks[server]?.removeValue(forKey: id)?.cancel()
        observers[server]?.removeValue(forKey: id)?.stop()
    }

    /// Promotes a live observer into an interactive foreground ChatSession without closing its WebSocket.
    func take(server: UUID, id: Int) -> ChatSession? {
        desired[server]?.removeValue(forKey: id)
        detachTasks[server]?.removeValue(forKey: id)?.cancel()
        guard let observer = observers[server]?.removeValue(forKey: id) else { return nil }
        observer.onActivity = nil
        observer.onConversationStatusChanged = nil
        observer.onTurnStartedChanged = nil
        observer.onStopped = nil
        return observer
    }

    func prewarmAllHistories() {
        for sessions in observers.values {
            for observer in sessions.values {
                observer.prewarmHistoryIfNeeded()
            }
        }
    }

    func remove(server: UUID) {
        lookups.removeValue(forKey: server)?.cancel()
        metadataTasks.removeValue(forKey: server)?.cancel()
        metadataCache[server] = nil
        desired[server] = nil
        if let pending = detachTasks.removeValue(forKey: server) {
            for task in pending.values { task.cancel() }
        }
        let sessions = observers.removeValue(forKey: server) ?? [:]
        for session in sessions.values { session.stop() }
    }

    func ensureAllAlive() {
        for sessions in observers.values {
            for observer in sessions.values {
                observer.ensureObserverAlive()
            }
        }
    }

    func sync(server: UUID, entries: [RemoteActivityEntry], client: CodegClient?) {
        guard let client else { remove(server: server); return }
        var nextDesired: [Int: RemoteActivityEntry] = [:]
        for entry in entries {
            if let id = entry.conversationId {
                nextDesired[id] = entry
            }
        }
        desired[server] = nextDesired

        let existing = observers[server] ?? [:]
        for (id, entry) in nextDesired {
            detachTasks[server]?.removeValue(forKey: id)?.cancel()
            if let observer = existing[id] {
                if let expectedConn = entry.connectionId, !expectedConn.isEmpty,
                   let currentConn = observer.connectionId, !currentConn.isEmpty,
                   currentConn != expectedConn {
                    observers[server]?.removeValue(forKey: id)?.stop()
                } else {
                    observer.ensureObserverAlive()
                }
            }
        }

        let attachedAfterCheck = Set((observers[server] ?? [:]).keys)
        for id in attachedAfterCheck.subtracting(nextDesired.keys) {
            scheduleDetachIfNeeded(server: server, id: id)
        }

        let missing = Set(nextDesired.keys).subtracting(attachedAfterCheck)
        guard !missing.isEmpty else { return }

        var needsFallback = false
        var needsMetadata: Set<Int> = []
        let cachedRows = metadataCache[server]?.rows ?? [:]
        for id in missing {
            guard let entry = nextDesired[id] else { continue }
            if let connection = entry.connectionId, !connection.isEmpty {
                let row = cachedRows[id]
                attachObserver(server: server, id: id, connection: connection, row: row, client: client)
                if row == nil || (row?.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false) {
                    needsMetadata.insert(id)
                }
            } else {
                needsFallback = true
            }
        }

        if !needsMetadata.isEmpty {
            scheduleMetadataRefresh(server: server, ids: needsMetadata, client: client)
        }
        if needsFallback {
            scheduleFallbackLookup(server: server, client: client)
        }
    }

    private func attachObserver(
        server: UUID,
        id: Int,
        connection: String,
        row: DbConversationSummary?,
        client: CodegClient
    ) {
        detachTasks[server]?.removeValue(forKey: id)?.cancel()
        let rawAgent = row?.agentType ?? "agent"
        let displayAgent = row.map { displayNameForAgent?($0.agentType) ?? $0.agentType.capitalized } ?? "Codeg"
        let observer = ChatSession(
            client: client,
            serverId: server,
            agentType: rawAgent,
            agentDisplayName: displayAgent,
            conversation: row,
            folder: nil,
            initialConversationId: id
        )
        observers[server, default: [:]][id] = observer
        observer.onActivity = { [weak self, weak observer] signal in
            guard let self, let observer, self.session(server: server, id: id) === observer,
                  signal.sessionId == String(id) else { return }
            self.emit?(server, signal)
        }
        observer.onConversationStatusChanged = { [weak self, weak observer] cid, status in
            guard let self, let observer, self.session(server: server, id: id) === observer else { return }
            self.onStatusChanged?(server, cid, status)
        }
        observer.onTurnStartedChanged = { [weak self, weak observer] _, ms in
            guard let self, let observer, self.session(server: server, id: id) === observer else { return }
            if ms == nil, self.desired[server]?[id] == nil {
                self.scheduleDetachIfNeeded(server: server, id: id, delaySeconds: 4)
            }
        }
        observer.onStopped = { [weak self, weak observer] in
            if let observer, self?.session(server: server, id: id) === observer {
                self?.observers[server]?[id] = nil
                self?.detachTasks[server]?.removeValue(forKey: id)?.cancel()
            }
        }
        observer.observeActivity(connection: connection)
        observer.prewarmHistoryIfNeeded()
    }

    private func scheduleDetachIfNeeded(server: UUID, id: Int, delaySeconds: Double = 15) {
        guard let observer = observers[server]?[id] else { return }
        if !observer.isPrompting && observer.turnStartedAtMs == nil &&
            observer.pendingPermission == nil && observer.pendingQuestion == nil && observer.pendingPlanApproval == nil {
            if detachTasks[server]?[id] == nil && delaySeconds >= 15 {
                observers[server]?.removeValue(forKey: id)?.stop()
                return
            }
        }
        detachTasks[server]?[id]?.cancel()
        detachTasks[server, default: [:]][id] = Task { [weak self, weak observer] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, let self, let observer else { return }
            self.detachTasks[server]?[id] = nil
            guard self.desired[server]?[id] == nil, self.observers[server]?[id] === observer else { return }
            self.observers[server]?.removeValue(forKey: id)?.stop()
        }
    }

    private func scheduleMetadataRefresh(server: UUID, ids: Set<Int>, client: CodegClient) {
        guard metadataTasks[server] == nil else { return }
        metadataTasks[server] = Task { [weak self] in
            defer { if !Task.isCancelled { self?.metadataTasks[server] = nil } }
            guard let rows = try? await client.listAllConversations(), !Task.isCancelled, let self else { return }
            let byId = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            self.metadataCache[server] = (Date(), byId)
            let targets = ids.union(Set((self.observers[server] ?? [:]).keys))
            for id in targets {
                guard let row = byId[id], let observer = self.observers[server]?[id] else { continue }
                let display = self.displayNameForAgent?(row.agentType) ?? row.agentType.capitalized
                observer.applyRemoteMetadata(
                    title: row.title,
                    agentType: row.agentType,
                    agentDisplayName: display,
                    externalId: row.externalId,
                    folderId: row.folderId,
                    parentId: row.parentId
                )
            }
        }
    }

    private func scheduleFallbackLookup(server: UUID, client: CodegClient) {
        guard lookups[server] == nil else { return }
        lookups[server] = Task { [weak self] in
            defer { if !Task.isCancelled { self?.lookups[server] = nil } }
            for _ in 0..<2 {
                guard !Task.isCancelled, let self else { return }
                let attached = Set((self.observers[server] ?? [:]).keys)
                let wanted = self.desired[server] ?? [:]
                let missing = Set(wanted.keys).subtracting(attached).filter {
                    let conn = wanted[$0]?.connectionId ?? ""
                    return conn.isEmpty
                }
                guard !missing.isEmpty else { return }

                let byId: [Int: DbConversationSummary]
                if let cached = self.metadataCache[server],
                   Date().timeIntervalSince(cached.fetchedAt) < 60,
                   missing.allSatisfy({ cached.rows[$0] != nil }) {
                    byId = cached.rows
                } else if let rows = try? await client.listAllConversations(), !Task.isCancelled {
                    let fresh = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
                    self.metadataCache[server] = (Date(), fresh)
                    byId = fresh
                } else {
                    return
                }

                for id in missing {
                    guard !Task.isCancelled,
                          self.desired[server]?[id] != nil,
                          self.observers[server]?[id] == nil,
                          let row = byId[id] else { continue }
                    guard let found = try? await client.findConversationConnection(
                        conversationId: id, agentType: row.agentType, sessionId: row.externalId, follow: true),
                        let connection = found.connectionId, !connection.isEmpty,
                        !Task.isCancelled,
                        self.desired[server]?[id] != nil,
                        self.observers[server]?[id] == nil else { continue }
                    self.attachObserver(server: server, id: id, connection: connection, row: row, client: client)
                }
            }
        }
    }
}