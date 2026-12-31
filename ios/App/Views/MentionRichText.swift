import SwiftUI
import UIKit

enum MentionTokenKind: Equatable, Hashable {
    case file(uri: String)
    case agent(agentType: String)
    case bot(uid: String)
    case session(id: String)
    case commit(hash: String)
    case invocation(prefix: String, slug: String)
}

private enum KnownInvocationsEnvironmentKey: EnvironmentKey {
    static let defaultValue: Set<String> = []
}

extension EnvironmentValues {
    var knownInvocations: Set<String> {
        get { self[KnownInvocationsEnvironmentKey.self] }
        set { self[KnownInvocationsEnvironmentKey.self] = newValue }
    }
}

struct ActiveSlashMatch: Equatable {
    let trigger: Character
    let query: String
    let utf16Range: NSRange
}

struct MentionToken: Equatable, Hashable {
    let kind: MentionTokenKind
    let displayLabel: String
    let rawMarkdown: String
    let uri: String
}

enum MentionSegment: Equatable {
    case text(String)
    case mention(MentionToken)

    var rawText: String {
        switch self {
        case .text(let value): return value
        case .mention(let token): return token.rawMarkdown
        }
    }
}

struct ActiveMentionMatch: Equatable {
    let query: String
    let utf16Range: NSRange
}

/// Lossless parser for inline Codeg reference mentions (`agent`, `bot`/`assistant`, `file`, `session`, `commit`)
/// and bare `/command` · `$skill` invocation tokens matching Web `user-message-segments.ts`.
enum MentionParser {
    private static let invocationRegex: NSRegularExpression = {
        try! NSRegularExpression(
            pattern: "(^|\\s)([/$][A-Za-z][A-Za-z0-9_-]*(?::[A-Za-z0-9_-]+)*)(?![/\\w-])",
            options: []
        )
    }()

    static func containsCandidate(_ raw: String, knownInvocations: Set<String> = []) -> Bool {
        if raw.contains("](") { return true }
        if !knownInvocations.isEmpty && (raw.contains("/") || raw.contains("$")) { return true }
        return false
    }

    static func parse(
        _ raw: String,
        knownInvocations: Set<String> = [],
        requireTrailingBoundaryForInvocations: Bool = false
    ) -> [MentionSegment] {
        guard !raw.isEmpty else { return [] }
        guard containsCandidate(raw, knownInvocations: knownInvocations) else { return [.text(raw)] }

        var linkSegments: [MentionSegment] = []
        if raw.contains("](") {
            var plainStart = raw.startIndex
            var cursor = raw.startIndex

            while cursor < raw.endIndex {
                guard raw[cursor] == "[" else {
                    cursor = raw.index(after: cursor)
                    continue
                }

                // Skip markdown image syntax `![alt](uri)`.
                if cursor > raw.startIndex, raw[raw.index(before: cursor)] == "!" {
                    cursor = raw.index(after: cursor)
                    continue
                }

                guard let match = matchLink(in: raw, openBracket: cursor) else {
                    cursor = raw.index(after: cursor)
                    continue
                }

                if let token = classify(label: match.label, uri: match.uri, rawMarkdown: match.raw) {
                    if plainStart < cursor {
                        linkSegments.append(.text(String(raw[plainStart..<cursor])))
                    }
                    linkSegments.append(.mention(token))
                    cursor = match.endIndex
                    plainStart = cursor
                } else {
                    cursor = raw.index(after: cursor)
                }
            }

            if plainStart < raw.endIndex {
                linkSegments.append(.text(String(raw[plainStart..<raw.endIndex])))
            }
        } else {
            linkSegments = [.text(raw)]
        }

        guard !knownInvocations.isEmpty else { return linkSegments }

        var output: [MentionSegment] = []
        for segment in linkSegments {
            switch segment {
            case .mention:
                output.append(segment)
            case .text(let plain):
                splitInvocationTokens(
                    in: plain,
                    knownInvocations: knownInvocations,
                    requireTrailingBoundary: requireTrailingBoundaryForInvocations,
                    into: &output
                )
            }
        }
        return output
    }

