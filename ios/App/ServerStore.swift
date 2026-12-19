import Foundation
import Security

struct ServerMemory: Codable, Equatable {
    var sessionId: String?
    var workspaceId: String?
    var draft: String?

    static let empty = ServerMemory(sessionId: nil, workspaceId: nil, draft: nil)
}

struct CodegServer: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var baseURL: String
    var speechURL: String
    var pinned: Bool
    var sortIndex: Int
    var trusted: Bool
    var latencyMs: Int?
    var lastUsedAt: Date?
    var memory: ServerMemory
}

struct ServerDraft {
    var id: UUID?
    var name: String
    var baseURL: String
    var speechURL: String
    var pinned: Bool
}

private struct ServerFile: Codable {
    var activeId: UUID?
    var previousId: UUID?
    var servers: [CodegServer]
}

private struct StoredCredential: Codable {
    var token: String
}

@MainActor
final class ServerStore {
    private(set) var servers: [CodegServer] = []
    var activeId: UUID?
    var previousId: UUID?
    private(set) var lastError: String?
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    func load() {
        do {
            let url = try CodegPaths.storeFile()
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            let data = try Data(contentsOf: url)
            let file = try decoder.decode(ServerFile.self, from: data)
            servers = file.servers
            activeId = file.activeId
            previousId = file.previousId
            lastError = nil
        } catch {
            lastError = "服务器配置读不出来，已从空白名单开始。"
            servers = []
            activeId = nil
            previousId = nil
        }
    }

    func save() {
        do {
            let url = try CodegPaths.storeFile()
            let file = ServerFile(activeId: activeId, previousId: previousId, servers: servers)
            let data = try encoder.encode(file)
            try data.write(to: url, options: .atomic)
            lastError = nil
        } catch {
            lastError = "服务器配置没有写进磁盘。"
        }
    }

    func server(_ id: UUID) -> CodegServer? {
        servers.first { $0.id == id }
    }

    func upsert(_ server: CodegServer) {
        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            servers[index] = server
        } else {
            var created = server
            created.sortIndex = (servers.map(\.sortIndex).max() ?? -1) + 1
            servers.append(created)
        }
        save()
    }

    func update(_ id: UUID, _ body: (inout CodegServer) -> Void) {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        body(&servers[index])
        save()
    }

    func remove(_ id: UUID) {
        servers.removeAll { $0.id == id }
        if activeId == id { activeId = nil }
        if previousId == id { previousId = nil }
        deleteToken(id)
        save()
    }

    func displayOrder() -> [CodegServer] {
        servers.sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned && !rhs.pinned }
            let left = lhs.lastUsedAt ?? .distantPast
            let right = rhs.lastUsedAt ?? .distantPast
            if left != right { return left > right }
            if lhs.sortIndex != rhs.sortIndex { return lhs.sortIndex < rhs.sortIndex }
            return lhs.name < rhs.name
        }
    }

    func manualOrder() -> [CodegServer] {
        servers.sorted { $0.sortIndex < $1.sortIndex }
    }

    func summaries() -> [[String: String]] {
        displayOrder().map { ["id": $0.id.uuidString, "name": $0.name] }
    }

    func setToken(_ token: String, for id: UUID) {
        guard !token.isEmpty, server(id) != nil,
              let data = try? encoder.encode(StoredCredential(token: token)) else { return }
        KeychainStore.write(data, account: id.uuidString)
    }

    func token(for id: UUID) -> String? {
        guard let data = KeychainStore.read(account: id.uuidString),
              let credential = try? decoder.decode(StoredCredential.self, from: data) else { return nil }
        return credential.token.isEmpty ? nil : credential.token
    }

    func deleteToken(_ id: UUID) {
        KeychainStore.delete(account: id.uuidString)
    }
}

enum ServerProbe {
    static func ping(_ base: String, token: String?) async -> Result<Int, Error> {
        guard let url = URL(string: base) else {
            return .failure(ProbeError.badURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let started = Date()
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode < 500 else {
                return .failure(ProbeError.unreachable)
            }
            return .success(max(0, Int(Date().timeIntervalSince(started) * 1000)))
        } catch {
            return .failure(error)
        }
    }

    enum ProbeError: LocalizedError {
        case badURL
        case unreachable
        var errorDescription: String? {
            switch self {
            case .badURL: return "地址无效"
            case .unreachable: return "服务器没有正常响应"
            }
        }
    }
}

private enum KeychainStore {
    static let service = "dev.codeg.ios.server-credential"

    static func write(_ data: Data, account: String) {
        delete(account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func read(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
