import Foundation

/// Dictation (upstream `/api/voice_*`) and TTS (`/api/ios/tts`) for the active server.
/// Wraps `AudioCoordinator` and routes its emit events to the callbacks AppModel observes.
@MainActor
final class VoiceController {
    var onTranscriptDelta: ((String) -> Void)?
    var onSpeechMode: ((Bool) -> Void)?
    var onTranscriptPreview: ((String) -> Void)?
    var onFinal: ((String, String?) -> Void)?
    var onState: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private(set) var isRecording = false

    private var audio: AudioCoordinator?
    private var boundServerId: UUID?

    init() {}

    func start(server: CodegServer, token: String, language: String? = nil, sessionId: String?) {
        let coordinator = coordinator(for: server)
        isRecording = true
        coordinator.handle(
            "speech.start",
            id: UUID().uuidString,
            payload: speechPayload(server, token: token, language: language, sessionId: sessionId)
        )
    }

    func stop() {
        guard let audio else {
            isRecording = false
            return
        }
        audio.handle("speech.stop", id: UUID().uuidString, payload: [:])
    }

    func cancel() {
        isRecording = false
        audio?.handle("speech.cancel", id: UUID().uuidString, payload: [:])
    }

    func speak(text: String, server: CodegServer, token: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let coordinator = coordinator(for: server)
        coordinator.handle(
            "tts.play",
            id: UUID().uuidString,
            payload: [
                "serverId": server.id.uuidString,
                "baseURL": server.baseURL,
                "token": token,
                "text": trimmed,
            ]
        )
    }

    func stopSpeaking() {
        var payload: [String: Any] = [:]
        if let id = boundServerId?.uuidString {
            payload["serverId"] = id
        }
        audio?.handle("tts.stop", id: UUID().uuidString, payload: payload)
    }

    func reset() {
        audio?.reset()
        audio = nil
        boundServerId = nil
        isRecording = false
        AudioBridge.current = nil
    }

    private func coordinator(for server: CodegServer) -> AudioCoordinator {
        if boundServerId != server.id {
            audio?.reset()
            audio = nil
            boundServerId = server.id
        }
        if let audio { return audio }
        let created = AudioCoordinator(emit: { [weak self] type, _, payload in
            self?.route(type: type, payload: payload)
        })
        audio = created
        AudioBridge.current = created
        return created
    }

    private func speechPayload(
        _ server: CodegServer,
        token: String,
        language: String?,
        sessionId: String?
    ) -> [String: Any] {
        var payload: [String: Any] = [
            "serverId": server.id.uuidString,
            "baseURL": server.baseURL,
            "token": token,
            "sessionId": sessionId ?? "",
        ]
        if let language, !language.isEmpty {
            payload["language"] = language
        }
        return payload
    }

    private func route(type: String, payload: [String: Any]) {
        switch type {
        case Bridge.speechDelta:
            if let delta = payload["delta"] as? String {
                onTranscriptDelta?(delta)
            }
        case Bridge.speechMode:
            if let live = payload["live"] as? Bool { onSpeechMode?(live) }
        case Bridge.speechPreview:
            if let text = payload["text"] as? String {
                onTranscriptPreview?(text)
            }
        case Bridge.speechFinal:
            isRecording = false
            let text = (payload["text"] as? String) ?? ""
            let language = payload["language"] as? String
            onFinal?(text, language)
        case Bridge.speechCancel:
            isRecording = false
        case Bridge.ttsState:
            if let state = payload["state"] as? String {
                onState?(state)
            }
        case Bridge.error:
            isRecording = false
            onError?((payload["message"] as? String) ?? "语音出错")
        default:
            break
        }
    }
}