    private static func splitInvocationTokens(
        in plain: String,
        knownInvocations: Set<String>,
        requireTrailingBoundary: Bool,
        into out: inout [MentionSegment]
    ) {
        guard plain.contains("/") || plain.contains("$") else {
            out.append(.text(plain))
            return
        }
        let ns = plain as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let matches = invocationRegex.matches(in: plain, options: [], range: fullRange)
        guard !matches.isEmpty else {
            out.append(.text(plain))
            return
        }

        var lastUTF16 = 0
        for match in matches {
            let tokenRange = match.range(at: 2)
            guard tokenRange.location != NSNotFound, tokenRange.length > 1 else { continue }
            let tokenText = ns.substring(with: tokenRange)
            guard knownInvocations.contains(tokenText) else { continue }
            let tokenEnd = tokenRange.location + tokenRange.length
            if requireTrailingBoundary {
                // In the live editor, wait for trailing whitespace so typing `/goa` or editing `/goal`
                // never prematurely locks into an atomic chip before the user finishes typing.
                guard tokenEnd < ns.length else { continue }
                let nextUnit = ns.character(at: tokenEnd)
                guard let scalar = UnicodeScalar(nextUnit), CharacterSet.whitespacesAndNewlines.contains(scalar) else {
                    continue
                }
            }
            if tokenRange.location > lastUTF16 {
                out.append(.text(ns.substring(with: NSRange(location: lastUTF16, length: tokenRange.location - lastUTF16))))
            }
            let prefix = String(tokenText.prefix(1))
            let slug = String(tokenText.dropFirst())
            let encoded = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
            let token = MentionToken(
                kind: .invocation(prefix: prefix, slug: slug),
                displayLabel: slug,
                rawMarkdown: tokenText,
                uri: "codeg://skill/\(encoded)"
            )
            out.append(.mention(token))
            lastUTF16 = tokenEnd
        }

        if lastUTF16 < ns.length {
            out.append(.text(ns.substring(with: NSRange(location: lastUTF16, length: ns.length - lastUTF16))))
        }
    }

    /// Detects an active `/query` (or `$query` for Codex skills) inside plain text at `cursorUTF16`.
    static func activeSlash(
        in raw: String,
        cursorUTF16: Int?,
        allowDollarTrigger: Bool = false,
        knownInvocations: Set<String> = []
    ) -> ActiveSlashMatch? {
        let totalUTF16 = raw.utf16.count
        let clampedCursor = min(max(0, cursorUTF16 ?? totalUTF16), totalUTF16)
        let segments = parse(raw, knownInvocations: knownInvocations, requireTrailingBoundaryForInvocations: true)
        var segStart = 0

        for segment in segments {
            let segLen = segment.rawText.utf16.count
            let segEnd = segStart + segLen
            defer { segStart = segEnd }

            guard case .text(let plain) = segment else { continue }
            guard clampedCursor >= segStart && clampedCursor <= segEnd else { continue }

            let localCursor = clampedCursor - segStart
            guard localCursor > 0 else { return nil }
            guard let prefixEnd = plain.utf16.index(plain.utf16.startIndex, offsetBy: localCursor, limitedBy: plain.utf16.endIndex),
                  let scalarEnd = prefixEnd.samePosition(in: plain) else {
                return nil
            }
            let prefix = plain[..<scalarEnd]
            let triggerIdx = prefix.lastIndex { ch in
                ch == "/" || (allowDollarTrigger && ch == "$")
            }
            guard let triggerIdx else { return nil }

            if triggerIdx > prefix.startIndex {
                let prev = prefix[prefix.index(before: triggerIdx)]
                if !prev.isWhitespace && prev != "\n" { return nil }
            }

            let after = String(prefix[prefix.index(after: triggerIdx)...])
            if after.contains(" ") || after.contains("\n") || after.contains("\t") || after.contains("/") {
                return nil
            }

            let triggerUTF16 = plain.utf16.distance(from: plain.utf16.startIndex, to: triggerIdx.samePosition(in: plain.utf16) ?? plain.utf16.startIndex)
            let globalLocation = segStart + triggerUTF16
            let length = clampedCursor - globalLocation
            return ActiveSlashMatch(
                trigger: prefix[triggerIdx],
                query: after,
                utf16Range: NSRange(location: globalLocation, length: length)
            )
        }
        return nil
    }

    static func replacingActiveSlash(
        in raw: String,
        cursorUTF16: Int?,
        allowDollarTrigger: Bool = false,
        knownInvocations: Set<String> = [],
        with insertion: String
    ) -> (text: String, cursorUTF16: Int) {
        let nsRaw = raw as NSString
        let insLen = (insertion as NSString).length
        if let match = activeSlash(
            in: raw,
            cursorUTF16: cursorUTF16,
            allowDollarTrigger: allowDollarTrigger,
            knownInvocations: knownInvocations
        ) {
            let updated = nsRaw.replacingCharacters(in: match.utf16Range, with: insertion)
            return (updated, match.utf16Range.location + insLen)
        }
        let clamped = min(max(0, cursorUTF16 ?? nsRaw.length), nsRaw.length)
        let updated = nsRaw.replacingCharacters(in: NSRange(location: clamped, length: 0), with: insertion)
        return (updated, clamped + insLen)
    }

