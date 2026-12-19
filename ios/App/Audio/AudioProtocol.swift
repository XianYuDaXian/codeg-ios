import Foundation

/// Wire helpers for transcription and TTS. No secrets and no audio hardware.
enum AudioProtocol {
    /// OpenAI Realtime API requires 24 kHz mono PCM16 (`audio/pcm`).
    static let sampleRate = 24_000
    static let channels = 1
    static let bytesPerSample = 2
    /// 100 ms of 24 kHz mono s16le.
    static let chunkBytes = sampleRate * bytesPerSample * channels / 10

    static func sessionUpdateObject(sessionType: String? = nil) -> [String: Any] {
        let resolvedType = (sessionType == "realtime") ? "realtime" : "transcription"
        return [
            "type": "session.update",
            "session": [
                "type": resolvedType,
                "audio": [
                    "input": [
                        "format": [
                            "type": "audio/pcm",
                            "rate": sampleRate,
                        ],
                        "transcription": [
                            "model": "gpt-4o-transcribe",
                        ],
                        "turn_detection": NSNull(),
                    ],
                ],
            ],
        ]
    }

    static func appendObject(pcm: Data) -> [String: Any] {
        [
            "type": "input_audio_buffer.append",
            "audio": pcm.base64EncodedString(),
        ]
    }

    static func commitObject() -> [String: Any] {
        ["type": "input_audio_buffer.commit"]
    }

    static func jsonData(_ object: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object) else {
            throw AudioProtocolError.invalidJSON
        }
        return try JSONSerialization.data(withJSONObject: object)
    }

    /// Passes the configured socket through. Adds `intent=transcription` only when absent.
    static func realtimeURL(from speechURL: String) -> URL? {
        guard var parts = URLComponents(string: speechURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        guard parts.scheme == "ws" || parts.scheme == "wss", let host = parts.host, !host.isEmpty else {
            return nil
        }
        var items = parts.queryItems ?? []
        if !items.contains(where: { $0.name == "intent" }) {
            items.append(URLQueryItem(name: "intent", value: "transcription"))
        }
        parts.queryItems = items.isEmpty ? nil : items
        return parts.url
    }

    static func ttsEndpoint(baseURL: String) -> URL? {
        guard var parts = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        guard parts.scheme == "http" || parts.scheme == "https", let host = parts.host, !host.isEmpty else {
            return nil
        }
        let trimmed = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        parts.path = trimmed + "/api/ios/tts"
        return parts.url
    }

    /// Authenticated Codeg server WebSocket proxy `/ws/ios/speech` so upstream API keys stay server-side.
    static func speechProxyURL(baseURL: String) -> URL? {
        guard var parts = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        guard let host = parts.host, !host.isEmpty else { return nil }
        if parts.scheme == "https" {
            parts.scheme = "wss"
        } else if parts.scheme == "http" {
            parts.scheme = "ws"
        } else if parts.scheme != "ws" && parts.scheme != "wss" {
            return nil
        }
        let trimmed = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        parts.path = trimmed + "/ws/ios/speech"
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }

    static func ttsRequest(baseURL: String, token: String, text: String) -> URLRequest? {
        guard let url = ttsEndpoint(baseURL: baseURL) else { return nil }
        let bearer = token.hasPrefix("Bearer ") ? String(token.dropFirst("Bearer ".count)) : token
        guard !bearer.isEmpty, !bearer.contains("\n"), !bearer.contains("\r") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? jsonData(["text": text])
        guard request.httpBody != nil else { return nil }
        return request
    }

    static func interpret(_ object: [String: Any]) -> SpeechServerEvent {
        guard let type = string(object["type"]) else { return .ignore }
        switch type {
        case "session.created":
            let sessionType = (object["session"] as? [String: Any]).flatMap { string($0["type"]) }
            return .created(sessionType)
        case "session.updated":
            return .updated
        case _ where type.hasSuffix(".delta"):
            return .delta(string(object["delta"]) ?? "")
        case _ where type.hasSuffix(".completed") && (object["transcript"] != nil || object["text"] != nil || type == "conversation.item.input_audio_transcription.completed"):
            if let transcript = string(object["transcript"]) { return .completed(transcript) }
            if let text = string(object["text"]) { return .completed(text) }
            return .completed(nil)
        case "error":
            return .failure(errorMessage(object))
        default:
            return .ignore
        }
    }

    static func errorMessage(_ object: [String: Any]) -> String {
        if let message = string(object["message"]), !message.isEmpty { return message }
        if let error = object["error"] as? [String: Any], let message = string(error["message"]), !message.isEmpty {
            return message
        }
        return "语音服务错误"
    }

    static func httpErrorMessage(data: Data, status: Int) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let message = string(object["message"]), !message.isEmpty {
            return String(message.prefix(200))
        }
        return "朗读失败 (\(status))"
    }

    static func looksLikeMP3(_ data: Data) -> Bool {
        guard data.count >= 2 else { return false }
        if data.starts(with: Data("ID3".utf8)) { return true }
        return data[0] == 0xFF && (data[1] & 0xE0) == 0xE0
    }

    static func payloadString(_ payload: [String: Any], _ key: String) -> String? {
        switch payload[key] {
        case let value as String:
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        default:
            return nil
        }
    }

    static func payloadBool(_ payload: [String: Any], _ key: String) -> Bool {
        switch payload[key] {
        case let value as Bool:
            return value
        case let value as NSNumber:
            return value.boolValue
        default:
            return false
        }
    }

    private static func string(_ value: Any?) -> String? {
        switch value {
        case let text as String:
            return text
        default:
            return nil
        }
    }
}

