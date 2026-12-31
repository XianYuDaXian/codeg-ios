import Foundation
import MarkdownUI
import SwiftUI
import UIKit

enum CodegAppearance: String, CaseIterable, Identifiable, Codable {
    case warm
    case oled
    case paper

    var id: String { rawValue }

    var title: String {
        switch self {
        case .warm: return "暖炭极简"
        case .oled: return "纯粹墨黑"
        case .paper: return "暖白纸感"
        }
    }

    var subtitle: String {
        switch self {
        case .warm: return "暖中性暗底 · 暖陶橘点缀"
        case .oled: return "深邃纯黑 · 高对比黑白"
        case .paper: return "温和纸白 · 浅色阅读"
        }
    }

    var colorScheme: ColorScheme {
        self == .paper ? .light : .dark
    }

    var palette: CodegPalette {
        switch self {
        case .warm: return .warm
        case .oled: return .oled
        case .paper: return .paper
        }
    }
}

struct CodegPalette: Equatable {
    let appearance: CodegAppearance
    let background: Color
    let elevated: Color
    let surface: Color
    let surfaceHover: Color
    let muted: Color
    let userBubble: Color
    let userBubbleText: Color
    let border: Color
    let borderStrong: Color
    let text: Color
    let textSecondary: Color
    let textTertiary: Color
    let accent: Color
    let accentSoft: Color
    let accentForeground: Color
    let sendBackground: Color
    let sendForeground: Color
    let success: Color
    let warning: Color
    let destructive: Color
    let info: Color
    let codeBackground: Color
    let inlineCodeBackground: Color
    let drawerBackground: Color
    let sheetBackground: Color
    let groupedBackground: Color
    let groupedCard: Color

    static let warm = CodegPalette(
        appearance: .warm,
        background: Color(hex: 0x141416),
        elevated: Color(hex: 0x1C1C1F),
        surface: Color(hex: 0x202024),
        surfaceHover: Color(hex: 0x28282D),
        muted: Color(hex: 0x25252A),
        userBubble: Color(hex: 0x2B2B30),
        userBubbleText: Color(hex: 0xF5F5F7),
        border: Color.white.opacity(0.08),
        borderStrong: Color.white.opacity(0.15),
        text: Color(hex: 0xF2F2F5),
        textSecondary: Color(hex: 0x98989F),
        textTertiary: Color(hex: 0x63636A),
        accent: Color(hex: 0xE07A52),
        accentSoft: Color(hex: 0xE07A52).opacity(0.16),
        accentForeground: .white,
        sendBackground: Color(hex: 0xF2F2F5),
        sendForeground: Color(hex: 0x141416),
        success: Color(hex: 0x34C759),
        warning: Color(hex: 0xF5A524),
        destructive: Color(hex: 0xFF453A),
        info: Color(hex: 0x60A5FA),
        codeBackground: Color(hex: 0x0E0E10),
        inlineCodeBackground: Color.white.opacity(0.08),
        drawerBackground: Color(hex: 0x111113),
        sheetBackground: Color(hex: 0x1C1C1F),
        groupedBackground: Color(hex: 0x141416),
        groupedCard: Color(hex: 0x1F1F23)
    )

    static let oled = CodegPalette(
        appearance: .oled,
        background: Color(hex: 0x000000),
        elevated: Color(hex: 0x0E0E10),
        surface: Color(hex: 0x151517),
        surfaceHover: Color(hex: 0x1F1F22),
        muted: Color(hex: 0x1C1C20),
        userBubble: Color(hex: 0x222226),
        userBubbleText: .white,
        border: Color.white.opacity(0.09),
        borderStrong: Color.white.opacity(0.17),
        text: Color(hex: 0xFAFAFA),
        textSecondary: Color(hex: 0x8E8E93),
        textTertiary: Color(hex: 0x5C5C63),
        accent: Color.white,
        accentSoft: Color.white.opacity(0.13),
        accentForeground: .black,
        sendBackground: .white,
        sendForeground: .black,
        success: Color(hex: 0x34C759),
        warning: Color(hex: 0xF5A524),
        destructive: Color(hex: 0xFF453A),
        info: Color(hex: 0x60A5FA),
        codeBackground: Color(hex: 0x0A0A0C),
        inlineCodeBackground: Color.white.opacity(0.10),
        drawerBackground: Color(hex: 0x080809),
        sheetBackground: Color(hex: 0x141416),
        groupedBackground: Color(hex: 0x000000),
        groupedCard: Color(hex: 0x141416)
    )

