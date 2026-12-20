import Foundation

/// Keep at most five minutes of mono PCM in memory, never on disk.
struct SpeechReplay {
    private(set) var chunks: [Data] = []
    private(set) var attempts = 0
    private(set) var complete = true
    private var bytes = 0
    var hasAudio: Bool { bytes > 0 }
    var canRetry: Bool { complete && attempts < 2 }

    mutating func append(_ chunk: Data) {
        guard complete, !chunk.isEmpty else { return }
        bytes += chunk.count
        guard bytes <= AudioProtocol.chunkBytes * 3000 else {
            chunks.removeAll()
            complete = false
            return
        }
        chunks.append(chunk)
    }

    mutating func beginRetry() -> Bool {
        guard canRetry else { return false }
        attempts += 1
        return true
    }
}