enum AudioProtocolError: Error {
    case invalidJSON
}

enum SpeechServerEvent: Equatable {
    case created(String?)
    case updated
    case delta(String)
    case completed(String?)
    case failure(String)
    case ignore
}

/// Folds incremental deltas and occasional full snapshots into one preview string.
struct TranscriptFold: Equatable {
    private(set) var accumulated = ""

    mutating func ingest(delta: String) -> String? {
        guard !delta.isEmpty else { return nil }
        if accumulated.isEmpty {
            accumulated = delta
            return delta
        }
        if delta.hasPrefix(accumulated) {
            let suffix = String(delta.dropFirst(accumulated.count))
            accumulated = delta
            return suffix.isEmpty ? nil : suffix
        }
        if accumulated.hasSuffix(delta) { return nil }
        accumulated += delta
        return delta
    }
}

struct PCMChunker: Equatable {
    private var pending = Data()

    mutating func append(_ pcm: Data) -> [Data] {
        guard !pcm.isEmpty else { return [] }
        pending.append(pcm)
        var chunks: [Data] = []
        while pending.count >= AudioProtocol.chunkBytes {
            chunks.append(pending.prefix(AudioProtocol.chunkBytes))
            pending.removeFirst(AudioProtocol.chunkBytes)
        }
        return chunks
    }

    /// Tail frame. Drops a trailing odd byte so the chunk stays whole s16le samples.
    mutating func flushEven() -> Data? {
        if pending.count % 2 == 1 {
            pending.removeLast()
        }
        guard !pending.isEmpty else { return nil }
        let tail = pending
        pending.removeAll(keepingCapacity: false)
        return tail
    }
}

enum SpeechText {
    static func segments(for text: String) -> [String] {
        splitSentences(stripFences(text)).flatMap(splitLong).filter { !looksLikeCode($0) }
    }

    static func stripFences(_ text: String) -> String {
        let parts = text.components(separatedBy: "```")
        var kept = ""
        for (index, part) in parts.enumerated() where index % 2 == 0 {
            kept += part
        }
        return kept
    }