    static let paper = CodegPalette(
        appearance: .paper,
        background: Color(hex: 0xFAFAF8),
        elevated: Color(hex: 0xF3F2EE),
        surface: Color(hex: 0xFFFFFF),
        surfaceHover: Color(hex: 0xF1EFE9),
        muted: Color(hex: 0xEEEDE8),
        userBubble: Color(hex: 0xEEECE6),
        userBubbleText: Color(hex: 0x1A1A1A),
        border: Color(hex: 0x1A1A1A).opacity(0.08),
        borderStrong: Color(hex: 0x1A1A1A).opacity(0.15),
        text: Color(hex: 0x1A1A1A),
        textSecondary: Color(hex: 0x68686D),
        textTertiary: Color(hex: 0x9A9AA0),
        accent: Color(hex: 0xD96B43),
        accentSoft: Color(hex: 0xD96B43).opacity(0.13),
        accentForeground: .white,
        sendBackground: Color(hex: 0x1A1A1A),
        sendForeground: Color(hex: 0xFAFAF8),
        success: Color(hex: 0x24A148),
        warning: Color(hex: 0xD97706),
        destructive: Color(hex: 0xDC2626),
        info: Color(hex: 0x2563EB),
        codeBackground: Color(hex: 0xF4F3EF),
        inlineCodeBackground: Color(hex: 0x1A1A1A).opacity(0.06),
        drawerBackground: Color(hex: 0xF4F3EF),
        sheetBackground: Color(hex: 0xFAFAF8),
        groupedBackground: Color(hex: 0xF3F2EE),
        groupedCard: Color(hex: 0xFFFFFF)
    )
}

private struct CodegPaletteKey: EnvironmentKey {
    static let defaultValue: CodegPalette = .warm
}

extension EnvironmentValues {
    var codegPalette: CodegPalette {
        get { self[CodegPaletteKey.self] }
        set { self[CodegPaletteKey.self] = newValue }
    }
}

enum CodegTheme {
    static let s4: CGFloat = 4
    static let s8: CGFloat = 8
    static let s12: CGFloat = 12
    static let s16: CGFloat = 16
    static let s24: CGFloat = 24
    static let s32: CGFloat = 32

    static let radiusSmall: CGFloat = 10
    static let radiusCard: CGFloat = 14
    static let radiusBubble: CGFloat = 20
    static let radiusInput: CGFloat = 24
    static let radiusSheet: CGFloat = 24

    static let display = Font.system(size: 28, weight: .bold, design: .serif)
    static let heading = Font.system(size: 20, weight: .semibold, design: .default)
    static let subhead = Font.system(size: 16, weight: .semibold, design: .default)
    static let body = Font.system(size: 15.5, weight: .regular, design: .default)
    static let secondary = Font.system(size: 13, weight: .regular, design: .default)
    static let caption = Font.system(size: 12, weight: .regular, design: .default)
    static let micro = Font.system(size: 11, weight: .medium, design: .default)
    static let code = Font.system(size: 12.5, weight: .regular, design: .monospaced)

    private static var current: CodegPalette = .warm

    static func apply(_ appearance: CodegAppearance) {
        current = appearance.palette
    }

