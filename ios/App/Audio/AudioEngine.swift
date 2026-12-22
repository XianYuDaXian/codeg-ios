import Foundation

/// Realtime transcription and TTS. The shell owns `AudioCoordinator` and isolation.
@MainActor
final class AudioEngine {
    private weak var host: AudioCoordinator?
    private let graph = AudioGraph()
    private var ttsClient = TTSClient()

    private var epoch = 0
    private var boundServer: String?
    private var echoHits = 0

    private var speechGen = 0
    private var speechID: String?
    private var speechServer: String?
    private var socket: SpeechSocket?
    private var speechPhase: SpeechPhase = .idle
    private var fold = TranscriptFold()
    private var replay = SpeechReplay()
    private var recovery: Task<Void, Never>?
    private var commitStarted = false
    private var finalSent = false
    private var acceptAudio = false
    private var resumeCaptureAfterInterruption = false
    private var pendingAudio = PendingBytes()
    private var audioQueue: Task<Void, Never>?
    private var commitTask: Task<Void, Never>?

    private var ttsGen = 0
    private var ttsPlayID: String?
    private var ttsServer: String?
    private var ttsTask: Task<Void, Never>?
    private var ttsDownloads: [Task<URL, Error>] = []
    private var ttsFiles: [URL] = []
    private var ttsPaused = false
    private var ttsState = "stopped"
    private var segmentWait: CheckedContinuation<Void, Never>?
    private var segmentDoneToken: Int?
    private var expectedSegmentToken: Int?
    private var pauseWait: CheckedContinuation<Void, Never>?
    private var spokenSentence = ""

