import SwiftUI

struct OverviewHeading: View {
    @Environment(\.codegPalette) private var palette
    let item: LiveActivitySnapshot
    var agent: SubagentItem? = nil
    let open: () -> Void

    private var state: CodegActivityAttributes.ContentState {
        var state = item.state
        if let agent {
            state.activityState = agent.isRunning || agent.status == "launched" ? CodegActivityState.running :
                (["error", "failed"].contains(agent.status) ? CodegActivityState.failed : CodegActivityState.completed)
            state.phaseLabel = "执行"
            state.detail = nil
        }
        return state
    }

    var body: some View {
        let title = agent?.title ?? item.sessionTitle
        let prefix = item.serverName.isEmpty ? "" : "\(item.serverName) · "
        Button(action: open) {
            HStack(spacing: 8) {
                DesktopAgentIcon(agent: state.agentType ?? agent?.agentName ?? state.agentName, size: 23)
                Text(verbatim: prefix + (title.isEmpty ? "Codeg" : title))
                    .font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !CodegActivityState.isTerminal(state.activityState) {
                    let ms = state.startedAt > 0 ? state.startedAt : state.updatedAt
                    Text(min(Date(timeIntervalSince1970: ms / 1000), Date()), style: .timer)
                        .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        .multilineTextAlignment(.trailing).frame(width: 44).opacity(0.8)
                }
                if let agent, agent.status == "launched" || SubagentItem.normalizedStatus(agent.status) == "cancelled" {
                    Text(agent.statusLabel).font(CodegTheme.micro).foregroundStyle(palette.textSecondary).fixedSize()
                } else { OverviewPhaseBadge(state: state).fixedSize() }
            }.foregroundStyle(palette.text).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct OverviewNodeBody<Content: View>: View {
    @ObservedObject var node: OverviewNode
    let expanded: Bool
    let open: () -> Void
    @ViewBuilder let content: (LiveActivitySnapshot) -> Content

    var body: some View {
        if let agent = node.agent {
            VStack(spacing: 6) {
                if expanded {
                    HStack {
                        Button(action: open) { Image(systemName: "xmark").frame(width: 44, height: 44) }
                            .accessibilityLabel("返回全览")
                        Text(agent.title).font(.headline).lineLimit(1)
                        Spacer()
                    }
                } else { OverviewHeading(item: node.item, agent: agent, open: open) }
                OverviewOutput(node: node, expanded: expanded, prompt: agent.prompt, blocks: [], open: open) { EmptyView() }
            }.padding(.horizontal, 16).padding(.vertical, 12)
        } else { content(node.item) }
    }
}

struct OverviewOutput<Interaction: View>: View {
    @Environment(\.codegPalette) private var palette
    @ObservedObject var node: OverviewNode
    let expanded: Bool
    let prompt: String?
    @Environment(\.overviewPreferences) private var settings
    let blocks: [LiveBlock]
    let open: () -> Void
    @ViewBuilder let interaction: () -> Interaction
    @State private var follow = true

    private var tailKey: String {
        if let agent = node.agent { return "\(agent.toolCalls.count)-\(agent.outputText.isEmpty)-\(agent.status)" }
        return "\(blocks.last?.id ?? "")-\(blocks.count)-\(node.item.state.activityState)-\(node.outgoing != nil)"
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let prompt, !prompt.isEmpty { userLine(prompt) }
                    if let agent = node.agent {
                        if !agent.thinkingText.isEmpty { line("思考", agent.thinkingText) }
                        ForEach(agent.toolCalls) { tool in line("工具", tool.title) }
                        if !agent.outputText.isEmpty { line("回复", agent.outputText) }
                        if agent.thinkingText.isEmpty && agent.outputText.isEmpty && agent.toolCalls.isEmpty {
                            line("助手", agent.childSessionId != nil ? "点按查看子会话" : (agent.isRunning ? "等待子代理输出…" : "暂无输出"))
                        }
                    } else if blocks.isEmpty {
                        let steps = node.item.state.detail?.steps ?? []
                        ForEach(steps) { step in stepLine(step, age: step.id == steps.last?.id ? 0 : 2) }
                        if steps.isEmpty || node.ended { summary(node.item.state.displayText) }
                    } else {
                        ForEach(ToolPlanParser.projecting(blocks)) { block in
                            if case .steering(let note) = block.kind {
                                if note.isVisible { userLine(note.text.isEmpty ? "[附件]" : note.text, interjection: true) }
                            } else if node.ended, block.id == blocks.last?.id, case .text(let text) = block.kind {
                                summary(text)
                            } else {
                                OverviewStepRow(block: block, age: age(of: block.id), state: node.item.state)
                                    .equatable().onTapGesture(perform: open)
                            }
                        }
                        if node.ended, !endsInReply { summary(node.item.state.displayText) }
                    }
                    if node.ended, let outgoing = node.outgoing { userLine(outgoing) }
                    interaction()
                    Color.clear.frame(height: 1).id("tail")
                        .onAppear { follow = true }.onDisappear { follow = false }
                }
                .foregroundStyle(palette.text)
                .background(DisableScrollsToTop())
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.immediately)
            .onChange(of: tailKey) { _, _ in
                if follow || node.outgoing != nil { proxy.scrollTo("tail", anchor: .bottom) }
            }
            .onChange(of: prompt) { _, _ in follow = true; proxy.scrollTo("tail", anchor: .bottom) }
        }
    }

