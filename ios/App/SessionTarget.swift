import Foundation

struct SessionTarget: Equatable {
    var serverId: String?
    var sessionId: String
    var workspaceId: String?
    var agent: String?
}

extension ActivityCoordinator {
    static func parse(_ url: URL) -> SessionTarget? {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "codeg" { return parseCodeg(url) }
        if scheme == "http" || scheme == "https" { return parseWeb(url) }
        return nil
    }

    private static func parseCodeg(_ url: URL) -> SessionTarget? {
        let host = (url.host ?? "").lowercased()
        let parts = url.path.split(separator: "/").map(String.init)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let serverId = query(items, "serverId") ?? query(items, "server") ?? query(items, "server_id")
        let agent = query(items, "agent")
        if host == "session" || parts.first?.lowercased() == "session" {
            let rawParts = host == "session" ? parts : Array(parts.dropFirst())
            guard rawParts.count == 1, let sessionId = sessionRef(rawParts[0]) else { return nil }
            return SessionTarget(serverId: serverId, sessionId: sessionId, workspaceId: query(items, "folderId"), agent: agent)
        }
        if host == "workspace" || parts.first?.lowercased() == "workspace" {
            let session = query(items, "conversationId") ?? query(items, "conversation_id") ?? query(items, "sessionId")
            guard let session, let sessionId = sessionRef(session) else { return nil }
            return SessionTarget(
                serverId: serverId,
                sessionId: sessionId,
                workspaceId: query(items, "folderId") ?? query(items, "folder_id"),
                agent: agent
            )
        }
        return nil
    }

    private static func parseWeb(_ url: URL) -> SessionTarget? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let session = query(items, "conversationId") ?? query(items, "conversation_id") ?? query(items, "sessionId") ?? query(items, "session_id")
        guard let session, let sessionId = sessionRef(session) else { return nil }
        return SessionTarget(
            serverId: query(items, "serverId") ?? query(items, "server"),
            sessionId: sessionId,
            workspaceId: query(items, "folderId") ?? query(items, "folder_id"),
            agent: query(items, "agent")
        )
    }

    private static func query(_ items: [URLQueryItem], _ name: String) -> String? {
        guard let value = items.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.value else { return nil }
        let decoded = value.removingPercentEncoding ?? value
        return bridgeString(decoded)
    }

    private static func sessionRef(_ raw: String) -> String? {
        let decoded = raw.removingPercentEncoding ?? raw
        let text = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || text.count > 256 || text == "." || text == ".." { return nil }
        if text.contains("/") || text.contains("\\") || text.contains("\u{0000}") { return nil }
        return text
    }
}