    init(host: AudioCoordinator) {
        self.host = host
        graph.onChunk = { [weak self] chunk in
            self?.pendingAudio.append(chunk)
            Task { @MainActor in
                self?.drainAudio()
            }
        }
        graph.onSegmentFinished = { [weak self] token in
            Task { @MainActor in
                self?.segmentFinished(token)
            }
        }
        graph.onInterruption = { [weak self] event in
            Task { @MainActor in
                self?.handleInterruption(event)
            }
        }
        graph.onMediaReset = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.graph.shutdown()
                self.failSpeech("音频服务已重置")
                self.stopTTS(report: "failed")
            }
        }
    }

    func handle(_ type: String, id: String, payload: [String: Any]) {
        guard let serverId = AudioProtocol.payloadString(payload, "serverId") else {
            host?.failSpeech(requestId: id, code: "missing_server", message: "缺少 serverId")
            return
        }
        if let boundServer, boundServer != serverId {
            invalidateSpeech()
            stopTTS(report: nil)
            echoHits = 0
        }
        boundServer = serverId
        switch type {
        case Bridge.speechStart:
            startSpeech(id: id, serverId: serverId, payload: payload)
        case Bridge.speechStop:
            stopSpeech()
        case Bridge.speechCancel:
            invalidateSpeech()
        case Bridge.ttsPlay:
            startTTS(id: id, serverId: serverId, payload: payload)
        case Bridge.ttsPause:
            pauseTTS(id: id)
        case Bridge.ttsResume:
            resumeTTS(id: id)
        case Bridge.ttsStop:
            stopTTS(report: nil)
        default:
            break
        }
    }

    func reset() {
        epoch += 1
        boundServer = nil
        echoHits = 0
        invalidateSpeech()
        stopTTS(report: nil)
        graph.shutdownAsync()
        ttsClient.invalidate()
        ttsClient = TTSClient()
    }

    private var meter = IslandMeter()
    private var earlyStop: Task<Data?, Never>?
    private var captureWatchdog: Task<Void, Never>?

    private func startSpeech(id: String, serverId: String, payload: [String: Any]) {
        let baseURL = AudioProtocol.payloadString(payload, "baseURL") ?? ""
        let token = AudioProtocol.payloadString(payload, "token") ?? ""
        let speechURL = AudioProtocol.payloadString(payload, "speechURL") ?? ""

        let targetURL: URL
        let socketToken: String?
        if !baseURL.isEmpty, !token.isEmpty, let proxyURL = AudioProtocol.speechProxyURL(baseURL: baseURL) {
            targetURL = proxyURL
            socketToken = token
        } else if let directURL = AudioProtocol.realtimeURL(from: speechURL) {
            targetURL = directURL
            socketToken = nil
        } else {
            host?.failSpeech(requestId: id, code: "bad_speech_url", message: "语音地址无效")
            return
        }
        if AudioProtocol.payloadBool(payload, "interrupt") {
            stopTTS(report: nil)
        }
        invalidateSpeech()
        speechGen += 1
        let generation = speechGen
        let startedEpoch = epoch
        speechID = id
        speechServer = serverId
        speechPhase = .connecting
        fold = TranscriptFold()
        commitStarted = false
        finalSent = false
        let socket = SpeechSocket(url: targetURL, token: socketToken)
        bind(socket, generation: generation)
        socket.open()
        let fromIsland = AudioProtocol.payloadBool(payload, "fromIsland")
        Task { [weak self] in
            await self?.connectSpeech(socket, generation: generation, epoch: startedEpoch, fromIsland: fromIsland)
        }
    }

    private func bind(_ socket: SpeechSocket, generation: Int) {
        self.socket = socket
        socket.onEvent = { [weak self, weak socket] event in
            guard let self, let socket, self.socket === socket else { return }
            self.onSpeech(event, generation: generation)
        }
        socket.onDisconnect = { [weak self, weak socket] error in
            guard let self, let socket, self.socket === socket, self.recovery == nil else { return }
            self.recover(socket, error: error, generation: generation)
        }
    }

    // turn_detection is off: replay only uncommitted PCM into a fresh session.
    private func recover(_ failed: SpeechSocket, error: Error, generation: Int) {
        guard socket === failed, speechGen == generation, !finalSent, recovery == nil else { return }
        guard speechPhase == .streaming || speechPhase == .finishing,
              !commitStarted, replay.canRetry, fold.accumulated.isEmpty else {
            failSpeech(error.localizedDescription, generation: generation)
            return
        }
        failed.close()
        recovery = Task { [weak self] in
            guard let self else { return }
            var lastError = error
            while self.speechGen == generation, !self.finalSent, self.replay.beginRetry() {
                let fresh = failed.replacement()
                self.bind(fresh, generation: generation)
                do {
                    try await Task.sleep(nanoseconds: UInt64(self.replay.attempts) * 500_000_000)
                    guard self.socket === fresh else { return }
                    fresh.open()
                    try await fresh.waitCreated(seconds: 5)
                    try await fresh.send(AudioProtocol.sessionUpdateObject(sessionType: fresh.createdSessionType))
                    try await fresh.waitUpdated(seconds: 5)
                    var index = 0
                    while self.socket === fresh, index < self.replay.chunks.count {
                        try await fresh.send(AudioProtocol.appendObject(pcm: self.replay.chunks[index]))
                        index += 1
                    }
                    guard self.socket === fresh, self.replay.complete, !fresh.isClosed else { break }
                    self.recovery = nil
                    return
                } catch {
                    fresh.close()
                    lastError = error
                }
            }
            guard self.speechGen == generation, !self.finalSent else { return }
            self.failSpeech(lastError.localizedDescription, generation: generation)
        }
    }

    private func resetReplay() {
        earlyStop = nil
        captureWatchdog?.cancel()
        captureWatchdog = nil
        recovery?.cancel()
        recovery = nil
        audioQueue?.cancel()
        audioQueue = nil
        replay = SpeechReplay()
    }

    private func connectSpeech(_ socket: SpeechSocket, generation: Int, epoch startedEpoch: Int, fromIsland: Bool) async {
        let allowed = await graph.requestRecordPermission()
        guard current(generation, startedEpoch) else { return }
        guard allowed else {
            failSpeech("麦克风权限被拒绝", generation: generation, code: "microphone_denied")
            return
        }
        var stage = "audio_session"
        do {
            try await graph.activateAsync()
            guard current(generation, startedEpoch) else { return }
            if fromIsland {
                stage = "capture"
                try await beginCapture(generation, startedEpoch)
                guard current(generation, startedEpoch) else { return }
            }
            stage = "speech_socket"
            try await socket.waitCreated()
            guard current(generation, startedEpoch) else { return }
            try await socket.send(AudioProtocol.sessionUpdateObject(sessionType: socket.createdSessionType))
            try await socket.waitUpdated()
            guard current(generation, startedEpoch) else { return }
            if !fromIsland {
                stage = "capture"
                try await beginCapture(generation, startedEpoch)
                guard current(generation, startedEpoch) else { return }
            }
            speechPhase = .streaming
            ClientLog.shared.record("voice", "speech socket ready")
            for chunk in replay.chunks { sendAudio(chunk) }
            drainAudio()
            if earlyStop != nil { stopSpeech() }
        } catch {
            guard current(generation, startedEpoch) else { return }
            ClientLog.shared.record("voice", "startup failed stage=\(stage) code=\((error as NSError).code)")
            let message = (error as NSError).code == 561145187
                ? "系统未允许后台录音，请点按“打开录音”后重试" : error.localizedDescription
            failSpeech(message, generation: generation, code: "speech_failed")
        }
    }

    private func beginCapture(_ generation: Int, _ startedEpoch: Int) async throws {
        _ = pendingAudio.drain()
        meter = IslandMeter()
        acceptAudio = true
        try await graph.startCaptureAsync()
        guard current(generation, startedEpoch) else { return }
        ClientLog.shared.record("voice", "capture started")
        captureWatchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.current(generation, startedEpoch),
                  self.acceptAudio, self.meter.samples.isEmpty else { return }
            self.failSpeech("未收到麦克风音频，请在会话中重试", generation: generation)
        }
    }

    private func drainAudio() {
        for chunk in pendingAudio.drain() where acceptAudio {
            enqueueAudio(chunk)
        }
    }

    private func enqueueAudio(_ data: Data) {
        if speechPhase != .finishing, let samples = meter.consume(data), let speechID {
            captureWatchdog?.cancel()
            host?.noteMeter(samples, requestId: speechID)
        }
        // Reuse the bounded reconnect buffer until the speech server accepts audio.
        replay.append(data)
        if speechPhase == .connecting {
            if !replay.complete || replay.chunks.count > 210 {
                failSpeech("语音服务连接超时，请重试", generation: speechGen)
            }
            return
        }
        sendAudio(data)
    }

    private func sendAudio(_ data: Data) {
        guard recovery == nil, let socket else { return }
        let generation = speechGen
        let previous = audioQueue
        audioQueue = Task { [weak self] in
            await previous?.value
            guard let self, self.socket === socket, self.recovery == nil, !self.finalSent else { return }
            do {
                try await socket.send(AudioProtocol.appendObject(pcm: data))
            } catch {
                self.recover(socket, error: error, generation: generation)
            }
        }
    }

    private func stopSpeech() {
        guard speechID != nil else { return }
        if speechPhase == .connecting {
            if acceptAudio {
                // Stop the hardware now. Commit the captured prefix after session.updated.
                if earlyStop == nil { earlyStop = Task { [graph] in await graph.stopCaptureAsync() } }
            } else { finishSpeech(text: "", generation: speechGen) }
            return
        }
        guard speechPhase == .streaming else { return }
        speechPhase = .finishing
        resumeCaptureAfterInterruption = false
        let generation = speechGen
        Task { [weak self] in
            guard let self else { return }
            let tail: Data?
            if let earlyStop = self.earlyStop { tail = await earlyStop.value }
            else { tail = await self.graph.stopCaptureAsync() }
            guard self.speechGen == generation, !self.finalSent else { return }
            self.drainAudio()
            self.acceptAudio = false
            if let tail, !tail.isEmpty { self.enqueueAudio(tail) }
            await self.audioQueue?.value
            await self.recovery?.value
            guard self.speechGen == generation, !self.finalSent, let socket = self.socket else { return }
            if !self.replay.hasAudio {
                self.finishSpeech(text: self.fold.accumulated, generation: generation)
                return
            }
            self.commitStarted = true
            do {
                try await socket.send(AudioProtocol.commitObject())
            } catch {
                self.failSpeech(error.localizedDescription, generation: generation)
                return
            }
            guard self.speechGen == generation, !self.finalSent else { return }
            self.scheduleFinalTimeout(generation)
        }
    }

    private func scheduleFinalTimeout(_ generation: Int) {
        commitTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            self?.timeoutFinal(generation)
        }
    }

    private func timeoutFinal(_ generation: Int) {
        guard speechGen == generation, speechPhase == .finishing, !finalSent else { return }
        finishSpeech(text: fold.accumulated, generation: generation)
    }

    private func onSpeech(_ event: SpeechServerEvent, generation: Int) {
        guard speechGen == generation, speechServer == boundServer else { return }
        switch event {
        case .delta(let delta):
            guard speechPhase == .streaming || speechPhase == .finishing, !finalSent else { return }
            guard let piece = fold.ingest(delta: delta) else { return }
            noteEcho(piece)
            host?.noteSpeechDelta(piece, requestId: speechID ?? "")
        case .completed(let transcript):
            finishSpeech(text: transcript ?? fold.accumulated, generation: generation)
        case .failure(let message):
            guard speechPhase != .idle else { return }
            failSpeech(message, generation: generation, code: "speech_failed")
        case .created, .updated, .ignore:
            break
        }
    }

    private func finishSpeech(text: String, generation: Int) {
        guard speechGen == generation, !finalSent else { return }
        finalSent = true
        _ = pendingAudio.drain()
        let id = speechID ?? ""
        speechPhase = .idle
        commitTask?.cancel()
        commitTask = nil
        acceptAudio = false
        Task { [graph] in
            _ = await graph.stopCaptureAsync()
        }
        resetReplay()
        socket?.close()
        socket = nil
        host?.noteSpeechFinal(text, requestId: id)
    }

    private func failSpeech(_ message: String, generation: Int? = nil, code: String = "speech_failed") {
        if let generation, generation != speechGen { return }
        guard speechPhase != .idle || socket != nil else { return }
        let id = speechID ?? ""
        _ = pendingAudio.drain()
        speechPhase = .idle
        finalSent = true
        commitTask?.cancel()
        commitTask = nil
        acceptAudio = false
        Task { [graph] in
            _ = await graph.stopCaptureAsync()
        }
        resetReplay()
        socket?.close()
        socket = nil
        speechID = nil
        host?.failSpeech(requestId: id, code: code, message: message)
    }

    private func invalidateSpeech() {
        speechGen += 1
        speechPhase = .idle
        finalSent = true
        speechID = nil
        speechServer = nil
        resumeCaptureAfterInterruption = false
        commitTask?.cancel()
        commitTask = nil
        acceptAudio = false
        audioQueue = nil
        _ = pendingAudio.drain()
        Task { [graph] in
            _ = await graph.stopCaptureAsync()
        }
        resetReplay()
        socket?.close()
        socket = nil
        fold = TranscriptFold()
    }

    private func current(_ generation: Int, _ startedEpoch: Int) -> Bool {
        generation == speechGen && startedEpoch == epoch && speechPhase != .idle
    }

    private func startTTS(id: String, serverId: String, payload: [String: Any]) {
        guard let baseURL = AudioProtocol.payloadString(payload, "baseURL") else {
            host?.noteTTSState("failed", requestId: id)
            return
        }
        guard let token = AudioProtocol.payloadString(payload, "token") else {
            host?.noteTTSState("failed", requestId: id)
            return
        }
        let text = AudioProtocol.payloadString(payload, "text")
            ?? AudioProtocol.payloadString(payload, "utterance")
            ?? ""
        stopTTS(report: nil)
        let segments = SpeechText.segments(for: text)
        guard !segments.isEmpty else {
            host?.noteTTSState("ended", requestId: id)
            return
        }
        ttsGen += 1
        let generation = ttsGen
        let startedEpoch = epoch
        ttsPlayID = id
        ttsServer = serverId
        ttsPaused = false
        ttsTask = Task { [weak self] in
            await self?.runTTS(
                segments: segments,
                generation: generation,
                epoch: startedEpoch,
                baseURL: baseURL,
                token: token
            )
        }
    }

    private func runTTS(
        segments: [String],
        generation: Int,
        epoch startedEpoch: Int,
        baseURL: String,
        token: String
    ) async {
        var download = track(fetchTTS(baseURL: baseURL, token: token, text: segments[0], generation: generation))
        for index in segments.indices {
            if ttsPaused { await waitUntilResumed() }
            guard ttsCurrent(generation, startedEpoch) else { return }
            let upcoming = index + 1 < segments.count
                ? track(fetchTTS(baseURL: baseURL, token: token, text: segments[index + 1], generation: generation))
                : nil
            let url: URL
            do {
                url = try await download.value
            } catch {
                guard ttsCurrent(generation, startedEpoch) else { return }
                let failedID = ttsPlayID ?? ""
                stopTTS(report: nil)
                if !failedID.isEmpty {
                    host?.failTTS(requestId: failedID, message: error.localizedDescription)
                }
                return
            }
            guard ttsCurrent(generation, startedEpoch) else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            ttsFiles.append(url)
            if ttsPaused { await waitUntilResumed() }
            guard ttsCurrent(generation, startedEpoch) else { return }
            spokenSentence = segments[index]
            let playToken = generation * 1000 + index
            expectedSegmentToken = playToken
            do {
                try await graph.playAsync(url: url, token: playToken)
            } catch {
                let failedID = ttsPlayID ?? ""
                stopTTS(report: nil)
                if !failedID.isEmpty {
                    host?.failTTS(requestId: failedID, message: error.localizedDescription)
                }
                return
            }
            if let upcoming {
                download = upcoming
            }
            await waitSegment(token: playToken)
            guard ttsCurrent(generation, startedEpoch) else { return }
        }
        guard ttsCurrent(generation, startedEpoch) else { return }
        let playID = ttsPlayID
        stopPlaybackOnly()
        if let playID {
            host?.noteTTSState("ended", requestId: playID)
        }
    }

    private func fetchTTS(baseURL: String, token: String, text: String, generation: Int) -> Task<URL, Error> {
        Task { @MainActor [ttsClient] in
            guard generation == self.ttsGen else { throw CancellationError() }
            return try await ttsClient.fetch(baseURL: baseURL, token: token, text: text)
        }
    }

    private func track(_ task: Task<URL, Error>) -> Task<URL, Error> {
        ttsDownloads.append(task)
        return task
    }

    private func pauseTTS(id: String) {
        guard ttsPlayID != nil, ttsServer == boundServer, ttsTask != nil else { return }
        ttsPaused = true
        graph.pausePlayback()
    }

    private func resumeTTS(id: String) {
        guard ttsPaused, ttsServer == boundServer else { return }
        ttsPaused = false
        if graph.keepsPlayback {
            try? graph.resumePlayback()
        }
        pauseWait?.resume()
        pauseWait = nil
    }

    /// `report` is `failed` or nil. Command state is emitted by the shell.
    private func stopTTS(report: String?) {
        let id = ttsPlayID ?? ""
        ttsGen += 1
        ttsTask?.cancel()
        ttsTask = nil
        for download in ttsDownloads { download.cancel() }
        ttsDownloads = []
        ttsPaused = false
        spokenSentence = ""
        expectedSegmentToken = nil
        graph.stopPlaybackAsync()
        pauseWait?.resume()
        pauseWait = nil
        segmentWait?.resume()
        segmentWait = nil
        segmentDoneToken = nil
        for url in ttsFiles {
            try? FileManager.default.removeItem(at: url)
        }
        ttsFiles = []
        ttsPlayID = nil
        ttsServer = nil
        ttsState = "stopped"
        if let report, !id.isEmpty {
            host?.noteTTSState(report, requestId: id)
        }
    }

    private func stopPlaybackOnly() {
        stopTTS(report: nil)
    }

    private func waitSegment(token: Int) async {
        if segmentDoneToken == token {
            segmentDoneToken = nil
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            segmentWait = continuation
        }
    }

    private func segmentFinished(_ token: Int) {
        guard token == expectedSegmentToken else { return }
        segmentDoneToken = token
        segmentWait?.resume()
        segmentWait = nil
    }

    private func waitUntilResumed() async {
        if !ttsPaused { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            pauseWait = continuation
        }
    }

    private func ttsCurrent(_ generation: Int, _ startedEpoch: Int) -> Bool {
        generation == ttsGen && startedEpoch == epoch
    }

    private func noteEcho(_ piece: String) {
        guard graph.keepsPlayback, graph.outputIsBuiltInSpeaker, !spokenSentence.isEmpty else { return }
        let needle = piece.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.count >= 4, spokenSentence.contains(needle) else { return }
        echoHits += 1
        if echoHits >= 2 {
            graph.enableEchoControl()
        }
    }

    private func handleInterruption(_ event: AudioInterruption) {
        switch event {
        case .began:
            resumeCaptureAfterInterruption = speechPhase == .streaming
            if graph.keepsPlayback, let id = ttsPlayID {
                ttsPaused = true
                host?.noteTTSState("paused", requestId: id)
            }
        case .ended(let shouldResume):
            guard shouldResume else {
                if speechPhase == .streaming || speechPhase == .connecting {
                    failSpeech("音频被系统中断", code: "interrupted")
                }
                resumeCaptureAfterInterruption = false
                return
            }
            if resumeCaptureAfterInterruption, speechPhase == .streaming {
                do {
                    try graph.resumeCaptureIfNeeded()
                } catch {
                    failSpeech(error.localizedDescription, code: "speech_failed")
                }
            }
            resumeCaptureAfterInterruption = false
        }
    }
}

