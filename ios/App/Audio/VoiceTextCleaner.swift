import Foundation

struct VoiceTerm: Codable, Equatable, Sendable {
    let word: String
    let heard: [String]
}

struct VoiceLocalSettings: Codable, Equatable, Sendable {
    let modelId: String?
    let gpu: Bool
    let idleMinutes: Int

    init(modelId: String? = nil, gpu: Bool = true, idleMinutes: Int = 15) {
        self.modelId = modelId
        self.gpu = gpu
        self.idleMinutes = idleMinutes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        modelId = try c.decodeIfPresent(String.self, forKey: .modelId)
        gpu = try c.decodeIfPresent(Bool.self, forKey: .gpu) ?? true
        idleMinutes = try c.decodeIfPresent(Int.self, forKey: .idleMinutes) ?? 15
    }
}

struct VoiceCloudSettings: Codable, Equatable, Sendable {
    let providerId: String?
    let model: String

    init(providerId: String? = nil, model: String = "") {
        self.providerId = providerId
        self.model = model
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let stringId = try? c.decodeIfPresent(String.self, forKey: .providerId) {
            providerId = stringId
        } else if let intId = try? c.decodeIfPresent(Int.self, forKey: .providerId) {
            providerId = String(intId)
        } else {
            providerId = nil
        }
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
    }
}

struct VoicePolishSettings: Decodable, Equatable, Sendable {
    let enabled: Bool
    let hasAgent: Bool
    let instructions: String
    let consentedAgent: String?

    private enum CodingKeys: String, CodingKey {
        case enabled, agent, instructions, consentedAgent
    }

    init(enabled: Bool = false, hasAgent: Bool = false, instructions: String = "", consentedAgent: String? = nil) {
        self.enabled = enabled
        self.hasAgent = hasAgent
        self.instructions = instructions
        self.consentedAgent = consentedAgent
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        hasAgent = (try? c.decodeNil(forKey: .agent)) == false
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        consentedAgent = try c.decodeIfPresent(String.self, forKey: .consentedAgent)
    }

