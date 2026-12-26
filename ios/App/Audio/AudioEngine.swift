import Foundation

/// Upstream `/api/voice_*` transcription and `/api/ios/tts` playback.
/// The shell owns `AudioCoordinator` and isolation.
@MainActor
final class AudioEngine {
    private weak var host: AudioCoordinator?
    private let graph = AudioGraph()
    private var voiceClient = UpstreamVoiceClient()
    private var ttsClient = TTSClient()

    private var epoch = 0
    private var boundServer: String?
    private var echoHits = 0

    private var speechGen = 0
    private var speechID: String?
    private var speechServer: String?
    private var speechPhase: SpeechPhase = .idle
    private var voiceBaseURL = ""
    private var voiceToken = ""
    private var voiceClientId = UUID().uuidString
    private var voiceLanguage: String?
    private var voiceSessionId: String?
    private var voiceLive = false
    private var recordedPCM = Data()
    private var uploadedSamples: UInt64 = 0
    private var lastPreview = ""
    private var sessionRecoveries = 0
    private var finalSent = false
    private var acceptAudio = false
    private var resumeCaptureAfterInterruption = false
    private var pendingAudio = PendingBytes()
    private var openingTask: Task<Void, Never>?
    private var uploadTask: Task<Void, Never>?
    private var receivedAudio = false
    private var captureWatchdog: Task<Void, Never>?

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
        voiceClient.invalidate()
        voiceClient = UpstreamVoiceClient()
        ttsClient.invalidate()
        ttsClient = TTSClient()
    }

    // MARK: - Upstream Voice Transcription (`/api/voice_*`)

    private func startSpeech(id: String, serverId: String, payload: [String: Any]) {
        guard let baseURL = AudioProtocol.payloadString(payload, "baseURL"),
              AudioProtocol.voiceEndpoint(baseURL: baseURL, command: "voice_start") != nil else {
            host?.failSpeech(requestId: id, code: "bad_speech_url", message: "服务端地址无效")
            return
        }
        let token = AudioProtocol.payloadString(payload, "token") ?? ""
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
        voiceBaseURL = baseURL
        voiceToken = token
        voiceLanguage = AudioProtocol.payloadString(payload, "language")
        voiceSessionId = nil
        voiceLive = false
        recordedPCM = Data()
        uploadedSamples = 0
        lastPreview = ""
        sessionRecoveries = 0
        finalSent = false
        openingTask = Task { [weak self] in
            await self?.connectSpeech(generation: generation, epoch: startedEpoch)
        }
    }

    private func connectSpeech(generation: Int, epoch startedEpoch: Int) async {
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
            stage = "capture"
            try await graph.startCaptureAsync()
            guard current(generation, startedEpoch) else { return }
            acceptAudio = true
            speechPhase = .streaming
            receivedAudio = false
            captureWatchdog = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self, self.current(generation, startedEpoch),
                      self.acceptAudio, !self.receivedAudio else { return }
                self.failSpeech("未收到麦克风音频，请重试", generation: generation)
            }
            // Buffer from the first syllable while the upstream socket opens.
            stage = "voice_start"
            let started = try await voiceClient.start(
                baseURL: voiceBaseURL,
                token: voiceToken,
                clientId: voiceClientId,
                language: voiceLanguage
            )
            guard current(generation, startedEpoch) else {
                Task { [voiceClient, voiceBaseURL, voiceToken] in
                    await voiceClient.cancel(baseURL: voiceBaseURL, token: voiceToken, id: started.sessionId)
                }
                return
            }
            voiceSessionId = started.sessionId
            voiceLive = started.live
            if speechPhase == .streaming { scheduleUploadPump(generation: generation) }
            drainAudio()
        } catch {
            guard current(generation, startedEpoch) else { return }
            ClientLog.shared.record("voice", "startup failed stage=\(stage) err=\(error.localizedDescription)")
            let message = (error as NSError).code == 561145187
                ? "系统暂时无法录音，请回到会话重试" : error.localizedDescription
            failSpeech(message, generation: generation, code: "speech_failed")
        }
    }

    private func drainAudio() {
        var added = false
        for chunk in pendingAudio.drain() where acceptAudio && !chunk.isEmpty {
            if !receivedAudio {
                receivedAudio = true
                captureWatchdog?.cancel()
            }
            let remaining = AudioProtocol.maxRecordingBytes - recordedPCM.count
            if remaining > 0 {
                let slice = chunk.count <= remaining ? chunk : chunk.prefix(remaining & ~1)
                recordedPCM.append(slice)
                added = true
            }
            if recordedPCM.count >= AudioProtocol.maxRecordingBytes {
                stopSpeech()
                break
            }
        }
        if added && speechPhase == .streaming && voiceSessionId != nil {
            scheduleUploadPump(generation: speechGen)
        }
    }

    private func scheduleUploadPump(generation: Int) {
        guard uploadTask == nil else { return }
        uploadTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.speechGen == generation {
                    self.uploadTask = nil
                }
            }
            let batchThreshold = self.voiceLive ? AudioProtocol.chunkBytes * 3 : AudioProtocol.chunkBytes * 10
            while self.speechGen == generation, self.speechPhase == .streaming, !self.finalSent {
                let totalSamples = UInt64(self.recordedPCM.count / AudioProtocol.bytesPerSample)
                let pendingBytes = Int(max(0, Int64(totalSamples) - Int64(self.uploadedSamples))) * AudioProtocol.bytesPerSample
                if pendingBytes < batchThreshold {
                    try? await Task.sleep(for: .milliseconds(self.voiceLive ? 250 : 700))
                    if self.speechGen != generation || self.speechPhase != .streaming || self.finalSent {
                        break
                    }
                }
                let ok = await self.flushAvailableAudio(generation: generation)
                if !ok { break }
                let nowSamples = UInt64(self.recordedPCM.count / AudioProtocol.bytesPerSample)
                if nowSamples <= self.uploadedSamples {
                    break
                }
            }
        }
    }

    /// Uploads all currently buffered PCM bytes from `uploadedSamples` to `recordedPCM.count`.
    private func flushAvailableAudio(generation: Int) async -> Bool {
        while speechGen == generation, !finalSent {
            let totalSamples = UInt64(recordedPCM.count / AudioProtocol.bytesPerSample)
            if uploadedSamples >= totalSamples { return true }
            guard let sid = voiceSessionId else { return false }

            let startByte = Int(uploadedSamples) * AudioProtocol.bytesPerSample
            let endByte = min(recordedPCM.count, startByte + AudioProtocol.maxChunkBytes)
            let evenEnd = startByte + ((endByte - startByte) & ~1)
            guard evenEnd > startByte else { return true }
            let slice = recordedPCM.subdata(in: startByte..<evenEnd)
            let sentOffset = uploadedSamples

            do {
                let resp = try await voiceClient.append(
                    baseURL: voiceBaseURL,
                    token: voiceToken,
                    sessionId: sid,
                    offset: sentOffset,
                    pcm: slice
                )
                guard speechGen == generation, !finalSent else { return false }
                uploadedSamples = resp.expectedOffset
                if let partial = resp.partial {
                    let combined = partial.combined
                    if !combined.isEmpty && combined != lastPreview {
                        lastPreview = combined
                        noteEcho(combined)
                        host?.noteSpeechPreview(combined, requestId: speechID ?? "")
                    }
                }
            } catch UpstreamVoiceError.sessionGone {
                guard speechGen == generation, !finalSent else { return false }
                guard sessionRecoveries < 2 else {
                    failSpeech("语音会话已过期，请重试", generation: generation)
                    return false
                }
                sessionRecoveries += 1
                do {
                    let reopened = try await voiceClient.start(
                        baseURL: voiceBaseURL,
                        token: voiceToken,
                        clientId: voiceClientId,
                        language: voiceLanguage
                    )
                    guard speechGen == generation, !finalSent else { return false }
                    voiceSessionId = reopened.sessionId
                    voiceLive = reopened.live
                    uploadedSamples = 0
                } catch {
                    failSpeech(error.localizedDescription, generation: generation)
                    return false
                }
            } catch {
                guard speechGen == generation, !finalSent else { return false }
                failSpeech(error.localizedDescription, generation: generation)
                return false
            }
        }
        return false
    }

    private func stopSpeech() {
        guard speechID != nil else { return }
        if speechPhase == .connecting {
            finishSpeech(text: "", language: nil, generation: speechGen)
            return
        }
        guard speechPhase == .streaming else { return }
        speechPhase = .finishing
        resumeCaptureAfterInterruption = false
        let generation = speechGen
        Task { [weak self] in
            guard let self else { return }
            let tail = await self.graph.stopCaptureAsync()
            guard self.speechGen == generation, !self.finalSent else { return }
            self.drainAudio()
            self.acceptAudio = false
            if let tail, !tail.isEmpty {
                let remaining = AudioProtocol.maxRecordingBytes - self.recordedPCM.count
                if remaining > 0 {
                    let slice = tail.count <= remaining ? tail : tail.prefix(remaining & ~1)
                    self.recordedPCM.append(slice)
                }
            }
            // Wait for any in-flight live upload before flushing final chunks.
            await self.openingTask?.value
            await self.uploadTask?.value
            guard self.speechGen == generation, !self.finalSent else { return }

            let totalSamples = UInt64(self.recordedPCM.count / AudioProtocol.bytesPerSample)
            if totalSamples < UInt64(AudioProtocol.sampleRate / 10) {
                self.cancelRemoteSession()
                self.finishSpeech(text: self.lastPreview, language: nil, generation: generation)
                return
            }
            guard await self.flushAvailableAudio(generation: generation) else { return }
            guard self.speechGen == generation, !self.finalSent, let sid = self.voiceSessionId else { return }

            do {
                let transcript = try await self.voiceClient.finish(
                    baseURL: self.voiceBaseURL,
                    token: self.voiceToken,
                    sessionId: sid,
                    totalSamples: totalSamples
                )
                guard self.speechGen == generation, !self.finalSent else { return }
                let text = transcript.text.isEmpty ? self.lastPreview : transcript.text
                self.finishSpeech(text: text, language: transcript.language, generation: generation)
            } catch {
                guard self.speechGen == generation, !self.finalSent else { return }
                self.failSpeech(error.localizedDescription, generation: generation)
            }
        }
    }

    private func cancelRemoteSession() {
        guard let sid = voiceSessionId, !voiceBaseURL.isEmpty else { return }
        voiceSessionId = nil
        let baseURL = voiceBaseURL
        let token = voiceToken
        Task { [voiceClient] in
            await voiceClient.cancel(baseURL: baseURL, token: token, id: sid)
        }
    }

    private func finishSpeech(text: String, language: String?, generation: Int) {
        guard speechGen == generation, !finalSent else { return }
        finalSent = true
        _ = pendingAudio.drain()
        let id = speechID ?? ""
        speechPhase = .idle
        acceptAudio = false
        captureWatchdog?.cancel()
        captureWatchdog = nil
        openingTask = nil
        uploadTask?.cancel()
        uploadTask = nil
        voiceSessionId = nil
        recordedPCM.removeAll(keepingCapacity: false)
        uploadedSamples = 0
        lastPreview = ""
        Task { [graph] in
            _ = await graph.stopCaptureAsync()
        }
        host?.noteSpeechFinal(text, language: language, requestId: id)
    }

    private func failSpeech(_ message: String, generation: Int? = nil, code: String = "speech_failed") {
        if let generation, generation != speechGen { return }
        guard speechPhase != .idle || voiceSessionId != nil else { return }
        let id = speechID ?? ""
        _ = pendingAudio.drain()
        speechPhase = .idle
        finalSent = true
        acceptAudio = false
        captureWatchdog?.cancel()
        captureWatchdog = nil
        openingTask = nil
        uploadTask?.cancel()
        uploadTask = nil
        cancelRemoteSession()
        recordedPCM.removeAll(keepingCapacity: false)
        uploadedSamples = 0
        lastPreview = ""
        Task { [graph] in
            _ = await graph.stopCaptureAsync()
        }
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
        acceptAudio = false
        captureWatchdog?.cancel()
        captureWatchdog = nil
        openingTask = nil
        uploadTask?.cancel()
        uploadTask = nil
        cancelRemoteSession()
        _ = pendingAudio.drain()
        recordedPCM.removeAll(keepingCapacity: false)
        uploadedSamples = 0
        lastPreview = ""
        Task { [graph] in
            _ = await graph.stopCaptureAsync()
        }
    }

    private func current(_ generation: Int, _ startedEpoch: Int) -> Bool {
        generation == speechGen && startedEpoch == epoch && speechPhase != .idle
    }

    // MARK: - TTS Playback (`/api/ios/tts`)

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

/// Chunks produced on the audio queue, drained on the main actor before upload.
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