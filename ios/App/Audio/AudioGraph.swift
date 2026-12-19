import AVFoundation
import Foundation

/// Shared audio controller: `AVAudioEngine` for 24 kHz mic capture + dedicated `AVAudioPlayer` for MP3 TTS playback.
/// Separating TTS playback onto `AVAudioPlayer` avoids CoreAudio 561145187 (`!rec`) & format conflicts on iOS.
final class AudioGraph: NSObject, AVAudioPlayerDelegate {
    private let session = AVAudioSession.sharedInstance()
    private let engine = AVAudioEngine()
    private var ttsPlayer: AVAudioPlayer?
    private let pump = PCMPump()
    private let options: AVAudioSession.CategoryOptions = [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP]
    private let hardwareQueue = DispatchQueue(label: "com.codeg.audio.hardware", qos: .userInitiated)

    private var activated = false
    private var activeCategory: AVAudioSession.Category?
    private var activeMode: AVAudioSession.Mode?
    private var capturing = false
    private var keepEngine = false
    private var playerPaused = false
    private var echoControl = false
    private var playToken = 0
    private var observers: [NSObjectProtocol] = []
    private var applyingRoute = false

    var onChunk: ((Data) -> Void)?
    var onSegmentFinished: ((Int) -> Void)?
    var onInterruption: ((AudioInterruption) -> Void)?
    var onMediaReset: (() -> Void)?

    var isCapturing: Bool { capturing }
    var keepsPlayback: Bool { keepEngine }

    var outputIsBuiltInSpeaker: Bool {
        let outputs = session.currentRoute.outputs
        guard !outputs.isEmpty else { return true }
        return outputs.allSatisfy { $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver }
    }

    func requestRecordPermission() async -> Bool {
        let application = AVAudioApplication.shared
        switch application.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        default:
            return await withCheckedContinuation { continuation in
                AVAudioApplication.requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        }
    }

    private func configureSession(
        category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) throws {
        if activated && activeCategory == category && activeMode == mode {
            return
        }
        do {
            try session.setCategory(category, mode: mode, options: options)
            try session.setActive(true)
        } catch {
            // CoreAudio error 561145187 (`!rec`) / category conflict recovery:
            // cleanly deactivate any stale session (e.g. BackgroundKeepAlive or prior playback) and retry once.
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try session.setCategory(category, mode: mode, options: options)
            try session.setActive(true)
        }
        activated = true
        activeCategory = category
        activeMode = mode
    }