    /// Detects an active `@query` inside plain text at `cursorUTF16`, ignoring `@` embedded inside existing mentions.
    static func activeMention(in raw: String, cursorUTF16: Int?) -> ActiveMentionMatch? {
        let totalUTF16 = raw.utf16.count
        let clampedCursor = min(max(0, cursorUTF16 ?? totalUTF16), totalUTF16)
        let segments = parse(raw)
        var segStart = 0

        for segment in segments {
            let segLen = segment.rawText.utf16.count
            let segEnd = segStart + segLen
            defer { segStart = segEnd }

            guard case .text(let plain) = segment else { continue }
            guard clampedCursor >= segStart && clampedCursor <= segEnd else { continue }

            let localCursor = clampedCursor - segStart
            guard localCursor > 0 else { return nil }
            guard let prefixEnd = plain.utf16.index(plain.utf16.startIndex, offsetBy: localCursor, limitedBy: plain.utf16.endIndex),
                  let scalarEnd = prefixEnd.samePosition(in: plain) else {
                return nil
            }
            let prefix = plain[..<scalarEnd]
            guard let atIdx = prefix.lastIndex(of: "@") else { return nil }

            if atIdx > prefix.startIndex {
                let prev = prefix[prefix.index(before: atIdx)]
                if !prev.isWhitespace && prev != "\n" { return nil }
            }

            let after = String(prefix[prefix.index(after: atIdx)...])
            if after.contains(" ") || after.contains("\n") || after.contains("\t") {
                return nil
            }

            let atUTF16 = plain.utf16.distance(from: plain.utf16.startIndex, to: atIdx.samePosition(in: plain.utf16) ?? plain.utf16.startIndex)
            let globalLocation = segStart + atUTF16
            let length = clampedCursor - globalLocation
            return ActiveMentionMatch(query: after, utf16Range: NSRange(location: globalLocation, length: length))
        }
        return nil
    }

    /// Replaces the active `@query` at `cursorUTF16` (or inserts at cursor if none), returning updated raw text and new cursor.
    static func replacingActiveMention(
        in raw: String,
        cursorUTF16: Int?,
        with insertion: String
    ) -> (text: String, cursorUTF16: Int) {
        let nsRaw = raw as NSString
        let insLen = (insertion as NSString).length
        if let match = activeMention(in: raw, cursorUTF16: cursorUTF16) {
            let updated = nsRaw.replacingCharacters(in: match.utf16Range, with: insertion)
            return (updated, match.utf16Range.location + insLen)
        }
        let clamped = min(max(0, cursorUTF16 ?? nsRaw.length), nsRaw.length)
        let updated = nsRaw.replacingCharacters(in: NSRange(location: clamped, length: 0), with: insertion)
        return (updated, clamped + insLen)
    }

    static func classify(label: String, uri: String, rawMarkdown: String) -> MentionToken? {
        let lower = uri.lowercased()

        if lower.hasPrefix("file:") {
            let display = label.isEmpty ? fileBaseName(uri) : label
            guard !display.isEmpty else { return nil }
            return MentionToken(kind: .file(uri: uri), displayLabel: display, rawMarkdown: rawMarkdown, uri: uri)
        }

        if lower.hasPrefix("codeg://agent/") {
            let slug = String(uri.dropFirst("codeg://agent/".count))
            guard !slug.isEmpty else { return nil }
            let stripped = label.hasPrefix("@") ? String(label.dropFirst()) : label
            let display = stripped.isEmpty ? slug : stripped
            return MentionToken(kind: .agent(agentType: slug), displayLabel: display, rawMarkdown: rawMarkdown, uri: uri)
        }

        if lower.hasPrefix("codeg://bot/") {
            let uid = String(uri.dropFirst("codeg://bot/".count))
            guard !uid.isEmpty else { return nil }
            let stripped = label.hasPrefix("@") ? String(label.dropFirst()) : label
            let display = stripped.isEmpty ? uid : stripped
            return MentionToken(kind: .bot(uid: uid), displayLabel: display, rawMarkdown: rawMarkdown, uri: uri)
        }

        if lower.hasPrefix("codeg://assistant/") {
            let id = String(uri.dropFirst("codeg://assistant/".count))
            guard !id.isEmpty else { return nil }
            let stripped = label.hasPrefix("@") ? String(label.dropFirst()) : label
            let display = stripped.isEmpty ? "#\(id)" : stripped
            return MentionToken(kind: .bot(uid: id), displayLabel: display, rawMarkdown: rawMarkdown, uri: uri)
        }

        if lower.hasPrefix("codeg://session/") {
            let id = String(uri.dropFirst("codeg://session/".count))
            guard !id.isEmpty else { return nil }
            let display = label.isEmpty ? "#\(id)" : label
            return MentionToken(kind: .session(id: id), displayLabel: display, rawMarkdown: rawMarkdown, uri: uri)
        }

        if lower.hasPrefix("codeg://commit/") {
            let tail = String(uri.dropFirst("codeg://commit/".count))
            guard !tail.isEmpty else { return nil }
            let hash = tail.split(separator: "@").last.map(String.init) ?? tail
            let display = label.isEmpty ? String(hash.prefix(7)) : label
            return MentionToken(kind: .commit(hash: hash), displayLabel: display, rawMarkdown: rawMarkdown, uri: uri)
        }

        if lower.hasPrefix("codeg://skill/") {
            let tail = String(uri.dropFirst("codeg://skill/".count))
            let decoded = tail.removingPercentEncoding ?? tail
            guard !decoded.isEmpty else { return nil }
            let prefix: String
            let strippedLabel: String
            if label.hasPrefix("$") {
                prefix = "$"
                strippedLabel = String(label.dropFirst())
            } else if label.hasPrefix("/") {
                prefix = "/"
                strippedLabel = String(label.dropFirst())
            } else {
                prefix = "/"
                strippedLabel = label
            }
            let display = strippedLabel.isEmpty ? decoded : strippedLabel
            return MentionToken(
                kind: .invocation(prefix: prefix, slug: decoded),
                displayLabel: display,
                rawMarkdown: rawMarkdown,
                uri: uri
            )
        }

        return nil
    }