private enum SpeechPhase {
    case idle
    case connecting
    case streaming
    case finishing
}

/// Chunks produced on the audio queue, drained on the main actor before commit.
final class PendingBytes: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Data] = []

    func append(_ data: Data) {
        lock.lock()
        items.append(data)
        lock.unlock()
    }

    func drain() -> [Data] {
        lock.lock()
        let copy = items
        items.removeAll(keepingCapacity: true)
        lock.unlock()
        return copy
    }
}

// 24 kHz mono Int16 PCM, sampled on the existing packet path, never on the audio tap.
struct IslandMeter {
    private(set) var samples: [Int] = []
    private var lastUpdate: TimeInterval = -.infinity

    static func level(_ data: Data) -> Int {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var peak = 0
            for offset in stride(from: 0, to: bytes.count - 1, by: 8) {
                let sample = bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self)
                peak = max(peak, abs(Int(sample)))
            }
            return min(16, Int(sqrt(Double(peak) / 16384) * 16))
        }
    }

    mutating func consume(_ data: Data) -> [Int]? {
        guard data.count >= 2 else { return nil }
        samples.append(Self.level(data))
        if samples.count > 30 { samples.removeFirst() }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastUpdate >= 0.5 else { return nil }
        lastUpdate = now
        return samples
    }
}