    func activateAsync() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            hardwareQueue.async {
                do {
                    try self.activate()
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func startCaptureAsync() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            hardwareQueue.async {
                do {
                    try self.startCapture()
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func stopCaptureAsync() async -> Data? {
        await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
            hardwareQueue.async {
                let tail = self.stopCapture()
                cont.resume(returning: tail)
            }
        }
    }

    func playAsync(url: URL, token: Int) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            hardwareQueue.async {
                do {
                    try self.play(url: url, token: token)
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func stopPlaybackAsync() {
        hardwareQueue.async {
            self.stopPlayback()
        }
    }

    func shutdownAsync() {
        hardwareQueue.async {
            self.shutdown()
        }
    }

    func activate() throws {
        if engine.isRunning && !capturing {
            engine.stop()
        }
        try configureSession(
            category: .playAndRecord,
            mode: echoControl ? .voiceChat : .default,
            options: options
        )
        try? session.setPreferredIOBufferDuration(0.02)
        applyRoute()
        installObservers()
    }

    func startCapture() throws {
        stopPlayback()
        try configureSession(
            category: .playAndRecord,
            mode: echoControl ? .voiceChat : .default,
            options: options
        )
        try? session.setPreferredIOBufferDuration(0.02)
        applyRoute()
        installObservers()
        _ = try prepareInput()
        do {
            if !engine.isRunning {
                engine.prepare()
                try engine.start()
            }
            capturing = true
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            throw error
        }
    }

    /// Stops the microphone tap and returns a short tail frame.
    @discardableResult
    func stopCapture() -> Data? {
        guard capturing else { return pump.flush() }
        engine.inputNode.removeTap(onBus: 0)
        capturing = false
        let tail = pump.flush()
        engine.stop()
        return tail
    }

    func suspendCapture() {
        guard capturing else { return }
        engine.inputNode.removeTap(onBus: 0)
        capturing = false
    }

    func resumeCaptureIfNeeded() throws {
        guard activated, !capturing else { return }
        _ = try prepareInput()
        capturing = true
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    func activateForPlaybackOnly() throws {
        if engine.isRunning && !capturing {
            engine.stop()
        }
        try configureSession(
            category: .playback,
            mode: .spokenAudio,
            options: [.mixWithOthers]
        )
        installObservers()
    }

    func play(url: URL, token: Int) throws {
        if !capturing {
            try activateForPlaybackOnly()
        } else {
            try? session.setActive(true)
        }
        ttsPlayer?.delegate = nil
        ttsPlayer?.stop()
        ttsPlayer = nil

        let audioPlayer = try AVAudioPlayer(contentsOf: url)
        audioPlayer.delegate = self
        audioPlayer.prepareToPlay()
        playToken = token
        ttsPlayer = audioPlayer
        keepEngine = true
        playerPaused = false
        guard audioPlayer.play() else {
            ttsPlayer = nil
            keepEngine = false
            throw AudioGraphError.playbackFailed
        }
    }

    func pausePlayback() {
        guard keepEngine else { return }
        ttsPlayer?.pause()
        playerPaused = true
    }

    func resumePlayback() throws {
        guard keepEngine else { return }
        playerPaused = false
        ttsPlayer?.play()
    }

    func stopPlayback() {
        playToken += 1
        ttsPlayer?.delegate = nil
        ttsPlayer?.stop()
        ttsPlayer = nil
        keepEngine = false
        playerPaused = false
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        _ = flag
        let finishedToken = playToken
        DispatchQueue.main.async { [weak self] in
            guard let self, self.ttsPlayer === player else { return }
            self.onSegmentFinished?(finishedToken)
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        _ = error
        let finishedToken = playToken
        DispatchQueue.main.async { [weak self] in
            guard let self, self.ttsPlayer === player else { return }
            self.onSegmentFinished?(finishedToken)
        }
    }

    func enableEchoControl() {
        guard !echoControl else { return }
        let wasCapturing = capturing
        if capturing {
            engine.inputNode.removeTap(onBus: 0)
            capturing = false
        }
        let resumePlayer = keepEngine && !playerPaused
        ttsPlayer?.pause()
        engine.stop()
        do {
            try configureSession(category: .playAndRecord, mode: .voiceChat, options: options)
            try engine.inputNode.setVoiceProcessingEnabled(true)
            engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                    enableAdvancedDucking: false,
                    duckingLevel: .min
                )
            echoControl = true
        } catch {
            try? session.setCategory(.playAndRecord, mode: .default, options: options)
            try? engine.inputNode.setVoiceProcessingEnabled(false)
        }
        applyRoute()
        if wasCapturing {
            try? startCapture()
        }
        if resumePlayer {
            ttsPlayer?.play()
        }
    }

    func shutdown() {
        capturing = false
        keepEngine = false
        activated = false
        activeCategory = nil
        activeMode = nil
        ttsPlayer?.delegate = nil
        ttsPlayer?.stop()
        ttsPlayer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        pump.reset()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        if activated {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            activated = false
        }
    }

    private func prepareInput() throws -> AVAudioFormat {
        let hardware = engine.inputNode.outputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else {
            throw AudioGraphError.inputFormat
        }
        try pump.prepare(from: hardware)
        pump.onChunk = { [weak self] data in
            self?.onChunk?(data)
        }
        engine.inputNode.removeTap(onBus: 0)
        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: hardware) { [weak self] buffer, _ in
            self?.pump.consume(buffer)
        }
        return hardware
    }

    private func applyRoute() {
        guard !applyingRoute else { return }
        applyingRoute = true
        defer { applyingRoute = false }
        let outputs = session.currentRoute.outputs
        if !outputs.isEmpty {
            let builtIn = outputs.allSatisfy { $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver }
            try? session.overrideOutputAudioPort(builtIn ? .speaker : .none)
        }
        let bluetoothOutput = outputs.contains {
            $0.portType == .bluetoothA2DP || $0.portType == .bluetoothLE
        }
        if bluetoothOutput, let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try? session.setPreferredInput(mic)
        }
    }

    private func installObservers() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            self?.applyRoute()
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            self?.handleInterruption(note)
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            self?.onMediaReset?()
        })
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            self?.rebuildCaptureIfNeeded()
        })
    }

    private func handleInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else {
            return
        }
        if type == .began {
            if capturing {
                engine.inputNode.removeTap(onBus: 0)
                capturing = false
            }
            if keepEngine {
                ttsPlayer?.pause()
                playerPaused = true
            }
            onInterruption?(.began)
            return
        }
        let optionRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        let options = AVAudioSession.InterruptionOptions(rawValue: optionRaw)
        let shouldResume = options.contains(.shouldResume)
        if shouldResume {
            try? session.setActive(true)
        }
        onInterruption?(.ended(shouldResume: shouldResume))
    }

    private func rebuildCaptureIfNeeded() {
        guard capturing else { return }
        engine.inputNode.removeTap(onBus: 0)
        capturing = false
        try? startCapture()
    }
}

enum AudioInterruption {
    case began
    case ended(shouldResume: Bool)
}

enum AudioGraphError: LocalizedError {
    case inputFormat
    case playbackFailed

    var errorDescription: String? {
        switch self {
        case .inputFormat: return "麦克风格式不可用"
        case .playbackFailed: return "音频播放启动失败"
        }
    }
}

/// Converts hardware floats to 16 kHz mono s16le and emits 100 ms chunks off the audio thread.
final class PCMPump: @unchecked Sendable {
    private let queue = DispatchQueue(label: "codeg.audio.pcm")
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?
    private let targetFormat: AVAudioFormat
    private var chunker = PCMChunker()
    var onChunk: ((Data) -> Void)?

    init() {
        targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(AudioProtocol.sampleRate),
            channels: AVAudioChannelCount(AudioProtocol.channels),
            interleaved: true
        )!
    }

    func prepare(from hardware: AVAudioFormat) throws {
        if sourceFormat == hardware, converter != nil { return }
        guard let converter = AVAudioConverter(from: hardware, to: targetFormat) else {
            throw AudioGraphError.inputFormat
        }
        self.converter = converter
        sourceFormat = hardware
    }

    func consume(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: max(capacity, 1)) else { return }
        var error: NSError?
        var provided = false
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard error == nil, status != .error, output.frameLength > 0, let samples = output.int16ChannelData else {
            return
        }
        let data = Data(bytes: samples[0], count: Int(output.frameLength) * MemoryLayout<Int16>.size)
        queue.async { [weak self] in
            guard let self else { return }
            for chunk in self.chunker.append(data) {
                self.onChunk?(chunk)
            }
        }
    }

    func flush() -> Data? {
        queue.sync { chunker.flushEven() }
    }

    func reset() {
        queue.sync {
            chunker = PCMChunker()
            converter = nil
            sourceFormat = nil
        }
    }
}