    private struct LinkMatch {
        let label: String
        let uri: String
        let raw: String
        let endIndex: String.Index
    }

    private static func matchLink(in text: String, openBracket: String.Index) -> LinkMatch? {
        var idx = text.index(after: openBracket)
        var closeBracket: String.Index?
        var label = ""

        while idx < text.endIndex {
            let ch = text[idx]
            if ch == "\\" {
                let next = text.index(after: idx)
                if next < text.endIndex, text[next].isASCII, text[next].isPunctuation || text[next].isSymbol {
                    label.append(text[next])
                    idx = text.index(after: next)
                    continue
                }
            }
            if ch == "\n" || ch == "\r" || ch == "[" {
                return nil
            }
            if ch == "]" {
                closeBracket = idx
                break
            }
            label.append(ch)
            idx = text.index(after: idx)
        }

        guard let closeBracket else { return nil }
        let afterClose = text.index(after: closeBracket)
        guard afterClose < text.endIndex, text[afterClose] == "(" else { return nil }

        let uriStart = text.index(after: afterClose)
        // Desktop surrounds paths containing spaces or parentheses with angle brackets.
        if uriStart < text.endIndex, text[uriStart] == "<" {
            var pos = text.index(after: uriStart)
            var uri = ""
            while pos < text.endIndex, !text[pos].isNewline {
                let ch = text[pos]
                pos = text.index(after: pos)
                if ch == ">" {
                    guard pos < text.endIndex, text[pos] == ")" else { return nil }
                    let end = text.index(after: pos)
                    return LinkMatch(label: label, uri: uri, raw: String(text[openBracket..<end]), endIndex: end)
                }
                if ch == "\\", pos < text.endIndex, "\\<>".contains(text[pos]) {
                    uri.append(text[pos])
                    pos = text.index(after: pos)
                } else {
                    uri.append(ch)
                }
            }
            return nil
        }
        var scan = uriStart
        var depth = 0
        var closeParen: String.Index?

        while scan < text.endIndex {
            let ch = text[scan]
            if ch == "\n" || ch == "\r" || ch.isWhitespace {
                return nil
            }
            if ch == "(" {
                depth += 1
            } else if ch == ")" {
                if depth == 0 {
                    closeParen = scan
                    break
                }
                depth -= 1
            }
            scan = text.index(after: scan)
        }

        guard let closeParen, uriStart < closeParen else { return nil }
        let uri = String(text[uriStart..<closeParen])
        let endIndex = text.index(after: closeParen)
        let raw = String(text[openBracket..<endIndex])
        return LinkMatch(label: label, uri: uri, raw: raw, endIndex: endIndex)
    }

    private static func fileBaseName(_ uri: String) -> String {
        var path = uri
        if let range = path.range(of: "://") {
            path = String(path[range.upperBound...])
        } else if path.lowercased().hasPrefix("file:") {
            path = String(path.dropFirst(5))
        }
        let last = path.split(separator: "/").last.map(String.init) ?? ""
        return last.removingPercentEncoding ?? last
    }
}

/// Visual tokens matching Desktop's `ReferenceBadge` (light `-700`, dark `-400`).
enum MentionStyle {
    static func uiColor(for kind: MentionTokenKind, isDark: Bool) -> UIColor {
        switch kind {
        case .file:
            return isDark ? UIColor(red: 0x60 / 255.0, green: 0xA5 / 255.0, blue: 0xFA / 255.0, alpha: 1)
                          : UIColor(red: 0x1D / 255.0, green: 0x4E / 255.0, blue: 0xD8 / 255.0, alpha: 1)
        case .agent:
            return isDark ? UIColor(red: 0xA7 / 255.0, green: 0x8B / 255.0, blue: 0xFA / 255.0, alpha: 1)
                          : UIColor(red: 0x6D / 255.0, green: 0x28 / 255.0, blue: 0xD9 / 255.0, alpha: 1)
        case .bot:
            return isDark ? UIColor(red: 0x2D / 255.0, green: 0xD4 / 255.0, blue: 0xBF / 255.0, alpha: 1)
                          : UIColor(red: 0x0F / 255.0, green: 0x76 / 255.0, blue: 0x6E / 255.0, alpha: 1)
        case .session:
            return isDark ? UIColor(red: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0, alpha: 1)
                          : UIColor(red: 0x04 / 255.0, green: 0x78 / 255.0, blue: 0x57 / 255.0, alpha: 1)
        case .commit:
            return isDark ? UIColor(red: 0xFB / 255.0, green: 0xBF / 255.0, blue: 0x24 / 255.0, alpha: 1)
                          : UIColor(red: 0xB4 / 255.0, green: 0x53 / 255.0, blue: 0x09 / 255.0, alpha: 1)
        case .invocation:
            // Desktop `ReferenceBadge` skill/command token: `text-rose-700 dark:text-rose-400`.
            return isDark ? UIColor(red: 0xFB / 255.0, green: 0x71 / 255.0, blue: 0x85 / 255.0, alpha: 1)
                          : UIColor(red: 0xBE / 255.0, green: 0x12 / 255.0, blue: 0x3C / 255.0, alpha: 1)
        }
    }

