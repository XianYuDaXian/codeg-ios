import Foundation

/// Attaches the duplex engine to the shell coordinator. Call once before speech or TTS.
@MainActor
enum AudioInstaller {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        AudioBridge.engine = { type, id, payload in
            Task { @MainActor in
                guard let host = AudioBridge.current, !host.isRetired else { return }
                let engine = EngineBox.shared.engine(for: host)
                engine.handle(type, id: id, payload: payload)
            }
        }
    }

    static func resetCurrent() {
        EngineBox.shared.reset()
    }
}

@MainActor
private enum EngineBox {
    static let shared = EngineBoxStore()
}

@MainActor
private final class EngineBoxStore {
    private var hostID: ObjectIdentifier?
    private var engine: AudioEngine?

    func engine(for host: AudioCoordinator) -> AudioEngine {
        let id = ObjectIdentifier(host)
        if hostID != id {
            engine?.reset()
            engine = AudioEngine(host: host)
            hostID = id
        }
        return engine!
    }

    func reset() {
        engine?.reset()
        engine = nil
        hostID = nil
    }
}
