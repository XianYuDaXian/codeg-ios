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

/// Splits a streaming Markdown reply into settled top-level blocks (rendered once via `Equatable`)
/// plus one active trailing block whose unterminated syntax is temporarily closed so MarkdownUI
/// renders headings, emphasis, lists, tables, and code blocks continuously without a finish jump.
enum StreamingMarkdownLayout {
    struct Block: Equatable {
        let text: String
        let isComplete: Bool
    }

    enum SpecChunk: Equatable {
        case markdown(String, isComplete: Bool)
        case spec(String)
        case pendingSpec
    }

    /// Splits a reply into completed `spec`/`json-render` cards, pending (unclosed) spec blocks,
    /// and Markdown slices. During streaming, an unclosed spec fence stays `.pendingSpec` instead
    /// of feeding partial JSON into the card renderer.
    static func splitSpecAware(_ input: String, isStreaming: Bool) -> [SpecChunk] {
        guard input.contains("```spec") || input.contains("```json-render") else {
            return [.markdown(input, isComplete: !isStreaming)]
        }

        let lines = input.components(separatedBy: "\n")
        var chunks: [SpecChunk] = []
        var buffer: [String] = []
        var inSpec = false
        var outerFence: (marker: Character, length: Int)?

        func flushMarkdown(isComplete: Bool) {
            let joined = buffer.joined(separator: "\n").trimmingCharacters(in: .newlines)
            buffer.removeAll(keepingCapacity: true)
            guard !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            chunks.append(.markdown(joined, isComplete: isComplete))
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !inSpec {
                if let open = outerFence {
                    buffer.append(line)
                    if isClosingFence(trimmed, marker: open.marker, minLength: open.length) {
                        outerFence = nil
                    }
                    continue
                }
                if trimmed == "```spec" || trimmed.hasPrefix("```spec ") || trimmed == "```json-render" {
                    flushMarkdown(isComplete: true)
                    inSpec = true
                    continue
                }
                if let opened = openingFence(trimmed) {
                    outerFence = opened
                }
                buffer.append(line)
            } else {
                if trimmed == "```" {
                    let specBody = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    buffer.removeAll(keepingCapacity: true)
                    if !specBody.isEmpty {
                        chunks.append(.spec(specBody))
                    }
                    inSpec = false
                } else {
                    buffer.append(line)
                }
            }
        }

        if inSpec {
            if isStreaming {
                chunks.append(.pendingSpec)
            } else {
                let specBody = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !specBody.isEmpty {
                    chunks.append(.spec(specBody))
                }
            }
        } else {
            flushMarkdown(isComplete: !isStreaming)
        }

        return chunks
    }

    /// Splits `source` on top-level blank-line boundaries outside fenced code blocks.
    /// Every block before the last is settled (`isComplete == true`) so earlier SwiftUI
    /// `ReplySection` rows skip re-parsing while the trailing block grows.
    static func split(_ source: String) -> [Block] {
        guard !source.isEmpty else { return [] }
        if source.contains("]: ") {
            return [Block(text: source, isComplete: false)]
        }

        var blocks: [Block] = []
        var start = source.startIndex
        var cursor = start
        var fence: (marker: Character, length: Int)?

        while cursor < source.endIndex {
            let lineEnd = source[cursor...].firstIndex(where: \.isNewline) ?? source.endIndex
            let trimmed = source[cursor..<lineEnd].drop(while: { $0 == " " || $0 == "\t" })
            let nextCursor = lineEnd == source.endIndex ? lineEnd : source.index(after: lineEnd)

            if let open = fence {
                if isClosingFence(trimmed, marker: open.marker, minLength: open.length) {
                    fence = nil
                }
                cursor = nextCursor
                continue
            }

            if let opened = openingFence(trimmed) {
                fence = opened
                cursor = nextCursor
                continue
            }

            if trimmed.isEmpty {
                let candidate = source[start..<cursor]
                if !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   nextCursor < source.endIndex,
                   !source[nextCursor].isNewline,
                   !startsIndentedContinuation(source, at: nextCursor) {
                    let trimmedBlock = String(candidate).trimmingCharacters(in: .newlines)
                    if !trimmedBlock.isEmpty {
                        blocks.append(Block(text: trimmedBlock, isComplete: true))
                    }
                    start = nextCursor
                }
            }
            cursor = nextCursor
        }

        let tail = String(source[start...]).trimmingCharacters(in: .newlines)
        if !tail.isEmpty {
            blocks.append(Block(text: tail, isComplete: false))
        }
        return blocks
    }

