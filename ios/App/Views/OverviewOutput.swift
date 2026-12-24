import SwiftUI

struct OverviewNodeBody<Content: View>: View {
    @ObservedObject var node: OverviewNode
    let expanded: Bool
    let open: () -> Void
    @ViewBuilder let content: (LiveActivitySnapshot) -> Content
    @Environment(\.codegPalette) private var palette

    var body: some View {
        if let agent = node.agent {
            VStack(spacing: 8) {
                Button(action: open) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.turn.down.right")
                        Text(agent.title.isEmpty ? agent.agentName : agent.title).lineLimit(1)
                        Spacer()
                        Text(status(agent)).font(.caption)
                    }.font(.subheadline.bold()).contentShape(Rectangle())
                }.buttonStyle(.plain)
                OverviewOutput(node: node, expanded: expanded, prompt: agent.prompt, blocks: []) { EmptyView() }
            }
            .foregroundStyle(palette.text).padding(12)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16))
        } else {
            content(node.item)
        }
    }

    private func status(_ agent: SubagentItem) -> String {
        if agent.isRunning { return "运行中" }
        if ["failed", "error"].contains(agent.status) { return "失败" }
        if ["cancelled", "canceled"].contains(agent.status) { return "已停止" }
        return "已完成"
    }
}

struct OverviewOutput<Interaction: View>: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @ObservedObject var node: OverviewNode
    let expanded: Bool
    let prompt: String?
    let blocks: [LiveBlock]
    @ViewBuilder let interaction: () -> Interaction
    @State private var history: [MessageTurn] = []
    @State private var failed = false
    @State private var follow = true
    @State private var retry = 0

    private var endsInReply: Bool {
        if case .text(_)? = blocks.last?.kind { return true }
        return false
    }

    private var terminal: Bool { node.agent.map { !$0.isRunning } ?? node.ended }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if expanded {
                        if failed {
                            Button("重新加载记录") { retry += 1 }
                        }
                        ForEach(history) { turn in TurnView(turn: turn) }
                    }
                    if !expanded || !terminal || history.isEmpty {
                        if let prompt, !prompt.isEmpty { bubble(prompt, label: "我") }
                        if let agent = node.agent {
                            if !agent.thinkingText.isEmpty { row("思考", agent.thinkingText) }
                            ForEach(agent.toolCalls) { tool in row("工具", tool.title) }
                            if !agent.outputText.isEmpty { Text(agent.outputText).textSelection(.enabled) }
                            if agent.thinkingText.isEmpty && agent.outputText.isEmpty && agent.toolCalls.isEmpty {
                                Text(agent.isRunning ? "等待子代理输出…" : "暂无输出").foregroundStyle(palette.textSecondary)
                            }
                        } else if blocks.isEmpty {
                            ForEach(node.item.state.detail?.steps ?? []) { step in row(step.label, step.text) }
                            Text(node.item.state.displayText).textSelection(.enabled)
                        } else {
                            ForEach(blocks) { block in blockView(block) }
                            if terminal && !endsInReply {
                                Text(node.item.state.displayText).textSelection(.enabled)
                            }
                        }
                    }
                    if terminal, let outgoing = node.outgoing { bubble(outgoing, label: "新指令") }
                    interaction()
                    Color.clear.frame(height: 1).id("tail")
                        .onAppear { follow = true }
                        .onDisappear { follow = false }
                }
                .font(.system(size: expanded ? 16 : 13)).foregroundStyle(palette.text)
                .padding(10)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                    if follow { proxy.scrollTo("tail", anchor: .bottom) }
                }
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: node.outgoing) { _, text in
                if text != nil { follow = true; proxy.scrollTo("tail", anchor: .bottom) }
            }
            .onChange(of: prompt) { _, text in
                if text != nil { follow = true; proxy.scrollTo("tail", anchor: .bottom) }
            }
            .scrollDismissesKeyboard(.interactively)
            .background(palette.background, in: RoundedRectangle(cornerRadius: 11))
            .task(id: "\(expanded)-\(terminal)-\(retry)") {
                guard expanded, node.item.conversationId != nil else { return }
                failed = false
                history = []
                if !terminal, let chat = node.session {
                    let count = chat.historyPrefixCount(chat.turns, inFlight: chat.inFlightUserTurnId)
                    history = Array(chat.turns.prefix(count))
                    if !history.isEmpty { return }
                }
                do {
                    try await Task.sleep(for: .milliseconds(200))
                    let turns = try await model.overviewHistory(node.item)
                    guard !Task.isCancelled else { return }
                    history = turns
                } catch { if !Task.isCancelled { failed = true } }
            }
        }
    }

    @ViewBuilder private func blockView(_ block: LiveBlock) -> some View {
        switch block.kind {
        case .steering(let note):
            if note.isVisible {
                bubble(note.text.isEmpty ? "[附件]" : note.text,
                       label: ["pending", "queued"].contains(note.status) ? "插话 · 排队" : "插话")
            }
        case .text(let text): Text(text).textSelection(.enabled)
        case .thinking(let text): row("思考", text)
        case .toolCall(let tool):
            let step = ActivityPreview.steps(in: [block]).first
            row(step?.label ?? "工具", step?.text ?? tool.title)
        case .plan(let entries): row("计划", entries.map(\.content).joined(separator: "\n"))
        }
    }

    private func row(_ label: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(label).font(.caption.bold()).foregroundStyle(palette.textSecondary).fixedSize()
            Text(text).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
    }

    private func bubble(_ text: String, label: String) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(label).font(.caption2.bold()).foregroundStyle(palette.accent)
            Text(text).textSelection(.enabled)
        }
        .padding(9).background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 12))
        .padding(.leading, 26).frame(maxWidth: .infinity, alignment: .trailing)
    }
}