    static func splitSentences(_ text: String) -> [String] {
        let chars = Array(text)
        var sentences: [String] = []
        var start = 0
        var index = 0
        func emit(through end: Int) {
            let raw = String(chars[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty { sentences.append(raw) }
            start = end
        }
        while index < chars.count {
            let char = chars[index]
            if char == "\n" || char == "\r" {
                emit(through: index)
                index += 1
                start = index
                continue
            }
            if "。！？!?；;".contains(char) {
                emit(through: index + 1)
                index += 1
                continue
            }
            if char == "." {
                let nextIsBreak = index + 1 >= chars.count || chars[index + 1] == " " || chars[index + 1] == "\n"
                let prev = index > 0 ? chars[index - 1] : " "
                if nextIsBreak && !prev.isNumber {
                    emit(through: index + 1)
                    index += 1
                    continue
                }
            }
            index += 1
        }
        emit(through: chars.count)
        return sentences
    }

    static func splitLong(_ sentence: String) -> [String] {
        guard sentence.count > 180 else { return [sentence] }
        var parts: [String] = []
        var buffer = ""
        for char in sentence {
            buffer.append(char)
            let soft = buffer.count >= 80 && "，、, ".contains(char)
            if soft || buffer.count >= 120 {
                let piece = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { parts.append(piece) }
                buffer = ""
            }
        }
        let tail = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { parts.append(tail) }
        return parts
    }

    static func looksLikeCode(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if trimmed.hasPrefix("{"), trimmed.hasSuffix("}") { return true }
        if trimmed.hasPrefix("["), trimmed.hasSuffix("]"), trimmed.contains("{") { return true }
        if trimmed.count >= 24 {
            let symbols = trimmed.filter { "{}[]();=<>".contains($0) }.count
            if symbols * 5 >= trimmed.count { return true }
        }
        if trimmed.count > 500 {
            let hasCJK = trimmed.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
            if !hasCJK { return true }
        }
        return false
    }
}

enum AudioSelfCheck {
    static func failures() -> [String] {
        var failures: [String] = []
        func expect(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        expect(AudioProtocol.chunkBytes == 4800, "chunkBytes \(AudioProtocol.chunkBytes)")

        var chunker = PCMChunker()
        expect(chunker.append(Data(repeating: 1, count: 4799)).isEmpty, "4799 holds")
        let one = chunker.append(Data([2]))
        expect(one.count == 1 && one[0].count == 4800, "4800 emits")
        expect(chunker.flushEven() == nil, "exact flush empty")
        var batch = PCMChunker()
        let two = batch.append(Data(repeating: 3, count: 9600))
        expect(two.count == 2 && two.allSatisfy { $0.count == 4800 }, "9600")
        var odd = PCMChunker()
        _ = odd.append(Data(repeating: 4, count: 3))
        expect(odd.flushEven()?.count == 2, "odd tail dropped")

        do {
            let data = try AudioProtocol.jsonData(AudioProtocol.sessionUpdateObject(sessionType: "realtime"))
            let text = String(decoding: data, as: UTF8.self)
            expect(text.contains("\"type\":\"session.update\""), "update type")
            expect(text.contains("\"type\":\"audio\\/pcm\"") || text.contains("\"type\":\"audio/pcm\""), "pcm type \(text)")
            expect(text.contains("\"rate\":24000"), "rate")
            expect(text.contains("\"model\":\"gpt-4o-transcribe\""), "model")
            expect(text.contains("\"turn_detection\":null"), "turn null")
            let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let session = parsed?["session"] as? [String: Any]
            let input = ((session?["audio"] as? [String: Any])?["input"] as? [String: Any])
            expect(input?["turn_detection"] is NSNull, "turn NSNull")
            expect((session?["type"] as? String) == "realtime", "session type")
        } catch {
            failures.append("session json \(error)")
        }

        let sample = Data([0x00, 0x01])
        let append = AudioProtocol.appendObject(pcm: sample)
        expect((append["type"] as? String) == "input_audio_buffer.append", "append type")
        expect((append["audio"] as? String) == "AAE=", "append b64")
        expect((AudioProtocol.commitObject()["type"] as? String) == "input_audio_buffer.commit", "commit")

        expect(AudioProtocol.interpret(["type": "session.created", "session": ["type": "realtime"]]) == .created("realtime"), "created")
        expect(AudioProtocol.interpret(["type": "session.updated"]) == .updated, "updated")
        expect(
            AudioProtocol.interpret([
                "type": "conversation.item.input_audio_transcription.delta",
                "delta": "你",
            ]) == .delta("你"),
            "delta"
        )
        expect(
            AudioProtocol.interpret([
                "type": "conversation.item.input_audio_transcription.completed",
                "transcript": "你好",
            ]) == .completed("你好"),
            "completed"
        )
        expect(
            AudioProtocol.interpret(["type": "error", "error": ["message": "boom"]]) == .failure("boom"),
            "error object"
        )
        expect(AudioProtocol.interpret(["type": "input_audio_buffer.committed"]) == .ignore, "ignore committed")

        var fold = TranscriptFold()
        expect(fold.ingest(delta: "ab") == "ab", "fold first")
        expect(fold.ingest(delta: "ab") == nil, "fold dup")
        expect(fold.ingest(delta: "abcd") == "cd", "fold snapshot")
        expect(fold.accumulated == "abcd", "fold acc")

        let spoken = SpeechText.segments(for: "你好。世界！\n```\nlet x = 1\n```\nNext sentence.")
        expect(spoken == ["你好。", "世界！", "Next sentence."], "segments \(spoken)")
        let fence = SpeechText.segments(for: "```swift\nprint(1)\n```")
        expect(fence.isEmpty, "fence-only \(fence)")
        let code = SpeechText.segments(for: "{\"tool\":\"bash\",\"cmd\":\"ls\"}")
        expect(code.isEmpty, "drop tool log \(code)")

        let ws = AudioProtocol.realtimeURL(from: "ws://lan.example/v1/realtime")?.absoluteString ?? ""
        expect(ws.contains("intent=transcription"), "intent \(ws)")
        let kept = AudioProtocol.realtimeURL(from: "wss://lan.example/v1/realtime?intent=other")?.absoluteString ?? ""
        expect(kept.contains("intent=other") && !kept.contains("intent=transcription"), "keep intent \(kept)")
        expect(AudioProtocol.realtimeURL(from: "http://lan.example/v1/realtime") == nil, "reject http ws")

        let tts = AudioProtocol.ttsEndpoint(baseURL: "https://lan.example:8787/")?.absoluteString ?? ""
        expect(tts == "https://lan.example:8787/api/ios/tts", "tts url \(tts)")
        let nested = AudioProtocol.ttsEndpoint(baseURL: "https://lan.example/app")?.path ?? ""
        expect(nested == "/app/api/ios/tts", "nested \(nested)")
        expect(AudioProtocol.ttsEndpoint(baseURL: "file:///tmp/x") == nil, "reject file")

        let request = AudioProtocol.ttsRequest(baseURL: "https://lan.example", token: "tok en", text: "你好")
        let body = request?.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        expect(body?.keys.sorted() == ["text"], "body keys")
        expect((body?["text"] as? String) == "你好", "body text")
        expect(request?.value(forHTTPHeaderField: "Authorization") == "Bearer tok en", "bearer")
        expect(request?.httpMethod == "POST", "post")
        expect(AudioProtocol.ttsRequest(baseURL: "https://lan.example", token: "", text: "x") == nil, "empty token")

        expect(AudioProtocol.looksLikeMP3(Data("ID3".utf8) + Data([0, 1])), "id3")
        expect(AudioProtocol.looksLikeMP3(Data([0xFF, 0xFB, 0x90])), "frame")
        expect(!AudioProtocol.looksLikeMP3(Data("{".utf8)), "not mp3")
        expect(AudioProtocol.payloadString(["serverId": "  abc  "], "serverId") == "abc", "payload trim")
        expect(AudioProtocol.payloadString(["serverId": ""], "serverId") == nil, "payload empty")
        return failures
    }
}
