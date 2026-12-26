import SwiftUI

extension EnvironmentValues {
    @Entry var executionPreview = false
}

struct AssistantWorkLine: View {
    let job: PADispatchInfo
    let fallback: String
    @ObservedObject var live: LiveBlocksStore
    let open: () -> Void
    @Environment(\.codegPalette) private var palette
    var body: some View {
        let step = ActivityPreview.steps(in: Array(live.blocks.suffix(4))).last
        Button(action: open) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini).tint(palette.accent)
                Text(verbatim: job.title).lineLimit(1).truncationMode(.tail)
                Text(verbatim: step.map { "\($0.label) · \($0.text)" } ?? fallback)
                    .lineLimit(1).foregroundStyle(palette.textSecondary)
                Image(systemName: "chevron.right").font(.caption2)
            }.font(CodegTheme.caption).foregroundStyle(palette.text).frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityHint("查看执行会话")
    }
}

struct ExecutionTimeline: View {
    let turns: [MessageTurn]
    let running: Bool
    let started: Date?
    @ObservedObject var live: LiveBlocksStore
    @Environment(\.codegPalette) private var palette
    @State private var following = true
    @State private var bottomVisible = true
    @State private var files: [ToolFileDiff] = []

    // The history tail may already contain the current tools while the live stream is attached.
    static func history(_ turns: [MessageTurn], live: [LiveBlock]) -> [MessageTurn] {
        let ids = Set(live.compactMap { block -> String? in
            if case .toolCall(let tool) = block.kind { return tool.id }; return nil
        })
        guard !ids.isEmpty, let last = turns.last, last.role == "assistant",
              last.blocks.contains(where: { block in
                  if case .toolUse(let id?, _, _, _, _) = block { return ids.contains(id) }; return false
              }) else { return turns }
        return Array(turns.dropLast())
    }

    var body: some View {
        let blocks = running ? live.blocks : []
        let history = Self.history(turns, live: blocks)
        ScrollViewReader { proxy in
            GeometryReader { geo in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(history) { turn in
                            if turn.role == "user" {
                                let text = turn.blocks.compactMap { block -> String? in
                                    if case .text(let value) = block { return value }; return nil
                                }.joined(separator: "\n")
                                if !text.contains("<codeg-handoff ") { TurnView(turn: turn) }
                            } else { TurnView(turn: turn) }
                        }
                        if !blocks.isEmpty { LiveTurnView(live: live, isPrompting: true) }
                        if running {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small).tint(palette.accent)
                                Text(ActivityPreview.steps(in: Array(blocks.suffix(3))).last?.text ?? "正在执行…")
                                    .lineLimit(2).font(CodegTheme.caption).foregroundStyle(palette.textSecondary)
                            }
                        } else if history.isEmpty { Text("该会话暂无消息记录") }
                        Color.clear.frame(height: 1).id("execution-bottom")
                            .onGeometryChange(for: Bool.self) { $0.frame(in: .named("execution-scroll")).maxY < geo.size.height + 36 }
                            action: { bottomVisible = $0 }
                            .onDisappear { bottomVisible = false }
                    }.padding(14)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                        if following { proxy.scrollTo("execution-bottom", anchor: .bottom) }
                    }
                }
                .coordinateSpace(name: "execution-scroll")
                .defaultScrollAnchor(.bottom)
                .simultaneousGesture(DragGesture(minimumDistance: 6).onChanged { value in
                    if value.translation.height > 0 { following = false }
                }.onEnded { value in
                    if value.translation.height < 0 && bottomVisible { following = true }
                })
                .overlay(alignment: .bottomTrailing) {
                    if !following {
                        Button { following = true; proxy.scrollTo("execution-bottom", anchor: .bottom) } label: {
                            Image(systemName: "arrow.down").frame(width: 40, height: 40).background(.regularMaterial, in: Circle())
                        }.accessibilityLabel("回到最新一步").padding()
                    }
                }
            }
        }
        .environment(\.executionPreview, true)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 14) {
                Text(running ? "运行中" : "已结束").foregroundStyle(running ? palette.accent : palette.textSecondary)
                if running, let started { Text(started, style: .timer).monospacedDigit().fixedSize() }
                else if let ms = turns.last?.durationMs { Text(CodegDurationFormatter.format(ms: ms)) }
                if !files.isEmpty {
                    Label("\(files.count) 个文件", systemImage: "doc.badge.plus")
                    Text("+\(files.reduce(0) { $0 + $1.additions })").foregroundStyle(.green)
                    Text("−\(files.reduce(0) { $0 + $1.deletions })").foregroundStyle(.red)
                }
            }.font(CodegTheme.caption).foregroundStyle(palette.textSecondary)
            .frame(maxWidth: .infinity, minHeight: 38).background(palette.background)
        }
        .task(id: "\(turns.last?.id ?? ""):\(turns.last?.blocks.count ?? 0):\(blocks.count):\(running)") {
            var source = history.last(where: { $0.role == "assistant" })?.blocks ?? []
            if !blocks.isEmpty {
                source = blocks.flatMap { block -> [ContentBlock] in
                    guard case .toolCall(let tool) = block.kind else { return [] }
                    return [.toolUse(id: tool.id, name: tool.title, inputPreview: tool.rawInput, status: tool.status),
                            .toolResult(id: tool.id, outputPreview: tool.rawOutput ?? tool.content, isError: tool.isError)]
                }
            }
            let prepared = await PreparedAssistant.load(source)
            if !Task.isCancelled { files = prepared.changedFiles }
        }
    }
}
