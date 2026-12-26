import Foundation

@MainActor
enum AudioBridge {
    static weak var current: AudioCoordinator?
    /// Set by `ios/App/Audio/` before the first speech or TTS call.
    static var engine: ((String, String, [String: Any]) -> Void)?
}

@MainActor
final class AudioCoordinator {
    private(set) var context = ServerContext()
    private(set) var isCapturing = false
    private(set) var isRetired = false
    var onCredential: ((String, String) -> Void)?

    private let rawEmit: NativeEmit
    private var generation = 0
    private var speech: SpeechJob?
    private var tts: TTSJob?

    init(emit: @escaping NativeEmit) {
        rawEmit = emit
        AudioInstaller.install()
    }

    func bind(_ payload: [String: Any]) {
        if let serverId = bridgeString(payload["serverId"]) { context.serverId = serverId }
        if let baseURL = bridgeString(payload["baseURL"]) { context.baseURL = baseURL }
        if let speech = payload["speechURL"] as? String { context.speechURL = speech }
    }

    func handle(_ type: String, id: String, payload: [String: Any]) {
        guard !isRetired else { return }
        bind(payload)
        switch type {
        case Bridge.speechStart: startSpeech(id: id, payload: payload)
        case Bridge.speechStop: stopSpeech(id: id)
        case Bridge.speechCancel: cancelSpeech(id: id)
        case Bridge.speechDelta, Bridge.speechPreview, Bridge.speechFinal: break
        case Bridge.ttsPlay: playTTS(id: id, payload: payload)
        case Bridge.ttsPause: setTTS("paused", requestId: tts?.id ?? id, forward: (type, id, payload))
        case Bridge.ttsResume: setTTS("playing", requestId: tts?.id ?? id, forward: (type, id, payload))
        case Bridge.ttsStop: setTTS("stopped", requestId: tts?.id ?? id, forward: (type, id, payload))
        case Bridge.ttsState: break
        default: fail(id: id, code: "unknown_type", message: type, requestType: type)
        }
    }

    func reset() {
        AudioInstaller.resetCurrent()
        isRetired = true
        generation += 1
        speech = nil
        tts = nil
        isCapturing = false
    }

    func noteSpeechDelta(_ text: String, requestId: String) {
        guard let speech, speech.id == requestId, speech.generation == generation,
              speech.serverId == context.serverId, !isRetired else { return }
        emit(Bridge.speechDelta, requestId, ["delta": text, "sessionId": speech.sessionId as Any])
    }

    func noteSpeechMode(_ live: Bool, requestId: String) {
        guard let speech, speech.id == requestId, speech.generation == generation,
              speech.serverId == context.serverId, !isRetired else { return }
        emit(Bridge.speechMode, requestId, ["live": live])
    }

    func noteSpeechPreview(_ text: String, requestId: String) {
        guard let speech, speech.id == requestId, speech.generation == generation,
              speech.serverId == context.serverId, !isRetired else { return }
        emit(Bridge.speechPreview, requestId, ["text": text, "sessionId": speech.sessionId as Any])
    }

    func noteSpeechFinal(_ text: String, language: String? = nil, requestId: String) {
        guard var speech, speech.id == requestId, speech.generation == generation,
              speech.serverId == context.serverId, !isRetired, !speech.closed else { return }
        speech.closed = true
        self.speech = nil
        isCapturing = false
        var payload: [String: Any] = ["text": text, "sessionId": speech.sessionId as Any]
        if let language { payload["language"] = language }
        emit(Bridge.speechFinal, requestId, payload)
    }

    func failSpeech(requestId: String, code: String, message: String) {
        guard let speech, speech.id == requestId, speech.generation == generation, !isRetired else { return }
        self.speech = nil
        isCapturing = false
        fail(id: requestId, code: code, message: message, requestType: Bridge.speechStart)
    }

