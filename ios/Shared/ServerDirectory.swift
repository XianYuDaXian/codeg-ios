import Foundation

struct CachedServer: Codable, Equatable {
    var id: String
    var name: String
}

struct CachedSession: Codable, Equatable {
    var id: String
    var name: String
    var serverId: String
    var usedAt: TimeInterval
}

struct SharedDirectoryState: Codable, Equatable {
    var servers: [CachedServer]
    var sessions: [CachedSession]
    var activeServerId: String?
    var currentSession: String? = nil

    static let empty = SharedDirectoryState(servers: [], sessions: [], activeServerId: nil)
}

/// Minimal server and recent-session cache for the share extension.
/// Tokens and upload credentials are never written here.
enum ServerDirectory {
    private static var stateURL: URL? {
        guard let root = try? CodegShared.supportURL() else { return nil }
        return root.appendingPathComponent("directory-state.json")
    }

    static func load() -> SharedDirectoryState {
        guard let url = stateURL, FileManager.default.fileExists(atPath: url.path) else {
            return .empty
        }
        do {
            return try CodegDisk.coordinatedWrite(url) { readURL in
                let data = try Data(contentsOf: readURL)
                return try JSONDecoder().decode(SharedDirectoryState.self, from: data)
            }
        } catch {
            return .empty
        }
    }

    static func publish(servers raw: [[String: String]]) {
        let servers: [CachedServer] = raw.compactMap { row in
            guard let id = row["id"], CodegNames.isServerID(id) else { return nil }
            let name = row["name"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (name?.isEmpty == false ? name! : id)
            return CachedServer(id: id, name: String(title.prefix(80)))
        }
        let ids = Set(servers.map { $0.id.lowercased() })
        update { state in
            state.servers = servers
            state.sessions.removeAll { !ids.contains($0.serverId.lowercased()) }
            if let active = state.activeServerId, !ids.contains(active.lowercased()) {
                state.activeServerId = nil
            }
        }
    }

    static func remember(sessionID: String, name: String, serverID: String) {
        guard CodegNames.isSessionID(sessionID), CodegNames.isServerID(serverID) else { return }
        update { state in
            state.sessions.removeAll {
                CodegNames.sameID($0.serverId, serverID) && CodegNames.sameID($0.id, sessionID)
            }
            state.sessions.append(CachedSession(
                id: sessionID,
                name: String((name.isEmpty ? sessionID : name).prefix(80)),
                serverId: serverID,
                usedAt: Date().timeIntervalSince1970
            ))
            let mine = state.sessions
                .filter { CodegNames.sameID($0.serverId, serverID) }
                .sorted { $0.usedAt > $1.usedAt }
                .prefix(8)
            let keep = Set(mine.map { $0.serverId.lowercased() + "\n" + $0.id })
            state.sessions.removeAll { item in
                CodegNames.sameID(item.serverId, serverID)
                    && !keep.contains(item.serverId.lowercased() + "\n" + item.id)
            }
        }
    }

    static func replaceSessions(_ raw: [[String: Any]], serverID: String) {
        guard CodegNames.isServerID(serverID) else { return }
        var next: [CachedSession] = []
        for (index, row) in raw.prefix(40).enumerated() {
            let id = (row["id"] as? String) ?? (row["sessionId"] as? String) ?? ""
            guard CodegNames.isSessionID(id) else { continue }
            let name = (row["name"] as? String) ?? (row["title"] as? String) ?? id
            next.append(CachedSession(
                id: id,
                name: String(name.prefix(80)),
                serverId: serverID,
                usedAt: Date().timeIntervalSince1970 - Double(index)
            ))
        }
        update { state in
            state.sessions.removeAll { CodegNames.sameID($0.serverId, serverID) }
            state.sessions.append(contentsOf: next)
        }
    }

    static func setActiveServer(_ serverID: String?) {
        guard serverID == nil || CodegNames.isServerID(serverID ?? "") else { return }
        update { state in
            if state.activeServerId?.lowercased() != serverID?.lowercased() { state.currentSession = nil }
            state.activeServerId = serverID
        }
    }

    static func setCurrentSession(_ id: String?, server: String) {
        update { state in
            guard let active = state.activeServerId, CodegNames.sameID(active, server) else { return }
            state.currentSession = id
        }
    }

    static func sessions(for serverID: String) -> [CachedSession] {
        load().sessions
            .filter { CodegNames.sameID($0.serverId, serverID) }
            .sorted { $0.usedAt > $1.usedAt }
    }

    private static func update(_ body: (inout SharedDirectoryState) -> Void) {
        guard let url = stateURL else { return }
        if !FileManager.default.fileExists(atPath: url.path) {
            try? CodegDisk.durableWrite(Data("{}".utf8), to: url)
        }
        try? CodegDisk.coordinatedWrite(url) { writeURL in
            let existing: SharedDirectoryState
            if let data = try? Data(contentsOf: writeURL),
               let decoded = try? JSONDecoder().decode(SharedDirectoryState.self, from: data) {
                existing = decoded
            } else {
                existing = .empty
            }
            var state = existing
            body(&state)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try CodegDisk.durableWrite(try encoder.encode(state), to: writeURL)
        }
    }
}