    /// Temporarily closes unterminated fences and common inline Markdown spans in the active tail
    /// so `MarkdownUI` renders styled content instead of raw markers while tokens arrive.
    static func repairIncomplete(_ raw: String) -> String {
        guard !raw.isEmpty else { return raw }

        // 1. Check for an unclosed fenced code block first — inline delimiters inside code are literal.
        var fence: (marker: Character, length: Int)?
        var cursor = raw.startIndex
        while cursor < raw.endIndex {
            let lineEnd = raw[cursor...].firstIndex(where: \.isNewline) ?? raw.endIndex
            let trimmed = raw[cursor..<lineEnd].drop(while: { $0 == " " || $0 == "\t" })
            if let open = fence {
                if isClosingFence(trimmed, marker: open.marker, minLength: open.length) {
                    fence = nil
                }
            } else if let opened = openingFence(trimmed) {
                fence = opened
            }
            cursor = lineEnd == raw.endIndex ? lineEnd : raw.index(after: lineEnd)
        }

        if let open = fence {
            let closing = String(repeating: String(open.marker), count: open.length)
            return raw.hasSuffix("\n") ? raw + closing : raw + "\n" + closing
        }

        // 2. Repair inline syntax on the active tail without touching completed lines above.
        var out = raw

        // Avoid closing half-typed fence opener like "`" or "``" at the very start of the last line.
        let lastLineStart = out.lastIndex(of: "\n").map { out.index(after: $0) } ?? out.startIndex
        let lastLine = String(out[lastLineStart...])
        let trimmedLast = lastLine.trimmingCharacters(in: .whitespaces)
        if trimmedLast == "`" || trimmedLast == "``" || trimmedLast == "~" || trimmedLast == "~~" {
            return out
        }

        // Unclosed inline code backtick on the last line.
        let backtickCount = countUnescaped(in: lastLine, char: "`")
        if backtickCount % 2 == 1 {
            out.append("`")
            return out
        }

        // Unclosed inline link `[label](partial-url` on the last line.
        if let openBracket = lastLine.lastIndex(of: "["),
           let mid = lastLine[openBracket...].range(of: "]("),
           !lastLine[mid.upperBound...].contains(")") {
            out.append(")")
        }

        // Unclosed `**` bold span on the last line (ignoring characters inside inline code).
        let outsideCode = stripInlineCode(lastLine)
        if hasUnclosedDoubleDelimiter("**", in: outsideCode) {
            out.append("**")
        }
        if hasUnclosedDoubleDelimiter("~~", in: outsideCode) {
            out.append("~~")
        }

        return out
    }

    private static func openingFence<S: StringProtocol>(_ trimmedLine: S) -> (marker: Character, length: Int)? {
        guard let marker = trimmedLine.first, marker == "`" || marker == "~" else { return nil }
        let length = trimmedLine.prefix(while: { $0 == marker }).count
        guard length >= 3 else { return nil }
        // Backtick info strings cannot contain backticks in CommonMark.
        if marker == "`", trimmedLine.dropFirst(length).contains("`") { return nil }
        return (marker, length)
    }

    private static func isClosingFence<S: StringProtocol>(_ trimmedLine: S, marker: Character, minLength: Int) -> Bool {
        guard trimmedLine.first == marker else { return false }
        let length = trimmedLine.prefix(while: { $0 == marker }).count
        guard length >= minLength else { return false }
        return trimmedLine.dropFirst(length).allSatisfy(\.isWhitespace)
    }

    private static func startsIndentedContinuation(_ source: String, at index: String.Index) -> Bool {
        let ch = source[index]
        return ch == " " || ch == "\t"
    }

    private static func countUnescaped(in line: String, char target: Character) -> Int {
        var count = 0
        var escaped = false
        for ch in line {
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if ch == target {
                count += 1
            }
        }
        return count
    }

    private static func stripInlineCode(_ line: String) -> String {
        var out = ""
        var inCode = false
        var escaped = false
        for ch in line {
            if escaped {
                escaped = false
                if !inCode { out.append(ch) }
                continue
            }
            if ch == "\\" && !inCode {
                escaped = true
                continue
            }
            if ch == "`" {
                inCode.toggle()
                continue
            }
            if !inCode {
                out.append(ch)
            }
        }
        return out
    }

    private static func hasUnclosedDoubleDelimiter(_ delim: String, in text: String) -> Bool {
        var count = 0
        var lastRange: Range<String.Index>?
        var searchStart = text.startIndex
        while let range = text.range(of: delim, range: searchStart..<text.endIndex) {
            count += 1
            lastRange = range
            searchStart = range.upperBound
        }
        guard count % 2 == 1, let open = lastRange else { return false }
        let trailing = text[open.upperBound...]
        return !trailing.trimmingCharacters(in: .whitespaces).isEmpty
    }
}