    static func swiftUIColor(for kind: MentionTokenKind, isDark: Bool) -> Color {
        switch kind {
        case .file:       return Color(hex: isDark ? 0x60A5FA : 0x1D4ED8)
        case .agent:      return Color(hex: isDark ? 0xA78BFA : 0x6D28D9)
        case .bot:        return Color(hex: isDark ? 0x2DD4BF : 0x0F766E)
        case .session:    return Color(hex: isDark ? 0x34D399 : 0x047857)
        case .commit:     return Color(hex: isDark ? 0xFBBF24 : 0xB45309)
        case .invocation: return Color(hex: isDark ? 0xFB7185 : 0xBE123C)
        }
    }

    static func agentAssetName(for agentType: String) -> String? {
        DesktopAgentIcon.type(for: agentType).map { "agent-\($0)" }
    }
}

enum MentionIconRenderer {
    static func iconImage(
        for token: MentionToken,
        iconSize: CGFloat,
        textColor: UIColor,
        isDark: Bool
    ) -> UIImage? {
        let tint = MentionStyle.uiColor(for: token.kind, isDark: isDark)
        let config = UIImage.SymbolConfiguration(pointSize: iconSize * 0.9, weight: .medium)

        switch token.kind {
        case .agent(let agentType):
            if let assetName = MentionStyle.agentAssetName(for: agentType),
               let asset = UIImage(named: assetName) {
                if asset.renderingMode == .alwaysTemplate {
                    return asset.withTintColor(textColor, renderingMode: .alwaysOriginal)
                }
                return asset.withRenderingMode(.alwaysOriginal)
            }
            return UIImage(systemName: "sparkles", withConfiguration: config)?
                .withTintColor(tint, renderingMode: .alwaysOriginal)
        case .file:
            return UIImage(systemName: "doc.text", withConfiguration: config)?
                .withTintColor(tint, renderingMode: .alwaysOriginal)
        case .bot:
            return UIImage(systemName: "person.crop.circle", withConfiguration: config)?
                .withTintColor(tint, renderingMode: .alwaysOriginal)
        case .session:
            return UIImage(systemName: "bubble.left.and.bubble.right", withConfiguration: config)?
                .withTintColor(tint, renderingMode: .alwaysOriginal)
        case .commit:
            return UIImage(systemName: "clock.arrow.circlepath", withConfiguration: config)?
                .withTintColor(tint, renderingMode: .alwaysOriginal)
        case .invocation:
            return UIImage(systemName: "command", withConfiguration: config)?
                .withTintColor(tint, renderingMode: .alwaysOriginal)
        }
    }

    /// Renders a fixed-point-size icon with optional trailing gap so inline SwiftUI `Text(Image(...))` stays crisp and properly sized.
    static func inlineIcon(
        for token: MentionToken,
        iconSize: CGFloat,
        trailingGap: CGFloat,
        textColor: UIColor,
        isDark: Bool
    ) -> UIImage {
        let canvas = CGSize(width: ceil(iconSize + trailingGap), height: ceil(iconSize))
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let scale = UITraitCollection.current.displayScale
        format.scale = scale > 0 ? scale : 3.0
        let renderer = UIGraphicsImageRenderer(size: canvas, format: format)
        let img = renderer.image { _ in
            guard let source = iconImage(for: token, iconSize: iconSize, textColor: textColor, isDark: isDark) else { return }
            let drawRect = aspectFitRect(imageSize: source.size, in: CGRect(x: 0, y: 0, width: iconSize, height: iconSize))
            source.draw(in: drawRect)
        }
        return img.withRenderingMode(.alwaysOriginal)
    }

    static func aspectFitRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return bounds }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        return CGRect(
            x: bounds.minX + (bounds.width - width) / 2,
            y: bounds.minY + (bounds.height - height) / 2,
            width: width,
            height: height
        )
    }
}

/// Atomic inline mention attachment for `UITextView` that preserves the original markdown & URI on serialization/copy.
final class MentionTextAttachment: NSTextAttachment {
    let token: MentionToken

