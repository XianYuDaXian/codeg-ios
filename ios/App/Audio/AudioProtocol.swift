import Foundation

/// Wire helpers for upstream `/api/voice_*` transcription and `/api/ios/tts`. No secrets and no audio hardware.
enum AudioProtocol {
    /// Upstream Codeg voice feature uses 16 kHz mono PCM16 (`s16le`).
    static let sampleRate = 16_000
    static let channels = 1
    static let bytesPerSample = 2
    /// 100 ms of 16 kHz mono s16le.
    static let chunkBytes = sampleRate * bytesPerSample * channels / 10
    /// Upstream `MAX_CHUNK_SAMPLES` (5 seconds per `voice_append` call).
    static let maxChunkSamples = 5 * sampleRate
    static let maxChunkBytes = maxChunkSamples * bytesPerSample
    /// Upstream `MAX_RECORDING_SAMPLES` (10 minutes + 5 seconds tail).
    static let maxRecordingSamples = (10 * 60 + 5) * sampleRate
    static let maxRecordingBytes = maxRecordingSamples * bytesPerSample
    /// Header carrying URL-encoded JSON arguments for `POST /api/voice_append`.
    static let binaryArgsHeader = "x-codeg-args"

    private static let rfc3986Unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func jsonData(_ object: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object) else {
            throw AudioProtocolError.invalidJSON
        }
        return try JSONSerialization.data(withJSONObject: object)
    }

    static func voiceEndpoint(baseURL: String, command: String) -> URL? {
        guard var parts = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        guard parts.scheme == "http" || parts.scheme == "https", let host = parts.host, !host.isEmpty else {
            return nil
        }
        let trimmed = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        parts.path = trimmed + "/api/" + command
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }

    static func encodeBinaryArgs(sessionId: String, offset: UInt64) -> String? {
        guard let data = try? jsonData(["sessionId": sessionId, "offset": offset]),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return json.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved)
    }

    static func ttsEndpoint(baseURL: String) -> URL? {
        voiceEndpoint(baseURL: baseURL, command: "ios/tts")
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

    static func voiceErrorCode(data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let key = string(object["i18n_key"]), !key.isEmpty { return key }
        if let code = string(object["code"]), !code.isEmpty { return code }
        return nil
    }

    static func voiceErrorMessage(data: Data, status: Int) -> String {
        if let key = voiceErrorCode(data: data) {
            switch key {
            case "voice.not_configured":
                return "服务端尚未配置语音输入，请在桌面端或网页「设置 → 语音输入」中启用"
            case "voice.engine_missing":
                return "服务端未安装离线语音引擎，请改用云端服务或补齐 codeg-speech"
            case "voice.model_missing":
                return "服务端尚未下载所选语音模型"
            case "voice.model_in_use":
                return "语音模型正在使用中，请稍后重试"
            case "voice.out_of_memory":
                return "服务端内存不足，请换小模型或改用云端服务"
            case "voice.session_gone":
                return "语音会话已过期，请重试"
            case "voice.audio_incomplete":
                return "音频上传不完整，请重试"
            case "voice.timed_out":
                return "语音识别超时，请重试"
            case "voice.cancelled":
                return "语音输入已取消"
            case "voice.cloud_unauthorized":
                return "云端语音服务鉴权失败，请检查模型供应商密钥"
            case "voice.cloud_unreachable":
                return "无法连接云端语音服务，请检查网络与地址"
            default:
                break
            }
        }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let message = string(object["message"]), !message.isEmpty {
            return String(message.prefix(200))
        }
        return "语音识别失败 (\(status))"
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

        expect(AudioProtocol.chunkBytes == 3200, "chunkBytes \(AudioProtocol.chunkBytes)")

        var chunker = PCMChunker()
        expect(chunker.append(Data(repeating: 1, count: 3199)).isEmpty, "3199 holds")
        let one = chunker.append(Data([2]))
        expect(one.count == 1 && one[0].count == 3200, "3200 emits")
        expect(chunker.flushEven() == nil, "exact flush empty")
        var batch = PCMChunker()
        let two = batch.append(Data(repeating: 3, count: 6400))
        expect(two.count == 2 && two.allSatisfy { $0.count == 3200 }, "6400")
        var odd = PCMChunker()
        _ = odd.append(Data(repeating: 4, count: 3))
        expect(odd.flushEven()?.count == 2, "odd tail dropped")

        let start = AudioProtocol.voiceEndpoint(baseURL: "https://lan.example:8787/", command: "voice_start")?.absoluteString ?? ""
        expect(start == "https://lan.example:8787/api/voice_start", "voice start url \(start)")
        let encoded = AudioProtocol.encodeBinaryArgs(sessionId: "s-1", offset: 1600) ?? ""
        expect(encoded.contains("%7B") && encoded.contains("1600"), "binary args \(encoded)")

        let spoken = SpeechText.segments(for: "你好。世界！\n```\nlet x = 1\n```\nNext sentence.")
        expect(spoken == ["你好。", "世界！", "Next sentence."], "segments \(spoken)")
        let fence = SpeechText.segments(for: "```swift\nprint(1)\n```")
        expect(fence.isEmpty, "fence-only \(fence)")
        let code = SpeechText.segments(for: "{\"tool\":\"bash\",\"cmd\":\"ls\"}")
        expect(code.isEmpty, "drop tool log \(code)")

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
        expect(AudioProtocol.ttsRequest(baseURL: "https://lan.example", token: "bad\ntok", text: "hi") == nil, "newline token")

        return failures
    }
}