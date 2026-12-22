import Foundation

/// Dictation and TTS for the active server. Wraps `AudioCoordinator` and
/// routes its emit events to the callbacks AppModel observes.
@MainActor
final class VoiceController {
    var onMeter: (([Int]) -> Void)?
    var onTranscriptDelta: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onState: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private(set) var isRecording = false

    private var audio: AudioCoordinator?
    private var boundServerId: UUID?

    init() {}

    func start(server: CodegServer, token: String, speechURL: String, sessionId: String?, fromIsland: Bool = false) {
        let trimmed = speechURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isRecording = false
            onError?("服务端未配置语音输入地址")
            return
        }
        let coordinator = coordinator(for: server)
        isRecording = true
        coordinator.handle(
            "speech.start",
            id: UUID().uuidString,
            payload: speechPayload(server, token: token, speechURL: trimmed, sessionId: sessionId, fromIsland: fromIsland)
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

    private func speechPayload(_ server: CodegServer, token: String, speechURL: String, sessionId: String?, fromIsland: Bool) -> [String: Any] {
        [
            "serverId": server.id.uuidString,
            "baseURL": server.baseURL,
            "speechURL": speechURL,
            "fromIsland": fromIsland,
            "token": token,
            "sessionId": sessionId ?? "",
        ]
    }

    private func route(type: String, payload: [String: Any]) {
        switch type {
        case "speech.meter":
            if let levels = payload["levels"] as? [Int] { onMeter?(levels) }
        case Bridge.speechDelta:
            if let delta = payload["delta"] as? String {
                onTranscriptDelta?(delta)
            }
        case Bridge.speechFinal:
            isRecording = false
            onFinal?((payload["text"] as? String) ?? "")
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