    init(
        token: MentionToken,
        font: UIFont,
        textColor: UIColor,
        isDark: Bool,
        maxWidth: CGFloat
    ) {
        self.token = token
        super.init(data: nil, ofType: nil)

        let labelFont = UIFont.systemFont(ofSize: font.pointSize, weight: .medium)
        let labelColor = MentionStyle.uiColor(for: token.kind, isDark: isDark)
        let iconSize = round(font.pointSize * 0.94)
        let iconGap: CGFloat = 4
        let leadingPad: CGFloat = 1
        let trailingPad: CGFloat = 2

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: labelFont,
            .foregroundColor: labelColor,
            .paragraphStyle: paragraph,
        ]

        let rawLabelSize = (token.displayLabel as NSString).size(withAttributes: labelAttrs)
        let effectiveMax = max(84, maxWidth)
        let maxLabelWidth = max(24, effectiveMax - leadingPad - iconSize - iconGap - trailingPad)
        let labelWidth = min(ceil(rawLabelSize.width), maxLabelWidth)
        let labelHeight = ceil(labelFont.lineHeight)
        let chipHeight = max(iconSize, labelHeight)
        let chipWidth = ceil(leadingPad + iconSize + iconGap + labelWidth + trailingPad)

        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let scale = UITraitCollection.current.displayScale
        format.scale = scale > 0 ? scale : 3.0
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: chipWidth, height: chipHeight), format: format)
        let rendered = renderer.image { _ in
            if let icon = MentionIconRenderer.iconImage(for: token, iconSize: iconSize, textColor: textColor, isDark: isDark) {
                let iconFrame = CGRect(
                    x: leadingPad,
                    y: (chipHeight - iconSize) / 2,
                    width: iconSize,
                    height: iconSize
                )
                icon.draw(in: MentionIconRenderer.aspectFitRect(imageSize: icon.size, in: iconFrame))
            }
            let textRect = CGRect(
                x: leadingPad + iconSize + iconGap,
                y: (chipHeight - labelHeight) / 2,
                width: labelWidth,
                height: labelHeight
            )
            (token.displayLabel as NSString).draw(
                with: textRect,
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: labelAttrs,
                context: nil
            )
        }

        self.image = rendered.withRenderingMode(.alwaysOriginal)
        let verticalOffset = round((font.capHeight - chipHeight) / 2)
        self.bounds = CGRect(x: 0, y: verticalOffset, width: chipWidth, height: chipHeight)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

extension NSAttributedString.Key {
    static let codegKeysmithSpan = NSAttributedString.Key("app.codeg.keysmithSpan")
}

/// Converts between raw markdown strings and `UITextView` attributed strings with `MentionTextAttachment`s.
enum MentionAttributedCodec {
    static let objectReplacementScalar = "\u{FFFC}"

    static func buildAttributedString(
        from raw: String,
        font: UIFont,
        textColor: UIColor,
        isDark: Bool,
        maxAttachmentWidth: CGFloat = 280,
        dimmedSuffixCount: Int = 0,
        highlightCharIndex: Int? = nil,
        tintColor: UIColor = .systemBlue,
        keysmithSpans: [KsRewriteSpan] = [],
        knownInvocations: Set<String> = [],
        requireTrailingBoundaryForInvocations: Bool = true
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
        ]
        guard !raw.isEmpty else { return result }

        let totalChars = raw.count
        let clampedDim = min(max(0, dimmedSuffixCount), totalChars)
        let committedCharEnd = max(0, totalChars - clampedDim)
        var runningCharOffset = 0
        var runningUTF16Offset = 0
        let dashStyle = NSUnderlineStyle([.single, .patternDash]).rawValue
        let underlineColor = textColor.withAlphaComponent(isDark ? 0.85 : 0.78)

