import SwiftUI
import UIKit

struct TurnPiece: Identifiable {
    enum Body {
        case text(String)
        case thinking(String)
        case tool(name: String, status: String, input: String?, output: String?, isError: Bool)
        case image(data: String?, mimeType: String?, uri: String?)
        case error(String)
        case plan([PlanEntry])
        case note(String)
    }

    let id: String
    let body: Body
}

func turnPieces(_ blocks: [ContentBlock]) -> [TurnPiece] {
    var results: [String: (String?, Bool)] = [:]
    for block in blocks {
        if case .toolResult(let id, let output, let isError) = block, let id, !id.isEmpty {
            results[id] = (output, isError)
        }
    }
    var used = Set<String>()
    var pieces: [TurnPiece] = []
    for (index, block) in blocks.enumerated() {
        switch block {
        case .text(let text):
            if !text.isEmpty {
                pieces.append(TurnPiece(id: "text-\(index)", body: .text(text)))
            }
        case .thinking(let text):
            if !text.isEmpty {
                pieces.append(TurnPiece(id: "think-\(index)", body: .thinking(text)))
            }
        case .toolUse(let id, let name, let input, let status):
            let matched = id.flatMap { results[$0] }
            if let id, !id.isEmpty { used.insert(id) }
            pieces.append(TurnPiece(
                id: "tool-\(index)",
                body: .tool(
                    name: name.isEmpty ? "工具" : name,
                    status: status ?? "",
                    input: input,
                    output: matched?.0,
                    isError: matched?.1 ?? (status == "failed")
                )
            ))
        case .toolResult(let id, let output, let isError):
            let paired = id.map { used.contains($0) } ?? false
            if !paired {
                pieces.append(TurnPiece(
                    id: "result-\(index)",
                    body: .tool(name: "工具结果", status: isError ? "failed" : "completed", input: nil, output: output, isError: isError)
                ))
            }
        case .image(let data, let mime, let uri):
            pieces.append(TurnPiece(id: "image-\(index)", body: .image(data: data, mimeType: mime, uri: uri)))
        case .turnError(let message):
            pieces.append(TurnPiece(id: "err-\(index)", body: .error(message)))
        case .plan(let entries):
            pieces.append(TurnPiece(id: "plan-\(index)", body: .plan(entries)))
        case .other(let type):
            if !type.isEmpty {
                pieces.append(TurnPiece(id: "other-\(index)", body: .note(type)))
            }
        }
    }
    return pieces
}

func assistantPlainText(_ blocks: [ContentBlock]) -> String {
    blocks.compactMap { block in
        if case .text(let text) = block { return text }
        return nil
    }.joined(separator: "\n")
}

struct TurnView: View {
    @EnvironmentObject private var model: AppModel
    let turn: MessageTurn
    @State private var copied = false