    static var palette: CodegPalette { current }
    static var background: Color { current.background }
    static var elevated: Color { current.elevated }
    static var surface: Color { current.surface }
    static var surfaceElevated: Color { current.elevated }
    static var muted: Color { current.muted }
    static var border: Color { current.border }
    static var borderStrong: Color { current.borderStrong }
    static var text: Color { current.text }
    static var textSecondary: Color { current.textSecondary }
    static var textTertiary: Color { current.textTertiary }
    static var accent: Color { current.accent }
    static var accentSoft: Color { current.accentSoft }
    static var accentForeground: Color { current.accentForeground }
    static var info: Color { current.info }
    static var success: Color { current.success }
    static var destructive: Color { current.destructive }
    static var warning: Color { current.warning }
    static var userBubble: Color { current.userBubble }

    static func Color(hex: UInt32) -> SwiftUI.Color {
        SwiftUI.Color(hex: hex)
    }

    static func phaseColor(_ phase: ShellPhase) -> SwiftUI.Color {
        switch phase {
        case .online: return current.success
        case .connecting, .recovering: return current.warning
        case .failed: return current.destructive
        case .idle: return current.textTertiary
        }
    }
}

extension Color {
    init(hex: UInt32) {
        let value = hex & 0xFFFFFF
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

struct CodegButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed { ClientLog.shared.record("ui", "button press") }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

extension Theme {
    static func codeg(palette: CodegPalette) -> Theme {
        Theme()
            .text {
                ForegroundColor(palette.text)
                FontSize(15.5)
            }
            .strong {
                FontWeight(.semibold)
            }
            .link {
                ForegroundColor(palette.accent)
            }
            .code {
                FontFamilyVariant(.monospaced)
                FontSize(13)
                BackgroundColor(palette.inlineCodeBackground)
            }
            .heading1 { configuration in
                configuration.label
                    .markdownMargin(top: 12, bottom: 6)
                    .markdownTextStyle {
                        FontWeight(.bold)
                        FontSize(22)
                        ForegroundColor(palette.text)
                    }
            }
            .heading2 { configuration in
                configuration.label
                    .markdownMargin(top: 12, bottom: 5)
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(18)
                        ForegroundColor(palette.text)
                    }
            }
            .heading3 { configuration in
                configuration.label
                    .markdownMargin(top: 10, bottom: 4)
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(16)
                        ForegroundColor(palette.text)
                    }
            }
            .paragraph { configuration in
                configuration.label
                    .relativeLineSpacing(.em(0.24))
                    .markdownMargin(top: 0, bottom: 10)
            }
            .blockquote { configuration in
                configuration.label
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(palette.borderStrong)
                            .frame(width: 3)
                    }
                    .markdownMargin(top: 4, bottom: 10)
            }
            .codeBlock { configuration in
                CodeBlockCard(
                    language: configuration.language,
                    content: configuration.content,
                    label: configuration.label,
                    palette: palette
                )
                .markdownMargin(top: 6, bottom: 10)
            }
            .listItem { configuration in
                configuration.label
                    .markdownMargin(top: 2, bottom: 4)
            }
            .thematicBreak {
                Rectangle()
                    .fill(palette.border)
                    .frame(height: 1)
                    .markdownMargin(top: 10, bottom: 10)
            }
            .table { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .markdownTableBorderStyle(
                        TableBorderStyle(.horizontalBorders, color: palette.border, width: 0.5)
                    )
                    .markdownTableBackgroundStyle(
                        .alternatingRows(palette.surface, palette.elevated)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(palette.border, lineWidth: 0.5)
                    )
                    .markdownMargin(top: 6, bottom: 12)
            }
            .tableCell { configuration in
                configuration.label
                    .markdownTextStyle {
                        FontSize(13.5)
                        ForegroundColor(palette.text)
                        if configuration.row == 0 {
                            FontWeight(.semibold)
                        }
                        BackgroundColor(nil)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .fixedSize(horizontal: false, vertical: true)
            }
    }
}

