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
    private var sentAudio = false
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
        sentAudio = false
        finalSent = false
        let socket = SpeechSocket(url: targetURL, token: socketToken)
        self.socket = socket
        socket.onEvent = { [weak self] event in
            self?.onSpeech(event, generation: generation)
        }
        socket.open()
        Task { [weak self] in
            await self?.connectSpeech(socket, generation: generation, epoch: startedEpoch, id: id)
        }
    }

    private func connectSpeech(_ socket: SpeechSocket, generation: Int, epoch startedEpoch: Int, id: String) async {
        let allowed = await graph.requestRecordPermission()
        guard current(generation, startedEpoch) else { return }
        guard allowed else {
            failSpeech("麦克风权限被拒绝", generation: generation, code: "microphone_denied")
            return
        }
        do {
            try await graph.activateAsync()
            try await socket.waitCreated()
            guard current(generation, startedEpoch) else { return }
            try await socket.send(AudioProtocol.sessionUpdateObject(sessionType: socket.createdSessionType))
            try await socket.waitUpdated()
            guard current(generation, startedEpoch) else { return }
            acceptAudio = true
            try await graph.startCaptureAsync()
            speechPhase = .streaming
            drainAudio()
        } catch {
            failSpeech(error.localizedDescription, generation: generation, code: "speech_failed")
        }
    }

    private func drainAudio() {
        guard acceptAudio else {
            _ = pendingAudio.drain()
            return
        }
        for chunk in pendingAudio.drain() {
            enqueueAudio(chunk)
        }
    }

    private func enqueueAudio(_ data: Data) {
        let generation = speechGen
        let previous = audioQueue
        audioQueue = Task { [weak self] in
            await previous?.value
            guard let self, self.speechGen == generation else { return }
            guard self.speechPhase == .streaming || self.speechPhase == .finishing else { return }
            do {
                try await self.socket?.send(AudioProtocol.appendObject(pcm: data))
                self.sentAudio = true
            } catch {
                self.failSpeech(error.localizedDescription, generation: generation, code: "speech_failed")
            }
        }
    }

    private func stopSpeech() {
        guard speechID != nil else { return }
        if speechPhase == .connecting {
            finishSpeech(text: "", generation: speechGen)
            return
        }
        guard speechPhase == .streaming else { return }
        speechPhase = .finishing
        acceptAudio = false
        resumeCaptureAfterInterruption = false
        let generation = speechGen
        Task { [weak self] in
            guard let self else { return }
            let tail = await self.graph.stopCaptureAsync()
            self.drainAudio()
            await self.commitSpeech(tail: tail, generation: generation)
        }
    }

    private func commitSpeech(tail: Data?, generation: Int) async {
        let previous = audioQueue
        let commit = Task { () throws -> Void in
            await previous?.value
            guard self.speechGen == generation, let socket = self.socket else { return }
            if let tail, !tail.isEmpty {
                try await socket.send(AudioProtocol.appendObject(pcm: tail))
                self.sentAudio = true
            }
            if self.sentAudio {
                try await socket.send(AudioProtocol.commitObject())
            }
        }
        audioQueue = Task { _ = await commit.result }
        do {
            try await commit.value
        } catch {
            failSpeech(error.localizedDescription, generation: generation, code: "speech_failed")
            return
        }
        guard speechGen == generation, speechPhase == .finishing else { return }
        guard sentAudio else {
            finishSpeech(text: fold.accumulated, generation: generation)
            return
        }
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
        let id = speechID ?? ""
        speechPhase = .idle
        commitTask?.cancel()
        commitTask = nil
        acceptAudio = false
        Task { [graph] in
            _ = await graph.stopCaptureAsync()
        }
        socket?.close()
        socket = nil
        host?.noteSpeechFinal(text, requestId: id)
    }

    private func failSpeech(_ message: String, generation: Int? = nil, code: String = "speech_failed") {
        if let generation, generation != speechGen { return }
        guard speechPhase != .idle || socket != nil else { return }
        let id = speechID ?? ""
        speechPhase = .idle
        finalSent = true
        commitTask?.cancel()
        commitTask = nil
        acceptAudio = false
        Task { [graph] in
            _ = await graph.stopCaptureAsync()
        }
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
