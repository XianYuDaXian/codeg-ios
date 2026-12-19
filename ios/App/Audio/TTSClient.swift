import Foundation

enum TTSClientError: LocalizedError {
    case badURL
    case badAudio
    case status(String)

    var errorDescription: String? {
        switch self {
        case .badURL: return "朗读地址无效"
        case .badAudio: return "朗读返回的不是音频"
        case .status(let message): return message
        }
    }
}

/// POST `{text}` and keep the bearer token off redirects and other hosts.
final class TTSClient: NSObject, URLSessionTaskDelegate {
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    func fetch(baseURL: String, token: String, text: String) async throws -> URL {
        guard let request = AudioProtocol.ttsRequest(baseURL: baseURL, token: token, text: text) else {
            throw TTSClientError.badURL
        }
        let expectedHost = request.url?.host
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw TTSClientError.status("朗读失败")
        }
        if let host = http.url?.host, let expectedHost, host != expectedHost {
            throw TTSClientError.status("朗读被重定向")
        }
        guard (200...299).contains(http.statusCode) else {
            throw TTSClientError.status(AudioProtocol.httpErrorMessage(data: data, status: http.statusCode))
        }
        guard AudioProtocol.looksLikeMP3(data) else { throw TTSClientError.badAudio }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("codeg-tts-\(UUID().uuidString).mp3")
        try data.write(to: url, options: .atomic)
        return url
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func invalidate() {
        session.invalidateAndCancel()
    }
}
