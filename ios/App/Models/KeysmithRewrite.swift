import Foundation

/// One Keysmith rewrite span in a user message text block.
/// `start` and `end` are UTF-16 code-unit offsets pointing into the ORIGINAL text
/// (matching Rust `keysmith::rewrite::RewriteSpan` and Web `KsMessageSpans`).
struct KsRewriteSpan: Decodable, Equatable, Hashable, Identifiable {
    let start: Int
    let end: Int
    let replacement: String
    let original: String?

    var id: String { "\(start)-\(end)-\(replacement)" }

    private enum CodingKeys: String, CodingKey {
        case start, end, replacement, original
    }

    init(start: Int, end: Int, replacement: String, original: String? = nil) {
        self.start = start
        self.end = end
        self.replacement = replacement
        self.original = original
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = try c.decodeIfPresent(Int.self, forKey: .start) ?? 0
        end = try c.decodeIfPresent(Int.self, forKey: .end) ?? 0
        replacement = try c.decodeIfPresent(String.self, forKey: .replacement) ?? ""
        original = try c.decodeIfPresent(String.self, forKey: .original)
    }
}

/// Flattened trigger -> replacement rule matching Web `PreviewRule`.
struct KsPreviewRule: Equatable, Hashable {
    let from: String
    let to: String
}

/// One matched occurrence in the composer text with exact UTF-16 offsets.
struct KsRewriteHit: Identifiable, Equatable, Hashable {
    let from: String
    let to: String
    let start: Int
    let end: Int

    var id: String { "\(start)-\(from)" }

    var asSpan: KsRewriteSpan {
        KsRewriteSpan(start: start, end: end, replacement: to, original: from)
    }
}

/// Deduplicated candidate entry shown in the composer preview bar (one per trigger `from`).
struct KsRewriteCandidate: Identifiable, Equatable {
    let from: String
    let to: String
    let count: Int
    let firstHit: KsRewriteHit

    var id: String { from }
}

/// Pure Keysmith rewrite preview & protocol alignment engine.
/// Mirrors Web `src/components/chat/composer/rewrite-preview.ts` and Rust `keysmith/rewrite.rs`.
enum KeysmithRewriteEngine {
    /// Merges enabled local rule variants first (taking precedence on duplicate `from`),
    /// then fills remaining triggers from official rules.
    static func buildPreviewRules(from response: KsRulesResponse) -> [KsPreviewRule] {
        var seen = Set<String>()
        var rules: [KsPreviewRule] = []
        for entry in response.entries where entry.enabled {
            let to = entry.effectiveTarget
            for from in entry.variants {
                guard !from.isEmpty, seen.insert(from).inserted else { continue }
                rules.append(KsPreviewRule(from: from, to: to))
            }
        }
        for official in response.official {
            guard !official.from.isEmpty, seen.insert(official.from).inserted else { continue }
            rules.append(KsPreviewRule(from: official.from, to: official.to))
        }
        return rules
    }

    /// Scans `text` left-to-right (case-sensitive, longest UTF-8 byte length first, non-overlapping)
    /// and returns hits with UTF-16 offsets matching Rust `rewrite_text_with_spans` and JS `findRewriteHits`.
    /// Exempts slash commands (`/`) and `codeg://` internal routing frames.
    static func findRewriteHits(in text: String, rules: [KsPreviewRule]) -> [KsRewriteHit] {
        guard !text.isEmpty, !rules.isEmpty else { return [] }
        let trimmedLeading = text.drop(while: \.isWhitespace)
        if trimmedLeading.hasPrefix("/") || trimmedLeading.hasPrefix("codeg://") {
            return []
        }

        let ordered = rules
            .filter { !$0.from.isEmpty }
            .sorted { $0.from.utf8.count > $1.from.utf8.count }
        guard !ordered.isEmpty else { return [] }
        let byInitial = Dictionary(grouping: ordered) { $0.from.unicodeScalars.first! }

        var hits: [KsRewriteHit] = []
        var idx = text.startIndex
        var consumedUTF16 = 0

        while idx < text.endIndex {
            let scalar = text.unicodeScalars[idx]
            // Compare the same bytes we advance over; Swift String prefixes also match canonical equivalents.
            if let matched = byInitial[scalar]?.first(where: { text.utf8[idx...].starts(with: $0.from.utf8) }) {
                let fromUTF16 = matched.from.utf16.count
                hits.append(KsRewriteHit(
                    from: matched.from,
                    to: matched.to,
                    start: consumedUTF16,
                    end: consumedUTF16 + fromUTF16
                ))
                idx = text.utf8.index(idx, offsetBy: matched.from.utf8.count)
                consumedUTF16 += fromUTF16
            } else {
                consumedUTF16 += scalar.utf16.count
                idx = text.unicodeScalars.index(after: idx)
            }
        }
        return hits
    }

