import Foundation

typealias NativeEmit = (String, String, [String: Any]) -> Void

enum Bridge {
    static let version = 1
    static let handler = "codeg"
    static let hello = "hello"
    static let speechStart = "speech.start"
    static let speechStop = "speech.stop"
    static let speechCancel = "speech.cancel"
    static let speechDelta = "speech.delta"
    static let speechMode = "speech.mode"
    static let speechPreview = "speech.preview"
    static let speechFinal = "speech.final"
    static let ttsPlay = "tts.play"
    static let ttsPause = "tts.pause"
    static let ttsResume = "tts.resume"
    static let ttsStop = "tts.stop"
    static let ttsState = "tts.state"
    static let sidebarOpen = "sidebar.open"
    static let auxOpen = "aux.open"
    static let shareText = "share.text"
    static let filesPick = "files.pick"
    static let filesList = "files.list"
    static let filesImport = "files.import"
    static let filesAck = "files.ack"
    static let filesPreview = "files.preview"
    static let activityUpdate = "activity.update"
    static let sessionOpen = "session.open"
    static let menuShow = "menu.show"
    static let menuResult = "menu.result"
    static let error = "error"
    static let types = [
        hello, speechStart, speechStop, speechCancel, speechMode, speechDelta, speechPreview, speechFinal,
        ttsPlay, ttsPause, ttsResume, ttsStop, ttsState, sidebarOpen, auxOpen,
        shareText, filesPick, filesList, filesImport, filesAck, filesPreview,
        activityUpdate, "activity.configure", "files.items", "files.imported", "files.session", sessionOpen, menuShow, menuResult, error,
    ]
    static let uploadBytes = 20 * 1024 * 1024
    static let previewBytes = 200 * 1024 * 1024
}

struct ServerContext: Equatable {
    var serverId: String = ""
    var baseURL: String = ""
    var speechURL: String = ""
    var name: String = ""

    static func make(_ server: CodegServer) -> ServerContext {
        ServerContext(
            serverId: server.id.uuidString,
            baseURL: server.baseURL,
            speechURL: server.speechURL,
            name: server.name
        )
    }
}

enum CodegPaths {
    static func support() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = base.appendingPathComponent("codeg-ios", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func storeFile() throws -> URL {
        try support().appendingPathComponent("servers.json")
    }

    static func inbox(_ serverId: String) throws -> URL {
        let dir = try support().appendingPathComponent("inbox/\(serverId)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func incoming() throws -> URL {
        let dir = try support().appendingPathComponent("incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

func bridgeString(_ value: Any?) -> String? {
    switch value {
    case let text as String:
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    case let number as NSNumber:
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        return number.stringValue
    default:
        return nil
    }
}

func bridgeBool(_ value: Any?) -> Bool {
    if let flag = value as? Bool { return flag }
    if let number = value as? NSNumber { return number.boolValue }
    return false
}

func bridgeStrings(_ value: Any?) -> [String] {
    if let list = value as? [String] { return list }
    if let list = value as? [Any] { return list.compactMap { bridgeString($0) } }
    return []
}

func bridgeObject(_ value: Any?) -> [String: Any] {
    if let dict = value as? [String: Any] { return dict }
    guard let dict = value as? NSDictionary else { return [:] }
    var out: [String: Any] = [:]
    for (key, item) in dict {
        if let key = key as? String { out[key] = item }
    }
    return out
}

func dispatchScript(type: String, id: String, payload: [String: Any]) -> String? {
    let detail: [String: Any] = ["type": type, "id": id, "payload": payload]
    guard let data = try? JSONSerialization.data(withJSONObject: detail),
          JSONSerialization.isValidJSONObject(detail) else { return nil }
    let encoded = data.base64EncodedString()
    return "window.dispatchEvent(new CustomEvent('codeg:native',{detail:JSON.parse(new TextDecoder().decode(Uint8Array.from(atob('\(encoded)'), c => c.charCodeAt(0))))}))"
}

func normalizeBaseURL(_ raw: String) -> String? {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { return nil }
    if !text.contains("://") { text = "https://\(text)" }
    guard var parts = URLComponents(string: text),
          let scheme = parts.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          let host = parts.host, !host.isEmpty,
          parts.user == nil, parts.password == nil else { return nil }
    parts.scheme = scheme
    parts.host = host.lowercased()
    parts.fragment = nil
    parts.query = nil
    if parts.path.count > 1, parts.path.hasSuffix("/") { parts.path.removeLast() }
    guard var absolute = parts.url?.absoluteString else { return nil }
    if (parts.path.isEmpty || parts.path == "/") && absolute.hasSuffix("/") {
        absolute.removeLast()
    }
    return absolute
}

func normalizeSpeechURL(_ raw: String) -> String? {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { return "" }
    guard let parts = URLComponents(string: text),
          let scheme = parts.scheme?.lowercased(),
          ["ws", "wss"].contains(scheme),
          let host = parts.host, !host.isEmpty,
          parts.user == nil, parts.password == nil else { return nil }
    return parts.url?.absoluteString
}

func originKey(_ raw: String) -> String? {
    guard let url = URL(string: raw), let key = originKey(url) else { return nil }
    return key
}

func originKey(_ url: URL) -> String? {
    guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
    let port = url.port ?? (scheme == "https" || scheme == "wss" ? 443 : 80)
    return "\(scheme)://\(host):\(port)"
}

func originsMatch(_ url: URL, _ base: String) -> Bool {
    guard let left = originKey(url), let right = originKey(base) else { return false }
    let l = left.replacingOccurrences(of: "wss://", with: "https://").replacingOccurrences(of: "ws://", with: "http://")
    let r = right.replacingOccurrences(of: "wss://", with: "https://").replacingOccurrences(of: "ws://", with: "http://")
    return l == r
}
