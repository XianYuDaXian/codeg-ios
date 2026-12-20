import Foundation

enum SpeechSocketError: LocalizedError {
    case closed
    case timeout
    case connect
    case server(String)

    var errorDescription: String? {
        switch self {
        case .closed: return "语音连接已关闭"
        case .timeout: return "语音服务超时"
        case .connect: return "语音连接失败"
        case .server(let message): return message
        }
    }
}

/// Realtime transcription socket. Audio bytes start only after `session.updated`.
@MainActor
final class SpeechSocket: NSObject, URLSessionWebSocketDelegate {
    var onEvent: ((SpeechServerEvent) -> Void)?

    var onDisconnect: ((Error) -> Void)?
    private var heartbeat: Task<Void, Never>?
    private var awaitingPong = false

    func replacement() -> SpeechSocket { SpeechSocket(url: url, token: token) }

    private let url: URL
    private let token: String?
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var readTask: Task<Void, Never>?
    private var sawCreated = false
    private(set) var createdSessionType: String?
    private var sawUpdated = false
    private var createdWait: CheckedContinuation<Void, Error>?
    private var updatedWait: CheckedContinuation<Void, Error>?
    private var createdToken = UUID()
    private var updatedToken = UUID()
    private var intentionalClose = false
    var isClosed: Bool { finished }
    private var finished = false

    init(url: URL, token: String? = nil) {
        self.url = url
        self.token = token
    }

    func open() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 300
        configuration.waitsForConnectivity = true
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        let task: URLSessionWebSocketTask
        if let token, !token.isEmpty {
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let b64 = Data(token.utf8)
                .base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            request.setValue("codeg-events, codeg-token.\(b64)", forHTTPHeaderField: "Sec-WebSocket-Protocol")
            task = session.webSocketTask(with: request)
        } else {
            task = session.webSocketTask(with: url)
        }
        task.maximumMessageSize = 8_000_000
        self.session = session
        self.task = task
        task.resume()
        readTask = Task { [weak self] in
            await self?.readLoop()
        }
    }

    func waitCreated(seconds: Double = 10) async throws {
        guard !finished else { throw SpeechSocketError.closed }
        if sawCreated { return }
        try await suspend(seconds: seconds, isSet: { self.sawCreated }, current: \.createdWait, token: \.createdToken)
    }

    func waitUpdated(seconds: Double = 10) async throws {
        guard !finished else { throw SpeechSocketError.closed }
        if sawUpdated { return }
        try await suspend(seconds: seconds, isSet: { self.sawUpdated }, current: \.updatedWait, token: \.updatedToken)
    }

    func send(_ object: [String: Any]) async throws {
        guard let task, !finished else { throw SpeechSocketError.closed }
        let data = try AudioProtocol.jsonData(object)
        guard let text = String(data: data, encoding: .utf8) else { throw AudioProtocolError.invalidJSON }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.send(.string(text)) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func close() {
        heartbeat?.cancel()
        heartbeat = nil
        intentionalClose = true
        finished = true
        failWaiters(SpeechSocketError.closed)
        readTask?.cancel()
        readTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
    }

    nonisolated func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {}

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        Task { @MainActor in
            guard !self.intentionalClose else { return }
            self.fail(error ?? SpeechSocketError.connect)
        }
    }

    private func suspend(
        seconds: Double,
        isSet: @escaping () -> Bool,
        current: ReferenceWritableKeyPath<SpeechSocket, CheckedContinuation<Void, Error>?>,
        token: ReferenceWritableKeyPath<SpeechSocket, UUID>
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if isSet() {
                continuation.resume()
                return
            }
            let ticket = UUID()
            self[keyPath: token] = ticket
            self[keyPath: current] = continuation
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard self[keyPath: token] == ticket, self[keyPath: current] != nil else { return }
                self[keyPath: current] = nil
                continuation.resume(throwing: SpeechSocketError.timeout)
            }
        }
    }

    private func readLoop() async {
        guard let task else { return }
        while !finished && !Task.isCancelled {
            do {
                let message = try await task.receive()
                handle(message)
            } catch {
                if !intentionalClose && !finished {
                    fail(error)
                }
                return
            }
        }
    }

    private func handle(_ message: URLSessionWebSocketTask.Message) {
        let text: String?
        switch message {
        case .string(let value):
            text = value
        case .data(let data):
            text = String(data: data, encoding: .utf8)
        @unknown default:
            text = nil
        }
        guard let text, let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        switch AudioProtocol.interpret(object) {
        case .created(let sessionType):
            createdSessionType = sessionType
            sawCreated = true
            resume(&createdWait)
        case .updated:
            if !sawUpdated {
                heartbeat = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(nanoseconds: 8_000_000_000) } catch { return }
                        guard let self, !self.finished, let task = self.task else { return }
                        if self.awaitingPong { self.fail(SpeechSocketError.timeout); return }
                        self.awaitingPong = true
                        task.sendPing { [weak self] error in
                            Task { @MainActor in
                                self?.awaitingPong = false
                                if let error { self?.fail(error) }
                            }
                        }
                    }
                }
            }
            sawUpdated = true
            resume(&updatedWait)
        case .failure(let message):
            if createdWait != nil || updatedWait != nil {
                failWaiters(SpeechSocketError.server(message))
            }
            onEvent?(.failure(message))
        case .ignore:
            break
        case let other:
            onEvent?(other)
        }
    }

    private func resume(_ slot: inout CheckedContinuation<Void, Error>?) {
        slot?.resume()
        slot = nil
    }

    private func fail(_ error: Error) {
        guard !finished else { return }
        finished = true
        failWaiters(error)
        onDisconnect?(error)
    }

    private func failWaiters(_ error: Error) {
        let created = createdWait
        let updated = updatedWait
        createdWait = nil
        updatedWait = nil
        createdToken = UUID()
        updatedToken = UUID()
        created?.resume(throwing: error)
        updated?.resume(throwing: error)
    }
}
