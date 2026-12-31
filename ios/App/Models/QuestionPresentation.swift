import Foundation

struct QuestionPresentation {
    struct Item {
        let spec: QuestionSpec
        let allowOther: Bool
        var selected: [String] = []

        var other: [String] {
            selected.filter { value in !spec.options.contains { $0.label == value } }
        }
    }

    let questions: [Item]
    let answer: String?
    var prompt: String { questions.map(\.spec.question).filter { !$0.isEmpty }.joined(separator: "\n") }

    static func optionTitle(_ label: String) -> String {
        let title = label.replacingOccurrences(of: #"(?i)^\s*\(recommended\)\s*|\s*\(recommended\)\s*$"#, with: "", options: .regularExpression)
        return title.isEmpty ? label : title
    }

    private typealias Object = [String: Any]
    private static let names: Set<String> = ["ask_user_question", "askuserquestion", "ask_user", "askuser",
                                              "request_user_input", "requestuserinput", "question", "提问", "询问用户"]
    private static let answeredReportPrefix = "The user answered your question(s):"
    private static let reportTail = "\nProceed with your task using these answers now."
    private static let droidQueuedTail = "\n\nPending queued questions:"

    private static func isQuestion(_ name: String) -> Bool {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if names.contains(key) { return true }
        guard !key.contains(where: \.isWhitespace), key.hasPrefix("mcp__") || key.hasPrefix("codeg-mcp") || key.hasPrefix("functions.") else { return false }
        let base = key.components(separatedBy: "__").last ?? key
        return names.contains(base.components(separatedBy: CharacterSet(charactersIn: "/.:")).last ?? "")
    }

    private static func decoded(_ value: Any?) -> Any? {
        guard let string = value as? String else { return value }
        let text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.first == "{" || text.first == "[" else { return text }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? text
    }

    static func parse(name: String, input: String?, output: String?, content: String? = nil) -> Self? {
        guard isQuestion(name) else { return nil }
        let root = decoded(input) as? Object ?? [:]
        let args = root["questions"] == nil ? (decoded(root["arguments"]) as? Object ?? root) : root
        let raw = args["questions"] as? [Object] ?? [args]
        var items = raw.compactMap { object -> Item? in
            guard let spec = CodegJSONRead.question(object),
                  !spec.question.isEmpty || !spec.options.isEmpty || spec.isSecret == true else { return nil }
            return Item(spec: spec, allowOther: (object["allowOther"] ?? object["allow_other"]) as? Bool != false)
        }
        guard !items.isEmpty else { return nil }
        let sources = [output, content].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !sources.isEmpty else { return Self(questions: items, answer: nil) }
        if items.allSatisfy({ $0.spec.isSecret == true }) { return Self(questions: items, answer: "已隐藏私密回答") }
        for source in sources {
            if let outcome = resolve(source, items: items, depth: 0) {
                if outcome.declined { return Self(questions: items, answer: "已跳过") }
                for index in items.indices where items[index].spec.isSecret != true {
                    items[index].selected = outcome.picks[index] ?? []
                }
                let summary = items.flatMap { item in item.spec.isSecret == true ? ["已隐藏私密回答"] : item.selected }
                return Self(questions: items, answer: summary.isEmpty ? "未选择" : summary.joined(separator: "、"))
            }
        }
        return Self(questions: items, answer: "未记录答案")
    }

    private struct Outcome {
        var declined = false
        var picks: [Int: [String]] = [:]
    }

    private static func resolve(_ value: Any, items: [Item], depth: Int) -> Outcome? {
        guard depth < 9 else { return nil }
        let body = decoded(value)
        if let object = body as? Object {
            if object["declined"] as? Bool == true { return Outcome(declined: true) }
            if let answers = object["answers"] as? Object {
                var result = Outcome()
                for (i, item) in items.enumerated() {
                    let spec = item.spec
                    let id = spec.id.isEmpty ? "question_\(i)" : spec.id
                    if let answer = answers[id] ?? answers[spec.question] {
                        result.picks[i] = labels(answer, spec: spec)
                    }
                }
                if !result.picks.isEmpty { return result }
                if answers.isEmpty && object["note"] != nil { return Outcome(declined: true) }
            }
            if let answers = object["answers"] as? [Any] {
                var result = Outcome()
                if let strings = answers as? [String], items.count == 1 {
                    return Outcome(picks: [0: labels(strings, spec: items[0].spec)])
                }
                for (offset, answer) in answers.enumerated() {
                    let fields = answer as? Object
                    let id = fields?["id"] as? String ?? fields?["question_id"] as? String ?? ""
                    let question = fields?["question"] as? String ?? ""
                    let header = fields?["header"] as? String ?? ""
                    let index: Int?
                    if !id.isEmpty && items.contains(where: { !$0.spec.id.isEmpty }) {
                        index = items.firstIndex { $0.spec.id == id }
                    } else if !question.isEmpty {
                        index = items.indices.first { i in
                            result.picks[i] == nil && items[i].spec.question == question && (header.isEmpty || items[i].spec.header == header)
                        }
                    } else { index = offset }
                    guard let index, items.indices.contains(index) else { continue }
                    result.picks[index] = labels(answer, spec: items[index].spec)
                }
                if !result.picks.isEmpty || answers.isEmpty { return result }
            }
            for key in ["structuredContent", "structured_content", "value", "result", "Ok", "ok", "metadata", "content", "text", "output"] {
                if let nested = object[key], let outcome = resolve(nested, items: items, depth: depth + 1) { return outcome }
            }
            if items.count == 1 {
                let selected = labels(object, spec: items[0].spec)
                if !selected.isEmpty { return Outcome(picks: [0: selected]) }
            }
        } else if let array = body as? [Any] {
            for child in array {
                if let outcome = resolve(child, items: items, depth: depth + 1) { return outcome }
            }
        } else if let text = body as? String {
            let text = text.replacingOccurrences(of: "\r\n", with: "\n")
            if text.hasPrefix("Wall time:"), let range = text.range(of: "Output:\n") {
                return resolve(String(text[range.upperBound...]), items: items, depth: depth + 1)
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("The user did not answer")
                || trimmed.hasPrefix("The user dismissed")
                || trimmed.hasPrefix("The user has indicated they have provided enough answers")
                || trimmed == "(No answer provided)"
                || trimmed == "Tool execution cancelled by user"
                || trimmed == "Tool execution cancelled by user."
                || trimmed == "Error: Tool execution cancelled by user"
                || trimmed == "Error: Tool execution cancelled by user." {
                return Outcome(declined: true)
            }
            // v0.62 多行问答答案锚定解析：按原问题文本定位区间，避免多行自由输入被拆断。
            if let anchored = parseAnchoredReport(text, items: items) {
                return anchored
            }
            if let droid = parseDroidReport(trimmed, items: items) {
                return droid
            }
            if text.hasPrefix("User has answered your questions:") || text.hasPrefix("Your questions have been answered:") {
                var result = Outcome()
                for (i, item) in items.enumerated() {
                    let keyToken = "\"\(item.spec.question)\"="
                    guard let keyRange = text.range(of: keyToken) else { continue }
                    let afterEq = text[keyRange.upperBound...]
                    let nextAnchor: String.Index? = items.dropFirst(i + 1).compactMap { next in
                        guard !next.spec.question.isEmpty else { return nil }
                        return afterEq.range(of: ", \"\(next.spec.question)\"=")?.lowerBound
                    }.min()
                    if afterEq.hasPrefix("\"") {
                        let rest = afterEq.dropFirst()
                        let endCandidates = [
                            "\", \"", "\". You can", "\" notes:", "\" selected preview:"
                        ].compactMap { rest.range(of: $0)?.lowerBound }
                        let end = ([nextAnchor].compactMap { $0 } + endCandidates).min()
                            ?? rest.lastIndex(of: "\"")
                            ?? rest.endIndex
                        result.picks[i] = labels(String(rest[..<end]), spec: item.spec)
                    } else if afterEq.hasPrefix("(no option selected) notes: ") {
                        let rest = afterEq.dropFirst("(no option selected) notes: ".count)
                        let end = nextAnchor ?? rest.range(of: ". You can")?.lowerBound ?? rest.endIndex
                        result.picks[i] = labels(String(rest[..<end]), spec: item.spec)
                    }
                }
                return result.picks.isEmpty ? nil : result
            }
            let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            var result = Outcome()
            for i in lines.indices where i > 0 && lines[i].hasPrefix("→") {
                if let index = items.indices.first(where: { lines[i - 1].hasSuffix(items[$0].spec.question) }) {
                    result.picks[index] = labels(String(lines[i].dropFirst()), spec: items[index].spec)
                }
            }
            if !result.picks.isEmpty { return result }
            if items.count == 1, !trimmed.isEmpty, !trimmed.hasPrefix("{"), !trimmed.hasPrefix("["), trimmed != "null" {
                return Outcome(picks: [0: labels(trimmed, spec: items[0].spec)])
            }
        }
        return nil
    }

    /// 对齐 `src/lib/ask-question.ts` 的 `parseAnchoredReport`，完整保留多行答案文本。
    private static func parseAnchoredReport(_ body: String, items: [Item]) -> Outcome? {
        guard let from = body.range(of: answeredReportPrefix)?.lowerBound else { return nil }
        var found: [(index: Int, start: String.Index, valueStart: String.Index)] = []
        var cursor = from
        for (i, item) in items.enumerated() {
            let header = (item.spec.header ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let question = item.spec.question.trimmingCharacters(in: .whitespacesAndNewlines)
            let entry = "\n\(found.count + 1). [\(header)] \(question)\n   → "
            guard let range = body.range(of: entry, range: cursor..<body.endIndex) else { continue }
            cursor = range.upperBound
            found.append((index: i, start: range.lowerBound, valueStart: range.upperBound))
        }
        guard !found.isEmpty else { return nil }
        let tailStart = body.range(of: reportTail, options: .backwards)?.lowerBound
        let end = (tailStart != nil && tailStart! >= cursor) ? tailStart! : body.endIndex
        var result = Outcome()
        for pos in found.indices {
            let itemIndex = found[pos].index
            let upper = pos + 1 < found.count ? found[pos + 1].start : end
            let value = String(body[found[pos].valueStart..<upper]).trimmingCharacters(in: .whitespacesAndNewlines)
            result.picks[itemIndex] = labels(value, spec: items[itemIndex].spec)
        }
        return result
    }

    /// 对齐 `src/lib/ask-question.ts` 的 `parseDroidReport`，解析 Factory Droid 多行问答结果。
    private static func parseDroidReport(_ text: String, items: [Item]) -> Outcome? {
        var found: [(index: Int, start: String.Index, valueStart: String.Index)] = []
        var cursor = text.startIndex
        for (i, item) in items.enumerated() {
            let asked = "\(i + 1). [question] \(item.spec.question.trimmingCharacters(in: .whitespacesAndNewlines))\n[answer] "
            let entry = i == 0 ? asked : "\n\n\(asked)"
            guard let range = text.range(of: entry, range: cursor..<text.endIndex) else { return nil }
            if i == 0 && range.lowerBound != text.startIndex { return nil }
            cursor = range.upperBound
            found.append((index: i, start: range.lowerBound, valueStart: range.upperBound))
        }
        guard !found.isEmpty else { return nil }
        let end = text.range(of: droidQueuedTail, range: cursor..<text.endIndex)?.lowerBound ?? text.endIndex
        var result = Outcome()
        for pos in found.indices {
            let itemIndex = found[pos].index
            let upper = pos + 1 < found.count ? found[pos + 1].start : end
            let value = String(text[found[pos].valueStart..<upper]).trimmingCharacters(in: .whitespacesAndNewlines)
            result.picks[itemIndex] = labels(value, spec: items[itemIndex].spec)
        }
        return result
    }

    private static func labels(_ value: Any, spec: QuestionSpec) -> [String] {
        guard spec.isSecret != true else { return [] }
        let object = value as? Object
        let picks = ["selected", "labels", "answers", "answer", "label"].compactMap { object?[$0] }.first ?? value
        var values = picks as? [String] ?? []
        if let raw = picks as? String {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            values = spec.multiSelect && !spec.options.contains(where: { $0.label == text }) ? text.components(separatedBy: ", ") : [text]
        }
        if values.contains(where: { $0.hasPrefix("user_note: ") }) {
            values = values.filter { $0 != "None of the above" }.map { $0.hasPrefix("user_note: ") ? String($0.dropFirst(11)) : $0 }
        }
        if let custom = object?["custom"] as? String { values += custom.components(separatedBy: "\n") }
        return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && $0 != "(no selection)" }
    }
}