        for segment in MentionParser.parse(
            raw,
            knownInvocations: knownInvocations,
            requireTrailingBoundaryForInvocations: requireTrailingBoundaryForInvocations
        ) {
            switch segment {
            case .mention(let token):
                let attachment = MentionTextAttachment(
                    token: token,
                    font: font,
                    textColor: textColor,
                    isDark: isDark,
                    maxWidth: maxAttachmentWidth
                )
                let piece = NSMutableAttributedString(attachment: attachment)
                piece.addAttribute(.font, value: font, range: NSRange(location: 0, length: piece.length))
                result.append(piece)
                runningCharOffset += token.rawMarkdown.count
                runningUTF16Offset += token.rawMarkdown.utf16.count

            case .text(let plain):
                let segCount = plain.count
                let segUTF16Len = plain.utf16.count
                let segUTF16Start = runningUTF16Offset
                let segUTF16End = segUTF16Start + segUTF16Len
                let piece = NSMutableAttributedString(string: plain, attributes: baseAttrs)
                if clampedDim > 0 {
                    let dimStart = max(0, committedCharEnd - runningCharOffset)
                    if dimStart < segCount {
                        let startIdx = plain.index(plain.startIndex, offsetBy: dimStart)
                        let dimRange = NSRange(startIdx..<plain.endIndex, in: plain)
                        if dimRange.location != NSNotFound && dimRange.length > 0 {
                            piece.addAttribute(.foregroundColor, value: textColor.withAlphaComponent(0.42), range: dimRange)
                        }
                    }
                }
                if let hi = highlightCharIndex {
                    let hiStart = max(0, (hi - 1) - runningCharOffset)
                    let hiEnd = min(segCount, (hi + 1) - runningCharOffset)
                    if hiStart < hiEnd {
                        let startIdx = plain.index(plain.startIndex, offsetBy: hiStart)
                        let endIdx = plain.index(plain.startIndex, offsetBy: hiEnd)
                        let hiRange = NSRange(startIdx..<endIdx, in: plain)
                        if hiRange.location != NSNotFound && hiRange.length > 0 {
                            piece.addAttribute(.foregroundColor, value: tintColor, range: hiRange)
                        }
                    }
                }
                if !keysmithSpans.isEmpty && segUTF16Len > 0 {
                    for span in keysmithSpans {
                        let overlapStart = max(segUTF16Start, span.start)
                        let overlapEnd = min(segUTF16End, span.end)
                        guard overlapEnd > overlapStart else { continue }
                        let localRange = NSRange(location: overlapStart - segUTF16Start, length: overlapEnd - overlapStart)
                        piece.addAttributes([
                            .underlineStyle: dashStyle,
                            .underlineColor: underlineColor,
                            .codegKeysmithSpan: span,
                        ], range: localRange)
                    }
                }
                result.append(piece)
                runningCharOffset += segCount
                runningUTF16Offset = segUTF16End
            }
        }
        return result
    }

    static func serialize(_ attributed: NSAttributedString) -> String {
        guard attributed.length > 0 else { return "" }
        let fullString = attributed.string as NSString
        var output = ""
        output.reserveCapacity(attributed.length)

        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length), options: []) { attrs, range, _ in
            if let mention = attrs[.attachment] as? MentionTextAttachment {
                for _ in 0..<range.length {
                    output.append(mention.token.rawMarkdown)
                }
            } else {
                let slice = fullString.substring(with: range)
                if slice.contains(objectReplacementScalar) {
                    output.append(slice.replacingOccurrences(of: objectReplacementScalar, with: ""))
                } else {
                    output.append(slice)
                }
            }
        }
        return output
    }

    static func displayOffset(
        forRawUTF16Offset rawOffset: Int,
        in raw: String,
        knownInvocations: Set<String> = [],
        requireTrailingBoundaryForInvocations: Bool = true
    ) -> Int {
        let clamped = max(0, rawOffset)
        var remaining = clamped
        var display = 0

        for segment in MentionParser.parse(
            raw,
            knownInvocations: knownInvocations,
            requireTrailingBoundaryForInvocations: requireTrailingBoundaryForInvocations
        ) {
            switch segment {
            case .text(let plain):
                let len = plain.utf16.count
                if remaining <= len {
                    return display + remaining
                }
                remaining -= len
                display += len
            case .mention(let token):
                let len = token.rawMarkdown.utf16.count
                if remaining == 0 {
                    return display
                }
                if remaining <= len {
                    return display + 1
                }
                remaining -= len
                display += 1
            }
        }
        return display
    }

    static func rawUTF16Offset(forDisplayOffset displayOffset: Int, in attributed: NSAttributedString) -> Int {
        let target = min(max(0, displayOffset), attributed.length)
        guard target > 0 else { return 0 }
        let prefix = attributed.attributedSubstring(from: NSRange(location: 0, length: target))
        return (serialize(prefix) as NSString).length
    }

    static func hasUnconvertedMention(
        in attributed: NSAttributedString,
        knownInvocations: Set<String> = [],
        requireTrailingBoundaryForInvocations: Bool = true
    ) -> Bool {
        guard attributed.length > 0 else { return false }
        let fullString = attributed.string as NSString
        var found = false
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length), options: []) { attrs, range, stop in
            if attrs[.attachment] is MentionTextAttachment { return }
            let slice = fullString.substring(with: range)
            if MentionParser.containsCandidate(slice, knownInvocations: knownInvocations),
               MentionParser.parse(
                slice,
                knownInvocations: knownInvocations,
                requireTrailingBoundaryForInvocations: requireTrailingBoundaryForInvocations
               ).contains(where: { if case .mention = $0 { return true }; return false }) {
                found = true
                stop.pointee = true
            }
        }
        return found
    }
}

/// SwiftUI inline rich text that styles agent/file/bot/session mentions, slash commands/skills,
/// and optional Keysmith dashed-underlined spans while preserving native wrapping, truncation, and per-span tap targets.
struct MentionInlineText: View {
    static let ksSpanURLScheme = "codeg-ks"

    @Environment(\.knownInvocations) private var envKnownInvocations
    let text: String
    var fontSize: CGFloat = 15.5
    var textColor: Color
    var isDark: Bool
    var rewriteSpans: [KsRewriteSpan] = []
    var knownInvocations: Set<String>? = nil
    /// 搜索跳转后的瞬态关键词高亮查询串。
    var highlightQuery: String? = nil

    private var effectiveKnownInvocations: Set<String> {
        knownInvocations ?? envKnownInvocations
    }

