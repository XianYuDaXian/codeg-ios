import Foundation

struct QuestionPresentation {
    let prompt: String
    let answer: String?

    static func parse(name: String, input: String?, output: String?) -> Self? {
        let key = name.lowercased().filter { $0.isLetter }
        guard ["askuserquestion", "askuser", "requestuserinput", "question", "提问", "询问用户"].contains(where: { key.hasSuffix($0) }) else { return nil }
        func object(_ text: String?) -> Any? {
            guard let text else { return nil }
            return try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)
        }
        let root = object(input) as? [String: Any]
        let items = root?["questions"] as? [[String: Any]] ?? root.map { [$0] } ?? []
        let prompts = items.compactMap { $0["question"] as? String }
        let prompt = prompts.isEmpty ? "智能体提问" : prompts.joined(separator: "\n")
        if items.contains(where: { ($0["isSecret"] as? Bool) == true || ($0["is_secret"] as? Bool) == true }) {
            return Self(prompt: prompt, answer: output == nil ? nil : "已隐藏私密回答")
        }
        guard let output, !output.isEmpty else { return Self(prompt: prompt, answer: nil) }
        if let result = object(output) as? [String: Any], result["declined"] as? Bool == true {
            return Self(prompt: prompt, answer: "已跳过")
        }
        func labels(_ value: Any, depth: Int) -> [String] {
            guard depth < 6 else { return [] }
            if let text = value as? String {
                if let nested = object(text), nested is [Any] || nested is [String: Any] { return labels(nested, depth: depth + 1) }
                return [text]
            }
            if let array = value as? [Any] { return array.flatMap { labels($0, depth: depth + 1) } }
            if let dict = value as? [String: Any] {
                for key in ["answers", "labels", "answer", "selected", "label", "text", "content"] {
                    if let nested = dict[key] { return labels(nested, depth: depth + 1) }
                }
                return items.enumerated().flatMap { index, item -> [String] in
                    let id = item["id"] as? String ?? "question_\(index)"
                    guard let nested = dict[id] ?? dict[item["question"] as? String ?? ""] else { return [] }
                    return labels(nested, depth: depth + 1)
                }
            }
            return []
        }
        let result = labels(output, depth: 0).joined(separator: "、")
        return Self(prompt: prompt, answer: result.isEmpty ? "已处理提问" : result)
    }
}