    func noteTTSState(_ state: String, requestId: String) {
        guard let tts, tts.id == requestId, tts.generation == generation,
              tts.serverId == context.serverId, !isRetired else { return }
        if state == "stopped" || state == "ended" || state == "failed" { self.tts = nil }
        emit(Bridge.ttsState, requestId, ["state": state == "ended" || state == "failed" ? "stopped" : state])
    }

    func failTTS(requestId: String, message: String) {
        guard let tts, tts.id == requestId, tts.generation == generation, !isRetired else { return }
        self.tts = nil
        emit(Bridge.ttsState, requestId, ["state": "stopped"])
        fail(id: requestId, code: "tts_failed", message: message, requestType: Bridge.ttsPlay)
    }

    private func startSpeech(id: String, payload: [String: Any]) {
        guard AudioBridge.engine != nil else {
            isCapturing = false
            fail(id: id, code: "audio_unavailable", message: "语音引擎尚未接入", requestType: Bridge.speechStart)
            return
        }
        speech = SpeechJob(
            id: id,
            generation: generation,
            serverId: context.serverId,
            sessionId: bridgeString(payload["sessionId"]),
            closed: false
        )
        isCapturing = true
        AudioBridge.engine?(Bridge.speechStart, id, payload)
    }

    private func stopSpeech(id: String) {
        guard speech != nil else { return }
        isCapturing = false
        AudioBridge.engine?(Bridge.speechStop, id, contextPayload())
    }

    private func cancelSpeech(id: String) {
        let startId = speech?.id ?? ""
        speech = nil
        isCapturing = false
        AudioBridge.engine?(Bridge.speechCancel, id, contextPayload())
        emit(Bridge.speechCancel, id, ["dropped": true, "startId": startId])
    }

    private func playTTS(id: String, payload: [String: Any]) {
        guard let token = bridgeString(payload["token"]) else {
            fail(id: id, code: "missing_token", message: "朗读需要网页提供 token", requestType: Bridge.ttsPlay)
            return
        }
        onCredential?(context.serverId, token)
        guard AudioBridge.engine != nil else {
            fail(id: id, code: "audio_unavailable", message: "语音引擎尚未接入", requestType: Bridge.ttsPlay)
            return
        }
        tts = TTSJob(id: id, generation: generation, serverId: context.serverId)
        AudioBridge.engine?(Bridge.ttsPlay, id, payload)
        noteTTSState("playing", requestId: id)
    }

    private func setTTS(_ state: String, requestId: String, forward: (String, String, [String: Any])) {
        var merged = contextPayload()
        for (k, v) in forward.2 { merged[k] = v }
        AudioBridge.engine?(forward.0, forward.1, merged)
        if tts == nil {
            emit(Bridge.ttsState, requestId, ["state": state == "ended" || state == "failed" ? "stopped" : state])
            return
        }
        noteTTSState(state, requestId: tts?.id ?? requestId)
    }

    private func contextPayload() -> [String: Any] {
        ["serverId": context.serverId, "baseURL": context.baseURL, "speechURL": context.speechURL]
    }

    private func fail(id: String, code: String, message: String, requestType: String) {
        emit(Bridge.error, id, ["code": code, "message": message, "requestType": requestType])
    }

    private func emit(_ type: String, _ id: String, _ payload: [String: Any]) {
        guard !isRetired else { return }
        var payload = payload
        payload["serverId"] = context.serverId
        payload["baseURL"] = context.baseURL
        payload["speechURL"] = context.speechURL
        payload.removeValue(forKey: "token")
        if bridgeString(payload["sessionId"]) == nil {
            payload.removeValue(forKey: "sessionId")
        }
        rawEmit(type, id, payload)
    }
}

private struct SpeechJob {
    var id: String
    var generation: Int
    var serverId: String
    var sessionId: String?
    var closed: Bool
}

private struct TTSJob {
    var id: String
    var generation: Int
    var serverId: String
}