    /// Groups multiple occurrences of the same trigger `from` in first-appearance order for the candidate bar.
    static func candidates(from hits: [KsRewriteHit]) -> [KsRewriteCandidate] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        var firstByFrom: [String: KsRewriteHit] = [:]
        for hit in hits {
            if firstByFrom[hit.from] == nil {
                order.append(hit.from)
                firstByFrom[hit.from] = hit
            }
            counts[hit.from, default: 0] += 1
        }
        return order.compactMap { from in
            guard let first = firstByFrom[from] else { return nil }
            return KsRewriteCandidate(
                from: from,
                to: first.to,
                count: counts[from] ?? 1,
                firstHit: first
            )
        }
    }

    /// Synchronizes selection on text edits: new hits default to UNSELECTED (keep original);
    /// only triggers previously selected by the user that remain present stay selected.
    static func syncSelection(current: Set<String>, hits: [KsRewriteHit]) -> Set<String> {
        let present = Set(hits.map(\.from))
        return current.intersection(present)
    }

    /// Computes the `skipped` list sent to `ks_preview_select(connectionId, skipped)`:
    /// every rule trigger NOT explicitly selected by the user.
    static func skippedTerms(allRules: [KsPreviewRule], selected: Set<String>) -> [String] {
        allRules.map(\.from).filter { !selected.contains($0) }
    }

    /// Returns UTF-16 spans for all occurrences whose trigger is currently selected.
    static func selectedSpans(from hits: [KsRewriteHit], selected: Set<String>) -> [KsRewriteSpan] {
        guard !selected.isEmpty else { return [] }
        return hits
            .filter { selected.contains($0.from) }
            .map(\.asSpan)
    }

    /// Computes the 2D `keysmith_spans` array (`[[KsRewriteSpan]]`) for the sent user text
    /// (mirrors Web `message-input.tsx:2157-2162` so optimistic bubbles match server history).
    static func spansForSentText(
        _ sentText: String,
        rules: [KsPreviewRule],
        selected: Set<String>
    ) -> [[KsRewriteSpan]]? {
        guard !selected.isEmpty else { return nil }
        let spans = selectedSpans(from: findRewriteHits(in: sentText, rules: rules), selected: selected)
        return spans.isEmpty ? nil : [spans]
    }

    /// Splits `text` by valid non-overlapping UTF-16 `spans` into alternating plain / underlined pieces.
    enum TextSlice: Equatable {
        case plain(String)
        case rewrite(text: String, span: KsRewriteSpan, index: Int)
    }

    static func slice(_ text: String, spans: [KsRewriteSpan]) -> [TextSlice] {
        guard !text.isEmpty, !spans.isEmpty else {
            return text.isEmpty ? [] : [.plain(text)]
        }
        let ns = text as NSString
        let totalLen = ns.length
        let ordered = spans.enumerated().sorted { lhs, rhs in
            if lhs.element.start != rhs.element.start { return lhs.element.start < rhs.element.start }
            return lhs.element.end < rhs.element.end
        }

        var slices: [TextSlice] = []
        var cursor = 0
        for (originalIndex, span) in ordered {
            guard span.start >= cursor, span.end <= totalLen, span.start < span.end else {
                continue
            }
            if span.start > cursor {
                let prefix = ns.substring(with: NSRange(location: cursor, length: span.start - cursor))
                if !prefix.isEmpty { slices.append(.plain(prefix)) }
            }
            let matched = ns.substring(with: NSRange(location: span.start, length: span.end - span.start))
            slices.append(.rewrite(text: matched, span: span, index: originalIndex))
            cursor = span.end
        }
        if cursor < totalLen {
            let tail = ns.substring(with: NSRange(location: cursor, length: totalLen - cursor))
            if !tail.isEmpty { slices.append(.plain(tail)) }
        }
        return slices
    }
}