    var body: some View {
        VStack(alignment: role == "user" ? .trailing : .leading, spacing: CodegTheme.s8) {
            if role == "user" {
                userBody
            } else if role == "system" {
                systemBody
            } else {
                assistantBody
            }
        }
        .frame(maxWidth: .infinity, alignment: role == "user" ? .trailing : .leading)
        .onChange(of: copied) { _, isCopied in
            guard isCopied else { return }
            Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                copied = false
            }
        }
    }

    private var role: String { turn.role }

    @ViewBuilder
    private var userBody: some View {
        let pieces = turnPieces(turn.blocks)
        if pieces.isEmpty, let fallback = joinedText, !fallback.isEmpty {
            UserBubble(text: fallback)
        }
        ForEach(pieces) { piece in
            switch piece.body {
            case .text(let text):
                UserBubble(text: text)
            case .image(let data, let mime, let uri):
                BlockImage(data: data, mimeType: mime, uri: uri)
            default:
                pieceView(piece)
            }
        }
    }

    private var assistantBody: some View {
        VStack(alignment: .leading, spacing: CodegTheme.s8) {
            ForEach(turnPieces(turn.blocks)) { piece in
                pieceView(piece)
            }
            if !plain.isEmpty {
                HStack(spacing: CodegTheme.s4) {
                    Button {
                        UIPasteboard.general.string = plain
                        copied = true
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(CodegButtonStyle())
                    .accessibilityLabel(copied ? "已复制" : "复制")
                    Button {
                        if model.isSpeaking {
                            model.stopSpeaking()
                        } else {
                            model.speak(plain)
                        }
                    } label: {
                        Image(systemName: model.isSpeaking ? "stop.circle" : "speaker.wave.2")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(CodegButtonStyle())
                    .accessibilityLabel(model.isSpeaking ? "停止朗读" : "朗读")
                }
                .foregroundStyle(CodegTheme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var systemBody: some View {
        Text(plain.isEmpty ? "系统消息" : plain)
            .font(CodegTheme.caption)
            .foregroundStyle(CodegTheme.textSecondary)
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func pieceView(_ piece: TurnPiece) -> some View {
        switch piece.body {
        case .text(let text):
            MarkdownText(text)
        case .thinking(let text):
            ThinkingBlock(text: text)
        case .tool(let name, let status, let input, let output, let isError):
            ToolCallCard(title: name, status: status, input: input, output: output, isError: isError)
        case .image(let data, let mime, let uri):
            BlockImage(data: data, mimeType: mime, uri: uri)
        case .error(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(CodegTheme.secondary)
                .foregroundStyle(CodegTheme.destructive)
                .fixedSize(horizontal: false, vertical: true)
        case .plan(let entries):
            PlanBlock(entries: entries)
        case .note(let type):
            Text(type)
                .font(CodegTheme.caption)
                .foregroundStyle(CodegTheme.textSecondary)
        }
    }

    private var plain: String { assistantPlainText(turn.blocks) }

    private var joinedText: String? {
        let text = plain.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

struct LiveTurnView: View {
    let blocks: [LiveBlock]
    let isPrompting: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: CodegTheme.s8) {
            ForEach(blocks) { block in
                switch block.kind {
                case .text(let text):
                    MarkdownText(text)
                case .thinking(let text):
                    ThinkingBlock(text: text)
                case .toolCall(let info):
                    ToolCallCard(
                        title: info.title.isEmpty ? "工具" : info.title,
                        status: info.status,
                        input: info.rawInput,
                        output: info.rawOutput ?? info.content,
                        isError: info.isError
                    )
                case .plan(let entries):
                    PlanBlock(entries: entries)
                }
            }
            if isPrompting {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("正在生成")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct UserBubble: View {
    let text: String

    var body: some View {
        HStack {
            Spacer(minLength: 48)
            Text(text)
                .font(CodegTheme.body)
                .foregroundStyle(Color.white)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(CodegTheme.userBubble, in: RoundedRectangle(cornerRadius: CodegTheme.radiusBubble, style: .continuous))
        }
    }
}

struct ThinkingBlock: View {
    let text: String

    var body: some View {
        DisclosureGroup {
            Text(text)
                .font(CodegTheme.secondary)
                .foregroundStyle(CodegTheme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(.top, 4)
        } label: {
            Label("思考过程", systemImage: "lightbulb")
                .font(CodegTheme.secondary)
                .foregroundStyle(CodegTheme.textSecondary)
        }
        .tint(CodegTheme.textSecondary)
    }
}

struct PlanBlock: View {
    let entries: [PlanEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: CodegTheme.s8) {
            Label("计划", systemImage: "list.bullet")
                .font(CodegTheme.secondary.weight(.semibold))
                .foregroundStyle(CodegTheme.text)
            ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                HStack(alignment: .top, spacing: CodegTheme.s8) {
                    Image(systemName: symbol(entry.status))
                        .foregroundStyle(CodegTheme.accent)
                        .accessibilityHidden(true)
                        .padding(.top, 2)
                    Text(entry.content)
                        .font(CodegTheme.secondary)
                        .foregroundStyle(CodegTheme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(CodegTheme.s12)
        .background(CodegTheme.surface, in: RoundedRectangle(cornerRadius: CodegTheme.radiusCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CodegTheme.radiusCard, style: .continuous)
                .stroke(CodegTheme.border, lineWidth: 1)
        )
    }

    private func symbol(_ status: String?) -> String {
        switch status {
        case "completed": return "checkmark.circle.fill"
        case "in_progress": return "ellipsis.circle"
        case "cancelled": return "xmark.circle"
        default: return "circle"
        }
    }
}

struct ToolCallCard: View {
    let title: String
    let status: String
    var input: String?
    var output: String?
    var isError: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: CodegTheme.s8) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: CodegTheme.s8) {
                    statusIcon
                    Text(title)
                        .font(CodegTheme.secondary.weight(.semibold))
                        .foregroundStyle(CodegTheme.text)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(CodegTheme.caption)
                        .foregroundStyle(CodegTheme.textSecondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel(expanded ? "收起 \(title)" : "展开 \(title)")
            if expanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: CodegTheme.s8) {
                        if let input, !input.isEmpty {
                            Text("输入")
                                .font(CodegTheme.caption)
                                .foregroundStyle(CodegTheme.textSecondary)
                            Text(input)
                                .font(CodegTheme.code)
                                .foregroundStyle(CodegTheme.text)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let output, !output.isEmpty {
                            Text("输出")
                                .font(CodegTheme.caption)
                                .foregroundStyle(CodegTheme.textSecondary)
                            Text(output)
                                .font(CodegTheme.code)
                                .foregroundStyle(isError ? CodegTheme.destructive : CodegTheme.text)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
        }
        .padding(.horizontal, CodegTheme.s12)
        .padding(.vertical, CodegTheme.s4)
        .background(CodegTheme.surface, in: RoundedRectangle(cornerRadius: CodegTheme.radiusCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CodegTheme.radiusCard, style: .continuous)
                .stroke(CodegTheme.border, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var statusIcon: some View {
        if isError || status == "failed" {
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(CodegTheme.destructive)
                .accessibilityHidden(true)
        } else if status == "completed" {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(CodegTheme.accent)
                .accessibilityHidden(true)
        } else if status == "in_progress" {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("进行中")
        } else {
            Image(systemName: "clock")
                .foregroundStyle(CodegTheme.textSecondary)
                .accessibilityHidden(true)
        }
    }
}

struct BlockImage: View {
    let data: String?
    let mimeType: String?
    let uri: String?

    var body: some View {
        if let raw = data, let bytes = Data(base64Encoded: raw), let image = UIImage(data: bytes) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 280, maxHeight: 240)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityLabel("图片")
        } else {
            Label(caption, systemImage: "photo")
                .font(CodegTheme.secondary)
                .foregroundStyle(CodegTheme.textSecondary)
                .lineLimit(2)
        }
    }

    private var caption: String {
        if let mimeType, !mimeType.isEmpty { return mimeType }
        if let uri, !uri.isEmpty { return uri }
        return "图片"
    }
}
