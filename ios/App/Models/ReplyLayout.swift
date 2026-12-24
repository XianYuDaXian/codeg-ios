import Foundation

// Keep Markdown containers together. Never split a table, a fenced block or a reference definition.
enum ReplyLayout {
    static func sections(_ source: String, target: Int = 1600) -> [String] {
        guard source.utf8.count > target, !source.contains("]: ") else { return [source] }
        var start = source.startIndex
        var cursor = start
        var fence: (marker: Character, length: Int)?
        var parts: [String] = []
        while cursor < source.endIndex {
            let end = source[cursor...].firstIndex(where: \.isNewline) ?? source.endIndex
            let line = source[cursor..<end].drop(while: { $0 == " " || $0 == "\t" })
            cursor = end == source.endIndex ? end : source.index(after: end)
            if let marker = line.first, marker == "`" || marker == "~" {
                let length = line.prefix(while: { $0 == marker }).count
                if let open = fence {
                    if marker == open.marker, length >= open.length, line.dropFirst(length).allSatisfy(\.isWhitespace) {
                        fence = nil
                    }
                } else if length >= 3 { fence = (marker, length) }
            }
            guard fence == nil, line.isEmpty, source[start..<cursor].utf8.count >= target,
                  cursor < source.endIndex, !source[cursor].isWhitespace else { continue }
            parts.append(String(source[start..<cursor]))
            start = cursor
        }
        if start < source.endIndex { parts.append(String(source[start...])) }
        return parts
    }

    static func preview(_ text: String, limit: Int = 1536, lines: Int = 24) -> String? {
        var remaining = lines
        let prefix = text.prefix(limit).prefix { char in
            if char.isNewline { remaining -= 1 }
            return remaining > 0
        }
        return prefix.endIndex < text.endIndex ? String(prefix) : nil
    }
}