    var body: some View {
        if rewriteSpans.isEmpty {
            Self.renderMentionText(
                text,
                fontSize: fontSize,
                textColor: textColor,
                isDark: isDark,
                knownInvocations: effectiveKnownInvocations,
                highlightQuery: highlightQuery
            )
        } else {
            renderWithKeysmithSpans
        }
    }

    private var renderWithKeysmithSpans: Text {
        let slices = KeysmithRewriteEngine.slice(text, spans: rewriteSpans)
        guard !slices.isEmpty else {
            return SearchTermHighlighter.plainText(text, query: highlightQuery, textColor: textColor)
        }
        let highlightTerms = SearchTermHighlighter.terms(from: highlightQuery)
        return slices.reduce(Text("")) { partial, slice in
            switch slice {
            case .plain(let plain):
                return partial + Self.renderMentionText(
                    plain,
                    fontSize: fontSize,
                    textColor: textColor,
                    isDark: isDark,
                    knownInvocations: effectiveKnownInvocations,
                    highlightQuery: highlightQuery
                )
            case .rewrite(let matched, _, let index):
                var attr = AttributedString(matched)
                attr.swiftUI.foregroundColor = textColor
                attr.swiftUI.underlineStyle = Text.LineStyle(pattern: .dash, color: textColor.opacity(0.85))
                attr.link = URL(string: "\(Self.ksSpanURLScheme)://span/\(index)")
                if !highlightTerms.isEmpty {
                    SearchTermHighlighter.highlight(&attr, terms: highlightTerms, foregroundColor: textColor)
                }
                return partial + Text(attr)
            }
        }
    }

    static func parseKeysmithSpanIndex(from url: URL) -> Int? {
        guard url.scheme?.lowercased() == ksSpanURLScheme,
              url.host?.lowercased() == "span" else {
            return nil
        }
        let raw = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return Int(raw)
    }

    static func renderMentionText(
        _ raw: String,
        fontSize: CGFloat,
        textColor: Color,
        isDark: Bool,
        knownInvocations: Set<String> = [],
        highlightQuery: String? = nil
    ) -> Text {
        guard MentionParser.containsCandidate(raw, knownInvocations: knownInvocations) else {
            return SearchTermHighlighter.plainText(raw, query: highlightQuery, textColor: textColor)
        }
        let segments = MentionParser.parse(
            raw,
            knownInvocations: knownInvocations,
            requireTrailingBoundaryForInvocations: false
        )
        guard segments.contains(where: { if case .mention = $0 { return true }; return false }) else {
            return SearchTermHighlighter.plainText(raw, query: highlightQuery, textColor: textColor)
        }

        let iconSize = round(fontSize * 0.92)
        let baselineOffset = -round(fontSize * 0.14)
        let uiTextColor = UIColor(textColor)

        return segments.reduce(Text("")) { partial, segment in
            switch segment {
            case .text(let plain):
                return partial + SearchTermHighlighter.plainText(plain, query: highlightQuery, textColor: textColor)
            case .mention(let token):
                let icon = MentionIconRenderer.inlineIcon(
                    for: token,
                    iconSize: iconSize,
                    trailingGap: 3.5,
                    textColor: uiTextColor,
                    isDark: isDark
                )
                let iconText = Text(Image(uiImage: icon)).baselineOffset(baselineOffset)
                let labelText = Text(token.displayLabel)
                    .fontWeight(.medium)
                    .foregroundColor(MentionStyle.swiftUIColor(for: token.kind, isDark: isDark))
                return partial + iconText + Text("\u{2060}") + labelText
            }
        }
    }
}

/// Popover content displaying the exact Keysmith replacement text for an underlined trigger span.
struct KeysmithSpanPopoverView: View {
    @Environment(\.codegPalette) private var palette
    let span: KsRewriteSpan
    var triggerText: String? = nil
    var onCancelReplacement: (() -> Void)? = nil
    @State private var copied = false

    private var headingTrigger: String {
        if let original = span.original, !original.isEmpty { return original }
        if let triggerText, !triggerText.isEmpty { return triggerText }
        return "KS 替换内容"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text(headingTrigger)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Button {
                    UIPasteboard.general.string = span.replacement
                    copied = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .semibold))
                        Text(copied ? "已复制" : "复制")
                            .font(CodegTheme.micro.weight(.medium))
                    }
                    .foregroundStyle(copied ? palette.success : palette.textSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(palette.elevated, in: Capsule())
                }
                .buttonStyle(CodegButtonStyle())
            }

            Divider().overlay(palette.border)

            ScrollView {
                Text(span.replacement)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: 220)

            if let onCancelReplacement {
                Divider().overlay(palette.border)
                Button(role: .destructive, action: onCancelReplacement) {
                    Label("取消此项替换（保持原文）", systemImage: "arrow.uturn.backward")
                        .font(CodegTheme.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                }
                .buttonStyle(CodegButtonStyle())
            }
        }
        .padding(12)
        .frame(minWidth: 240, maxWidth: 320)
    }
}