private struct CodeBlockCard<LabelView: View>: View {
    let language: String?
    let content: String
    let label: LabelView
    let palette: CodegPalette
    @State private var expanded = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text((language?.isEmpty == false ? language! : "code").lowercased())
                    .font(CodegTheme.micro.monospaced())
                    .foregroundStyle(palette.textSecondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = content
                    copied = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                        copied = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        Text(copied ? "已复制" : "复制")
                    }
                    .font(CodegTheme.caption)
                    .foregroundStyle(copied ? palette.success : palette.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(CodegButtonStyle())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(palette.elevated)
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.border).frame(height: 0.5)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                Group {
                    if !expanded, let preview = ReplyLayout.preview(content) {
                        Text(verbatim: preview).font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(palette.text).textSelection(.enabled).padding(12)
                    } else {
                        label.fixedSize(horizontal: false, vertical: true)
                            .markdownTextStyle {
                                FontFamilyVariant(.monospaced)
                                FontSize(12.5)
                                ForegroundColor(palette.text)
                            }
                            .padding(12)
                    }
                }
                .background(DisableScrollsToTop())
            }
            if ReplyLayout.preview(content) != nil {
                Button(expanded ? "收起代码" : "展开完整代码") { expanded.toggle() }
                    .font(CodegTheme.caption).foregroundStyle(palette.accent).padding(10)
            }
        }
        .background(palette.codeBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(palette.border, lineWidth: 0.75)
        )
    }
}

// Keep settled paragraphs stable while the last text fragment grows. The
// final Markdown renderer always receives the original, unsplit source.
final class StreamingChunks {
    private var settled: [String] = []
    private var prefix = ""

    func parts(_ text: String) -> [String] {
        if !text.utf8.starts(with: prefix.utf8) {
            settled.removeAll()
            prefix = ""
        }
        let boundary = text.utf8.index(text.utf8.startIndex, offsetBy: prefix.utf8.count)
        guard let start = String.Index(boundary, within: text) else {
            prefix = ""
            settled.removeAll()
            return parts(text)
        }
        var tail = text[start...]
        while let cap = tail.index(tail.startIndex, offsetBy: 1024, limitedBy: tail.endIndex), cap < tail.endIndex {
            let end = tail[..<cap].lastIndex(where: { $0.isNewline }).map { tail.index(after: $0) } ?? cap
            let chunk = String(tail[..<end])
            settled.append(chunk)
            prefix.append(chunk)
            tail = tail[end...]
        }
        return settled + [String(tail)]
    }
}

private struct StreamFragment: View, Equatable {
    let text: String
    var body: some View {
        Text(verbatim: text).font(.system(size: 15.5)).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BoundedToolText: View {
    let source: String
    @State private var expanded = false

    var body: some View {
        let preview = ReplyLayout.preview(source)
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: expanded ? source : (preview ?? source)).textSelection(.enabled)
            if preview != nil {
                Button(expanded ? "收起" : "展开全文") { expanded.toggle() }.font(CodegTheme.caption)
                Button("复制全文") { UIPasteboard.general.string = source }.font(CodegTheme.caption)
            }
        }
    }
}

private struct ReplySection: View, Equatable {
    let source: String
    let palette: CodegPalette
    var body: some View {
        Markdown(AssistantPaths.markdown(source))
            .markdownTheme(.codeg(palette: palette))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Disables `scrollsToTop` on the nearest enclosing `UIScrollView` so only the primary vertical
/// transcript scroll view responds to iOS status-bar taps.
struct DisableScrollsToTop: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        DispatchQueue.main.async {
            var current: UIView? = uiView.superview
            while let node = current {
                if let sv = node as? UIScrollView {
                    if sv.scrollsToTop { sv.scrollsToTop = false }
                    break
                }
                current = node.superview
            }
        }
    }
}

/// 搜索跳转后的关键词高亮工具：拆词、大小写不敏感匹配，并为普通文本与 Markdown 段落涂上醒目琥珀色底纹。
enum SearchTermHighlighter {
    static func terms(from query: String?) -> [String] {
        guard let query else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        for raw in trimmed.split(whereSeparator: \.isWhitespace) {
            let token = String(raw).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard !token.isEmpty else { continue }
            let key = token.lowercased()
            if seen.insert(key).inserted {
                result.append(token)
            }
        }
        // 长词优先匹配，避免短词截断长词的高亮区间。
        return result.sorted { $0.count > $1.count }
    }

