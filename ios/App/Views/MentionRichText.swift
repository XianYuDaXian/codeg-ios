import SwiftUI
import UIKit

enum MentionTokenKind: Equatable, Hashable {
    case file(uri: String)
    case agent(agentType: String)
    case bot(uid: String)
    case session(id: String)
    case commit(hash: String)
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

/// Lossless parser for inline Codeg reference mentions (`agent`, `bot`/`assistant`, `file`, `session`, `commit`).
enum MentionParser {
    static func containsCandidate(_ raw: String) -> Bool {
        raw.contains("](")
    }

    static func parse(_ raw: String) -> [MentionSegment] {
        guard !raw.isEmpty else { return [] }
        guard containsCandidate(raw) else { return [.text(raw)] }

        var segments: [MentionSegment] = []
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
                    segments.append(.text(String(raw[plainStart..<cursor])))
                }
                segments.append(.mention(token))
                cursor = match.endIndex
                plainStart = cursor
            } else {
                cursor = raw.index(after: cursor)
            }
        }

        if plainStart < raw.endIndex {
            segments.append(.text(String(raw[plainStart..<raw.endIndex])))
        }
        return segments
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
        }
    }

    static func swiftUIColor(for kind: MentionTokenKind, isDark: Bool) -> Color {
        switch kind {
        case .file:    return Color(hex: isDark ? 0x60A5FA : 0x1D4ED8)
        case .agent:   return Color(hex: isDark ? 0xA78BFA : 0x6D28D9)
        case .bot:     return Color(hex: isDark ? 0x2DD4BF : 0x0F766E)
        case .session: return Color(hex: isDark ? 0x34D399 : 0x047857)
        case .commit:  return Color(hex: isDark ? 0xFBBF24 : 0xB45309)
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
        tintColor: UIColor = .systemBlue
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

        for segment in MentionParser.parse(raw) {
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

            case .text(let plain):
                let segCount = plain.count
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
                result.append(piece)
                runningCharOffset += segCount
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

    static func displayOffset(forRawUTF16Offset rawOffset: Int, in raw: String) -> Int {
        let clamped = max(0, rawOffset)
        var remaining = clamped
        var display = 0

        for segment in MentionParser.parse(raw) {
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

    static func hasUnconvertedMention(in attributed: NSAttributedString) -> Bool {
        guard attributed.length > 0 else { return false }
        let fullString = attributed.string as NSString
        var found = false
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length), options: []) { attrs, range, stop in
            if attrs[.attachment] is MentionTextAttachment { return }
            let slice = fullString.substring(with: range)
            if MentionParser.containsCandidate(slice),
               MentionParser.parse(slice).contains(where: { if case .mention = $0 { return true }; return false }) {
                found = true
                stop.pointee = true
            }
        }
        return found
    }
}

/// SwiftUI inline rich text that styles agent/file/bot/session mentions while preserving native wrapping and truncation.
struct MentionInlineText: View {
    let text: String
    var fontSize: CGFloat = 15.5
    var textColor: Color
    var isDark: Bool

    var body: some View {
        renderedText
    }

    private var renderedText: Text {
        guard MentionParser.containsCandidate(text) else {
            return Text(text)
        }
        let segments = MentionParser.parse(text)
        guard segments.contains(where: { if case .mention = $0 { return true }; return false }) else {
            return Text(text)
        }

        let iconSize = round(fontSize * 0.92)
        let baselineOffset = -round(fontSize * 0.14)
        let uiTextColor = UIColor(textColor)

        return segments.reduce(Text("")) { partial, segment in
            switch segment {
            case .text(let plain):
                return partial + Text(plain)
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
