import Foundation

@MainActor
final class CodegEventSocket: NSObject, URLSessionWebSocketDelegate {
    enum State: Equatable {
        case idle
        case connecting
        case open
        case closed
    }

    var onState: ((State) -> Void)?
    var onFrame: (([String: Any]) -> Void)?

    private let baseURL: String
    private let token: String
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var readTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var wanted = false
    private var generation = 0
    private var reconnectToken = UUID()
    private var backoff: Double = 1
    private(set) var state: State = .idle

    init(baseURL: String, token: String) {
        self.baseURL = baseURL
        self.token = token
        super.init()
    }

    nonisolated static func protocols(token: String) -> [String] {
        guard !token.isEmpty else { return ["codeg-events"] }
        return ["codeg-events", "codeg-token." + base64url(token)]
    }

    nonisolated static func eventsURL(baseURL: String) -> URL? {
        var text = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("https://") {
            text = "wss://" + text.dropFirst("https://".count)
        } else if text.hasPrefix("http://") {
            text = "ws://" + text.dropFirst("http://".count)
        } else if !text.hasPrefix("ws://") && !text.hasPrefix("wss://") {
            return nil
        }
        return URL(string: text + "/ws/events")
    }

    func connect() {
        wanted = true
        reconnectToken = UUID()
        reconnectTask?.cancel()
        reconnectTask = nil
        openSocket()
    }

    func disconnect() {
        wanted = false
        backoff = 1
        reconnectToken = UUID()
        reconnectTask?.cancel()
        reconnectTask = nil
        tearDown()
        setState(.closed)
    }

    func attach(subscriptionId: String, connectionId: String, sinceSeq: Int?) {
        var payload: [String: Any] = [
            "action": "attach",
            "subscription_id": subscriptionId,
            "connection_id": connectionId,
        ]
        if let sinceSeq {
            payload["since_seq"] = sinceSeq
        }
        send(payload)
    }

    func detach(subscriptionId: String) {
        send([
            "action": "detach",
            "subscription_id": subscriptionId,
        ])
    }

    func sendPing() {
        send(["action": "ping"])
    }

    nonisolated func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        Task { @MainActor in
            guard self.task === webSocketTask, self.wanted else { return }
            self.markOpen()
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        Task { @MainActor in
            guard self.task === webSocketTask else { return }
            self.handleDrop()
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        Task { @MainActor in
            guard self.task === task else { return }
            self.handleDrop()
        }
    }

    private func openSocket() {
        tearDown()
        guard let url = Self.eventsURL(baseURL: baseURL) else {
            setState(.closed)
            scheduleReconnect()
            return
        }
        setState(.connecting)
        let ticket = generation
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 300
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        var request = URLRequest(url: url)
        request.setValue(Self.protocols(token: token).joined(separator: ", "), forHTTPHeaderField: "Sec-WebSocket-Protocol")
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 8_000_000
        self.session = session
        self.task = task
        task.resume()
        readTask = Task { [weak self] in
            await self?.readLoop(ticket)
        }
    }

    private func readLoop(_ ticket: Int) async {
        guard let task else { return }
        while !Task.isCancelled && generation == ticket {
            do {
                let message = try await task.receive()
                guard generation == ticket else { return }
                markOpen()
                deliver(message)
            } catch {
                guard generation == ticket else { return }
                handleDrop()
                return
            }
        }
    }

    private func deliver(_ message: URLSessionWebSocketTask.Message) {
        let data: Data?
        switch message {
        case .string(let text):
            data = text.data(using: .utf8)
        case .data(let bytes):
            data = bytes
        @unknown default:
            data = nil
        }
        guard let data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        onFrame?(object)
    }

    private func send(_ object: [String: Any]) {
        guard state == .open, let task else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { _ in }
    }

    private func markOpen() {
        guard wanted, state != .open else { return }
        backoff = 1
        setState(.open)
    }

    private func handleDrop() {
        let shouldRetry = wanted
        tearDown()
        setState(.closed)
        if shouldRetry {
            scheduleReconnect()
        }
    }

    private func scheduleReconnect() {
        guard wanted, reconnectTask == nil else { return }
        let delay = backoff
        backoff = min(backoff * 2, 8)
        let token = UUID()
        reconnectToken = token
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            guard self.wanted, self.reconnectToken == token else { return }
            self.reconnectTask = nil
            self.openSocket()
        }
    }

    private func tearDown() {
        generation += 1
        readTask?.cancel()
        readTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func setState(_ next: State) {
        guard state != next else { return }
        ClientLog.shared.record("socket", "\(ObjectIdentifier(self).hashValue) \(state) -> \(next) generation=\(generation)")
        state = next
        onState?(next)
    }

    private nonisolated static func base64url(_ token: String) -> String {
        Data(token.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