    var isReady: Bool {
        enabled && hasAgent && !(consentedAgent ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct VoiceServerSettings: Decodable, Equatable, Sendable {
    let enabled: Bool
    let engine: String?
    let local: VoiceLocalSettings
    let cloud: VoiceCloudSettings
    let language: String?
    let removeFillers: Bool
    let terms: [VoiceTerm]
    let polish: VoicePolishSettings

    private enum CodingKeys: String, CodingKey {
        case enabled, engine, local, cloud, language, removeFillers, terms, polish
    }

    init(
        enabled: Bool = true,
        engine: String? = nil,
        local: VoiceLocalSettings = .init(),
        cloud: VoiceCloudSettings = .init(),
        language: String? = nil,
        removeFillers: Bool = true,
        terms: [VoiceTerm] = [],
        polish: VoicePolishSettings = .init()
    ) {
        self.enabled = enabled
        self.engine = engine
        self.local = local
        self.cloud = cloud
        self.language = language
        self.removeFillers = removeFillers
        self.terms = terms
        self.polish = polish
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        engine = try c.decodeIfPresent(String.self, forKey: .engine)
        local = try c.decodeIfPresent(VoiceLocalSettings.self, forKey: .local) ?? .init()
        cloud = try c.decodeIfPresent(VoiceCloudSettings.self, forKey: .cloud) ?? .init()
        language = try c.decodeIfPresent(String.self, forKey: .language)
        removeFillers = try c.decodeIfPresent(Bool.self, forKey: .removeFillers) ?? true
        terms = try c.decodeIfPresent([VoiceTerm].self, forKey: .terms) ?? []
        polish = try c.decodeIfPresent(VoicePolishSettings.self, forKey: .polish) ?? .init()
    }

    var isPolishReady: Bool {
        enabled && polish.isReady
    }
}

struct VoiceServerStatus: Decodable, Equatable, Sendable {
    let engine: String?
    let ready: Bool
    let problem: String?
    let engineInstalled: Bool

    private enum CodingKeys: String, CodingKey {
        case engine, ready, problem, engineInstalled
    }

    init(engine: String? = nil, ready: Bool = false, problem: String? = nil, engineInstalled: Bool = false) {
        self.engine = engine
        self.ready = ready
        self.problem = problem
        self.engineInstalled = engineInstalled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engine = try c.decodeIfPresent(String.self, forKey: .engine)
        ready = try c.decodeIfPresent(Bool.self, forKey: .ready) ?? false
        problem = try c.decodeIfPresent(String.self, forKey: .problem)
        engineInstalled = try c.decodeIfPresent(Bool.self, forKey: .engineInstalled) ?? false
    }
}

/// Deterministic post-processing aligned with upstream `src/lib/voice/text`:
/// CJK punctuation widening, optional filler stripping, and glossary term spelling.
enum VoiceTextCleaner {
    static func clean(
        _ raw: String,
        language: String?,
        removeFillers: Bool,
        terms: [VoiceTerm],
        polished: Bool
    ) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        if !polished {
            if shouldWidenChinesePunctuation(text, language: language) {
                text = widenChinesePunctuation(text)
            }
            if removeFillers {
                text = stripFillers(text, language: language)
            }
        }
        if !terms.isEmpty {
            text = applyTerms(text, terms: terms)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { isCJKScalar($0) }
    }

    private static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0xF900...0xFAFF).contains(v)
    }

    private static func shouldWidenChinesePunctuation(_ text: String, language: String?) -> Bool {
        if language == "zh" || language == "yue" { return true }
        return containsCJK(text)
    }

    /// Widens ASCII punctuation adjacent to CJK characters without corrupting decimals or filenames.
    static func widenChinesePunctuation(_ text: String) -> String {
        let map: [Character: Character] = [
            ",": "，",
            ".": "。",
            "?": "？",
            "!": "！",
            ";": "；",
            ":": "：",
        ]
        let chars = Array(text)
        var out = String()
        out.reserveCapacity(text.count)
        for i in chars.indices {
            let ch = chars[i]
            guard let wide = map[ch] else {
                out.append(ch)
                continue
            }
            let prev = i > 0 ? chars[i - 1] : nil
            let next = i + 1 < chars.count ? chars[i + 1] : nil
            let prevCJK = prev?.unicodeScalars.first.map(isCJKScalar) ?? false
            let nextCJK = next?.unicodeScalars.first.map(isCJKScalar) ?? false
            let betweenASCIIWord = (prev?.isASCII == true && (prev?.isLetter == true || prev?.isNumber == true))
                && (next?.isASCII == true && (next?.isLetter == true || next?.isNumber == true))
            if (prevCJK || nextCJK) && !betweenASCIIWord {
                out.append(wide)
            } else {
                out.append(ch)
            }
        }
        return out
    }

    static func stripFillers(_ text: String, language: String?) -> String {
        // Match src/lib/voice/text/fillers.ts: preserve meaningful words and standalone answers.
        let latin = [
            "en": "u+m+|u+h+m*|er|e+r+m+|h+m+|m{3,}", "de": "ä+h+m*|ö+h+m*|e+h+m+|h+m+|m{3,}",
            "es": "e+h{2,}|e+h+m+|e+m+|h+m+|m{3,}", "fr": "e+u+h+|h+e+u+|h+u+m+|h+m+|m{3,}",
            "it": "e+h{2,}|e+h+m+|u+h+m+|h+m+|m{3,}", "pt": "h+ã+|ã+h+|h+u+m+|h+m+|m{3,}",
            "nl": "e+h+m*|u+h+m*|h+m+|m{3,}"
        ]
        let neutral = "u+h+m*|u+m{2,}|e+r+m+|h+m+|m{3,}"
        var spaced = latin[language ?? ""] ?? (containsCJK(text) ? "u+m+|" + neutral : neutral)
        if language == "ru" { spaced += "|э+м*|х+м+|м{3,}" }
        let word = #"[\p{L}\p{N}\p{M}_/'’\-&&[^\p{Han}\p{Hiragana}\p{Katakana}]]"#
        var sounds = #"(?<!\#(word))(?<!\#(word)\.)(?:\#(spaced))(?!\#(word)|\.\#(word))"#
        if containsCJK(text), language != "ja", language != "ko" {
            let cantonese = language == "yue" || text.rangeOfCharacter(from: CharacterSet(charactersIn: "嘅咗喺哋嘢冇嗰嚟啲")) != nil
            sounds += cantonese ? #"|(?<![\p{L}\p{N}\p{M}])呃+(?![\p{L}\p{N}\p{M}])"# : #"|(?<![打嗯呃])嗯*呃[嗯呃]*(?![逆嗯呃])"#
            sounds += #"|嗯+(?=[^\S\r\n]*[，,、…])|(?<![\p{L}\p{N}\p{M}])[额額]+(?![\p{L}\p{N}\p{M}])"#
        }
        let pattern = #"(?i)(\#(sounds))(?!\s*[?？؟!！])(?:\s*(?:[,，、،]|…+|\.{3}))?\s*"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let source = text as NSString
        var out = text as NSString
        let caseless = text == text.uppercased()
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let sound = source.substring(with: match.range(at: 1))
            if !caseless && sound.count > 1 && sound == sound.uppercased() && sound != sound.lowercased() { continue }
            out = out.replacingCharacters(in: match.range, with: "") as NSString
        }
        return (out as String).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func applyTerms(_ text: String, terms: [VoiceTerm]) -> String {
        var pairs: [(needle: String, replacement: String)] = []
        for term in terms {
            let word = term.word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty else { continue }
            for heard in term.heard {
                let h = heard.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !h.isEmpty, h != word else { continue }
                pairs.append((h, word))
            }
            // Normalize ASCII casing of the canonical word itself (e.g. "typescript" -> "TypeScript").
            if word.unicodeScalars.allSatisfy({ $0.isASCII }) {
                pairs.append((word, word))
            }
        }
        // Longer phrases match first so partial phrases don't break multi-word corrections.
        pairs.sort { $0.needle.count > $1.needle.count }

        var out = text
        for (needle, replacement) in pairs {
            let escaped = NSRegularExpression.escapedPattern(for: needle)
            let isLatinBoundary = needle.unicodeScalars.allSatisfy { $0.isASCII }
            let pattern = isLatinBoundary ? "(?i)(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_])" : escaped
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            let template = NSRegularExpression.escapedTemplate(for: replacement)
            out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: template)
        }
        return out
    }
}