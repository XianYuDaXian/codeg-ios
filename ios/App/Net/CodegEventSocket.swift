import Foundation

struct ChatRetryBudget {
    private var count = 0
    mutating func next() -> Int? {
        guard count < 3 else { return nil }
        defer { count += 1 }
        return 1 << count
    }
}

@MainActor
final class CodegEventSocket: NSObject, URLSessionWebSocketDelegate {
    enum State: Equatable {
        case idle
        case connecting
        case open
        case closed, exhausted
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
    private var budget = ChatRetryBudget()
    private var connectionDeadline: Task<Void, Never>?
    private var awaitingSubscription = false
    private var heartbeatTask: Task<Void, Never>?
    private var lastReceivedAt = Date()
    var limitRetries = false
    var enableHeartbeat = false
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
        budget = ChatRetryBudget()
        reconnectToken = UUID()
        reconnectTask?.cancel()
        reconnectTask = nil
        openSocket()
    }

    func disconnect() {
        wanted = false
        budget = ChatRetryBudget()
        reconnectToken = UUID()
        reconnectTask?.cancel()
        reconnectTask = nil
        tearDown()
        setState(.closed)
    }

    func attach(subscriptionId: String, connectionId: String, sinceSeq: Int?) {
        guard state == .open else { return }
        // A replay or snapshot may take much longer than the WebSocket handshake.
        awaitingSubscription = true
        heartbeatTask?.cancel()
        heartbeatTask = nil
        armDeadline(seconds: 90)
        var payload: [String: Any] = [
            "action": "attach",
            "subscription_id": subscriptionId,
            "connection_id": connectionId,
            "reads_transcript": true,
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

    static func eventTask(session: URLSession, request: URLRequest) -> URLSessionWebSocketTask {
        let task = session.webSocketTask(with: request)
        // One attach snapshot is one message, including long tool outputs.
        task.maximumMessageSize = 64 * 1024 * 1024
        return task
    }

    private func armDeadline(seconds: Int) {
        connectionDeadline?.cancel()
        let ticket = generation
        connectionDeadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard !Task.isCancelled, let self, self.generation == ticket else { return }
            ClientLog.shared.record("socket", self.awaitingSubscription ? "snapshot timeout" : "handshake timeout")
            self.handleDrop()
        }
    }

    private func openSocket() {
        tearDown()
        guard let url = Self.eventsURL(baseURL: baseURL) else {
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
        let task = Self.eventTask(session: session, request: request)
        self.session = session
        self.task = task
        task.resume()
        armDeadline(seconds: 12)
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
                let object = await Self.decodeFrame(message)
                guard generation == ticket else { return }
                markOpen()
                lastReceivedAt = Date()
                if let object {
                    onFrame?(object)
                }
            } catch {
                guard generation == ticket else { return }
                let failure = error as NSError
                ClientLog.shared.record("socket", "receive failed domain=\(failure.domain) code=\(failure.code) limit=\(task.maximumMessageSize)")
                handleDrop()
                return
            }
        }
    }

    nonisolated private static func decodeFrame(_ message: URLSessionWebSocketTask.Message) async -> [String: Any]? {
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
            return nil
        }
        return object
    }

    private func send(_ object: [String: Any]) {
        guard state == .open, let task else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { _ in }
    }

    private func markOpen() {
        guard wanted, state != .open else { return }
        lastReceivedAt = Date()
        connectionDeadline?.cancel()
        connectionDeadline = nil
        if !limitRetries { budget = ChatRetryBudget() }
        setState(.open)
        if !awaitingSubscription { startHeartbeatIfEnabled() }
    }

    private func startHeartbeatIfEnabled() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        guard enableHeartbeat else { return }
        let ticket = generation
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                guard !Task.isCancelled, let self, self.generation == ticket, self.state == .open else { return }
                let now = Date()
                guard now.timeIntervalSince(self.lastReceivedAt) >= 20 else { continue }
                let sentAt = now
                self.sendPing()
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard !Task.isCancelled, self.generation == ticket, self.state == .open else { return }
                if self.lastReceivedAt < sentAt {
                    ClientLog.shared.record("socket", "\(ObjectIdentifier(self).hashValue) heartbeat timeout generation=\(ticket)")
                    self.handleDrop()
                    return
                }
            }
        }
    }

    func confirmSubscription() {
        budget = ChatRetryBudget()
        connectionDeadline?.cancel()
        connectionDeadline = nil
        if awaitingSubscription {
            awaitingSubscription = false
            lastReceivedAt = Date()
            startHeartbeatIfEnabled()
        }
    }

    private func handleDrop() {
        tearDown()
        if wanted { scheduleReconnect() } else { setState(.closed) }
    }

    private func scheduleReconnect() {
        guard wanted, reconnectTask == nil else { return }
        let next = budget.next()
        if limitRetries && next == nil {
            wanted = false
            setState(.exhausted)
            return
        }
        setState(.connecting)
        let delay = next ?? 8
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
        awaitingSubscription = false
        connectionDeadline?.cancel()
        connectionDeadline = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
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
