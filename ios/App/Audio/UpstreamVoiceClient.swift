import Foundation

struct VoiceStartResponse: Decodable, Equatable, Sendable {
    let sessionId: String
    let live: Bool
}

struct VoicePartialText: Decodable, Equatable, Sendable {
    let stable: String
    let tail: String

    var combined: String { stable + tail }
}

struct VoiceAppendResponse: Decodable, Equatable, Sendable {
    let expectedOffset: UInt64
    let partial: VoicePartialText?
}

struct VoiceTranscriptResponse: Decodable, Equatable, Sendable {
    let text: String
    let language: String?
    let cutShort: Bool

    init(text: String, language: String? = nil, cutShort: Bool = false) {
        self.text = text
        self.language = language
        self.cutShort = cutShort
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        language = try c.decodeIfPresent(String.self, forKey: .language)
        cutShort = try c.decodeIfPresent(Bool.self, forKey: .cutShort) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case text, language, cutShort
    }
}

struct VoicePolishPrepareResponse: Decodable, Equatable, Sendable {
    let polishId: String
}

struct VoicePolishResponse: Decodable, Equatable, Sendable {
    let text: String
}

enum UpstreamVoiceError: Error, LocalizedError, Equatable {
    case badURL
    case sessionGone
    case invalidResponse
    case server(code: String?, message: String)

    var errorDescription: String? {
        switch self {
        case .badURL: return "服务端地址无效"
        case .sessionGone: return "语音会话已过期，请重试"
        case .invalidResponse: return "语音服务响应无效"
        case .server(_, let message): return message
        }
    }
}

/// HTTP client for Codeg upstream `/api/voice_*` endpoints.
final class UpstreamVoiceClient: @unchecked Sendable {
    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        let config = configuration
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 90
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
    }

    func invalidate() {
        session.invalidateAndCancel()
    }

    func start(
        baseURL: String,
        token: String,
        clientId: String,
        language: String?,
        hints: [String] = []
    ) async throws -> VoiceStartResponse {
        var params: [String: Any] = [
            "clientId": clientId,
            "hints": hints,
        ]
        if let language, !language.isEmpty {
            params["language"] = language
        }
        return try await postJSON(
            baseURL: baseURL,
            token: token,
            command: "voice_start",
            body: ["params": params],
            timeout: 20
        )
    }

    func append(
        baseURL: String,
        token: String,
        sessionId: String,
        offset: UInt64,
        pcm: Data
    ) async throws -> VoiceAppendResponse {
        guard let url = AudioProtocol.voiceEndpoint(baseURL: baseURL, command: "voice_append"),
              let encodedArgs = AudioProtocol.encodeBinaryArgs(sessionId: sessionId, offset: offset) else {
            throw UpstreamVoiceError.badURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(encodedArgs, forHTTPHeaderField: AudioProtocol.binaryArgsHeader)
        applyAuth(to: &request, token: token)
        request.httpBody = pcm

        let (data, response) = try await session.data(for: request)
        try validate(data: data, response: response)
        return try decode(VoiceAppendResponse.self, from: data)
    }

    func finish(
        baseURL: String,
        token: String,
        sessionId: String,
        totalSamples: UInt64
    ) async throws -> VoiceTranscriptResponse {
        try await postJSON(
            baseURL: baseURL,
            token: token,
            command: "voice_finish",
            body: [
                "params": [
                    "sessionId": sessionId,
                    "totalSamples": totalSamples,
                ]
            ],
            timeout: 90
        )
    }

    func cancel(baseURL: String, token: String, id: String) async {
        guard !id.isEmpty,
              let url = AudioProtocol.voiceEndpoint(baseURL: baseURL, command: "voice_cancel"),
              let body = try? AudioProtocol.jsonData(["id": id]) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(to: &request, token: token)
        request.httpBody = body
        _ = try? await session.data(for: request)
    }

    private func postJSON<T: Decodable>(
        baseURL: String,
        token: String,
        command: String,
        body: [String: Any],
        timeout: TimeInterval
    ) async throws -> T {
        guard let url = AudioProtocol.voiceEndpoint(baseURL: baseURL, command: command) else {
            throw UpstreamVoiceError.badURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(to: &request, token: token)
        request.httpBody = try AudioProtocol.jsonData(body)

        let (data, response) = try await session.data(for: request)
        try validate(data: data, response: response)
        return try decode(T.self, from: data)
    }

    private func applyAuth(to request: inout URLRequest, token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let bearer = trimmed.hasPrefix("Bearer ") ? trimmed : "Bearer \(trimmed)"
        request.setValue(bearer, forHTTPHeaderField: "Authorization")
    }

    private func validate(data: Data, response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw UpstreamVoiceError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let code = AudioProtocol.voiceErrorCode(data: data)
            if http.statusCode == 404 && code == "voice.session_gone" {
                throw UpstreamVoiceError.sessionGone
            }
            let message = AudioProtocol.voiceErrorMessage(data: data, status: http.statusCode)
            throw UpstreamVoiceError.server(code: code, message: message)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw UpstreamVoiceError.invalidResponse
        }
    }
}