    static func containsMatch(in text: String, query: String?) -> Bool {
        let needles = terms(from: query)
        guard !needles.isEmpty, !text.isEmpty else { return false }
        for needle in needles {
            if text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                return true
            }
        }
        return false
    }

    static func highlight(
        _ attributed: inout AttributedString,
        terms: [String],
        backgroundColor: Color = Color.orange.opacity(0.36),
        foregroundColor: Color? = nil
    ) {
        guard !terms.isEmpty else { return }
        let plain = String(attributed.characters)
        guard !plain.isEmpty else { return }
        for term in terms {
            var searchStart = plain.startIndex
            while searchStart < plain.endIndex,
                  let range = plain.range(
                      of: term,
                      options: [.caseInsensitive, .diacriticInsensitive],
                      range: searchStart..<plain.endIndex
                  ) {
                if let attrStart = AttributedString.Index(range.lowerBound, within: attributed),
                   let attrEnd = AttributedString.Index(range.upperBound, within: attributed),
                   attrStart < attrEnd {
                    attributed[attrStart..<attrEnd].backgroundColor = backgroundColor
                    if let fg = foregroundColor {
                        attributed[attrStart..<attrEnd].foregroundColor = fg
                    }
                }
                searchStart = range.upperBound
            }
        }
    }

    static func plainText(
        _ raw: String,
        query: String?,
        textColor: Color? = nil
    ) -> Text {
        let needles = terms(from: query)
        guard !needles.isEmpty, containsMatch(in: raw, query: query) else {
            return Text(raw)
        }
        var attr = AttributedString(raw)
        highlight(&attr, terms: needles, foregroundColor: textColor)
        return Text(attr)
    }

    /// 将 Markdown 拆分为代码块/表格与普通段落，仅对命中关键词的普通段落做内联高亮渲染，其余结构保持原样。
    enum HighlightBlock: Identifiable {
        case markdown(id: Int, text: String)
        case highlightedParagraph(id: Int, text: String)

        var id: Int {
            switch self {
            case .markdown(let id, _): return id
            case .highlightedParagraph(let id, _): return id
            }
        }
    }

    static func splitForHighlighting(_ source: String, terms: [String]) -> [HighlightBlock] {
        guard !terms.isEmpty else { return [.markdown(id: 0, text: source)] }
        let lines = source.components(separatedBy: "\n")
        var blocks: [HighlightBlock] = []
        var buffer: [String] = []
        var inFence = false
        var fenceChar: Character = "`"
        var fenceLen = 0
        var nextId = 0

        func flushBuffer(isFenceBlock: Bool) {
            guard !buffer.isEmpty else { return }
            let chunk = buffer.joined(separator: "\n")
            buffer.removeAll(keepingCapacity: true)
            let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if !isFenceBlock {
                let looksLikeTable = trimmed.contains("|") && trimmed.contains("\n|")
                let matches = terms.contains {
                    chunk.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                }
                if matches && !looksLikeTable {
                    blocks.append(.highlightedParagraph(id: nextId, text: chunk))
                    nextId += 1
                    return
                }
            }
            blocks.append(.markdown(id: nextId, text: chunk))
            nextId += 1
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if inFence {
                buffer.append(line)
                if let first = trimmed.first, first == fenceChar {
                    let count = trimmed.prefix(while: { $0 == fenceChar }).count
                    if count >= fenceLen && trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty {
                        inFence = false
                        flushBuffer(isFenceBlock: true)
                    }
                }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushBuffer(isFenceBlock: false)
                fenceChar = trimmed.first ?? "`"
                fenceLen = trimmed.prefix(while: { $0 == fenceChar }).count
                inFence = true
                buffer.append(line)
                continue
            }
            if trimmed.isEmpty {
                flushBuffer(isFenceBlock: false)
            } else {
                buffer.append(line)
            }
        }
        flushBuffer(isFenceBlock: inFence)
        return blocks.isEmpty ? [.markdown(id: 0, text: source)] : blocks
    }
}