    private var endsInReply: Bool {
        if case .text(_)? = blocks.last?.kind { return true }
        return false
    }

    private func age(of id: String) -> Int {
        for (age, block) in blocks.suffix(6).reversed().enumerated() where block.id == id { return age }
        return 6
    }

    private func stepLine(_ step: IslandStep, age: Int) -> some View {
        OverviewStepLabel(step: step, age: age, state: node.item.state)
            .equatable().onTapGesture(perform: open)
    }

    @ViewBuilder private func line(_ label: String, _ text: String) -> some View {
        if expanded {
            Text(label).font(.caption).foregroundStyle(.secondary)
            MarkdownText(text, isStreaming: node.agent?.isRunning == true)
        } else {
            stepLine(IslandStep(id: 0, label: label, text: ActivityPreview.latestLine(text, limit: 96)), age: 0)
        }
    }

    private func summary(_ text: String) -> some View {
        Text(verbatim: String(text.prefix(512)).split(whereSeparator: \.isWhitespace).joined(separator: " "))
            .font(.system(size: settings.font + 1)).lineLimit(settings.summaryLines).lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).onTapGesture(perform: open)
    }

    @ViewBuilder private func userLine(_ text: String, interjection: Bool = false) -> some View {
        if expanded { UserBubble(text: text) }
        else {
            HStack(alignment: .bottom, spacing: 4) {
                Spacer(minLength: 24)
                ViewThatFits(in: .horizontal) {
                    let normalized = String(text.prefix(180)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    let compact = settings.limited(normalized)
                    if compact == normalized { Text(verbatim: compact).fixedSize() }
                    Text(verbatim: compact).fixedSize().frame(maxWidth: .infinity, alignment: .leading)
                        .clipped().mask(LinearGradient(stops: [.init(color: .white, location: 0.85),
                                                              .init(color: .clear, location: 1)],
                                                     startPoint: .leading, endPoint: .trailing))
                }
                if interjection { Text("插话").font(.system(size: 9)).opacity(0.8).fixedSize() }
            }
            .font(.system(size: settings.font, weight: .medium)).foregroundStyle(palette.appearance == .paper ? Color(hex: 0xAA4520) : palette.accent)
            .frame(height: settings.rowHeight + 1).contentShape(Rectangle()).onTapGesture(perform: open)
        }
    }
}

// The tap closure stays outside these equatable boundaries: scrolling or moving a
// tile should not re-parse settled tool JSON or remeasure its CoreText fragments.
private struct OverviewStepRow: View, Equatable {
    let block: LiveBlock
    let age: Int
    let state: CodegActivityAttributes.ContentState

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.age == rhs.age && lhs.block == rhs.block && lhs.state.activityState == rhs.state.activityState
            && lhs.state.labStyle == rhs.state.labStyle
    }

    var body: some View {
        if let step = ActivityPreview.steps(in: [block]).first {
            OverviewStepLabel(step: step, age: age, state: state).equatable()
        }
    }
}

private struct OverviewStepLabel: View, Equatable {
    @Environment(\.codegPalette) private var palette
    @Environment(\.overviewPreferences) private var settings
    let step: IslandStep
    let age: Int
    let state: CodegActivityAttributes.ContentState

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.step == rhs.step && lhs.age == rhs.age && lhs.state.activityState == rhs.state.activityState
            && lhs.state.labStyle == rhs.state.labStyle
    }

    var body: some View {
        GeometryReader { geometry in
            IslandProgressLayout(state: state, reduceMotion: true, characterLimit: settings.characterLimit)
                .row(step, width: max(1, geometry.size.width), size: settings.font, height: settings.rowHeight,
                     rows: 1, current: age == 0 && !CodegActivityState.isTerminal(state.activityState), ink: palette.text,
                     highlight: palette.appearance == .paper ? Color(hex: 0xA94312) : .orange)
        }
        .frame(height: settings.rowHeight).opacity(max(0.70, IslandStep.opacity(age: age)))
        .contentShape(Rectangle())
    }
}