private struct HighlightedMarkdownParagraph: View {
    let source: String
    let terms: [String]
    let palette: CodegPalette

    var body: some View {
        Text(renderedAttributed)
            .font(.system(size: 15.5))
            .foregroundStyle(palette.text)
            .lineSpacing(4)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var renderedAttributed: AttributedString {
        var attr: AttributedString
        if let parsed = try? AttributedString(
            markdown: source,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            attr = parsed
        } else {
            attr = AttributedString(source)
        }
        SearchTermHighlighter.highlight(
            &attr,
            terms: terms,
            backgroundColor: Color.orange.opacity(palette.appearance == .paper ? 0.34 : 0.42),
            foregroundColor: palette.text
        )
        return attr
    }
}

struct MarkdownText: View {
    @Environment(\.codegPalette) private var palette
    let text: String
    let isStreaming: Bool
    let highlightQuery: String?

    init(_ text: String, isStreaming: Bool = false, highlightQuery: String? = nil) {
        self.text = text
        self.isStreaming = isStreaming
        self.highlightQuery = highlightQuery
    }

    var body: some View {
        if isStreaming {
            streamingBody
        } else {
            markdownBody
        }
    }

    @ViewBuilder
    private var streamingBody: some View {
        let chunks = StreamingMarkdownLayout.splitSpecAware(text, isStreaming: true)
        if chunks.count == 1, case .markdown(let raw, _) = chunks[0] {
            streamingMarkdownBlocks(raw)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(chunks.indices, id: \.self) { index in
                    switch chunks[index] {
                    case .markdown(let md, let isComplete):
                        if isComplete {
                            sections(md)
                        } else {
                            streamingMarkdownBlocks(md)
                        }
                    case .spec(let spec):
                        JsonRenderSpecView(specText: spec, streaming: isStreaming)
                    case .pendingSpec:
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.mini).tint(palette.accent)
                            Text("正在生成卡片…")
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func streamingMarkdownBlocks(_ raw: String) -> some View {
        let blocks = StreamingMarkdownLayout.split(raw)
        if blocks.count == 1, let only = blocks.first {
            let source = only.isComplete ? only.text : StreamingMarkdownLayout.repairIncomplete(only.text)
            ReplySection(source: source, palette: palette).equatable()
        } else {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(blocks.indices, id: \.self) { index in
                    let block = blocks[index]
                    let source = block.isComplete ? block.text : StreamingMarkdownLayout.repairIncomplete(block.text)
                    ReplySection(source: source, palette: palette).equatable()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var markdownBody: some View {
        let segments = MarkdownSpecSegment.split(text)
        if segments.count == 1, case .markdown(_, let raw) = segments[0] {
            sections(raw)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(segments) { seg in
                    switch seg {
                    case .markdown(_, let md):
                        sections(md)
                    case .spec(_, let spec):
                        JsonRenderSpecView(specText: spec, streaming: isStreaming)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func sections(_ raw: String) -> some View {
        let terms = SearchTermHighlighter.terms(from: highlightQuery)
        if !terms.isEmpty && SearchTermHighlighter.containsMatch(in: raw, query: highlightQuery) {
            let blocks = SearchTermHighlighter.splitForHighlighting(raw, terms: terms)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(blocks) { block in
                    switch block {
                    case .markdown(_, let md):
                        ReplySection(source: md, palette: palette).equatable()
                    case .highlightedParagraph(_, let para):
                        HighlightedMarkdownParagraph(source: para, terms: terms, palette: palette)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if raw.utf8.count < 4096 {
            ReplySection(source: raw, palette: palette).equatable()
        } else {
            let parts = ReplyLayout.sections(raw)
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(parts.indices, id: \.self) { index in
                    ReplySection(source: parts[index], palette: palette).equatable()
                }
            }
        }
    }
}
