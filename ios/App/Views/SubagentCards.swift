import SwiftUI

struct SubagentCards: View {
    @ObservedObject var session: ChatSession
    @Environment(\.codegPalette) private var palette
    let onOpenConversation: ((Int) -> Void)?
    let onClose: () -> Void
    @State private var selected: SubagentItem?

    var body: some View {
        let children = SubagentItem.newestFirst(session.visibleSubagents)
        Group {
            if children.isEmpty {
                ContentUnavailableView("暂无子会话", systemImage: "square.stack.3d.up",
                                       description: Text("当前会话委派的任务会显示在这里。"))
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(children) { item in
                            SubagentCard(item: item, session: session) {
                                if let id = item.childConversationId, let onOpenConversation {
                                    onOpenConversation(id)
                                    onClose()
                                } else { selected = item }
                            }
                        }
                    }
                    .padding(14)
                }
                .refreshable { await session.refreshChildConversations() }
            }
        }
        .task(id: session.conversationId) {
            while !Task.isCancelled {
                await session.refreshChildConversations()
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
        .sheet(item: $selected) { item in
            if let id = item.childSessionId, session.supportsNativeChildren {
                ChildTranscriptSheet(session: session, childId: id)
            } else {
                NavigationStack {
                    ScrollView {
                        let current = session.visibleSubagents.first { $0.id == item.id } ?? item
                        VStack(alignment: .leading, spacing: 14) {
                            if let prompt = current.prompt { UserBubble(text: prompt) }
                            if !current.thinkingText.isEmpty {
                                ThinkingBlock(text: current.thinkingText, isStreaming: current.isRunning)
                            }
                            if !current.outputText.isEmpty {
                                MarkdownText(current.outputText, isStreaming: current.isRunning)
                            } else { Text(current.statusLabel).foregroundStyle(palette.textSecondary) }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding()
                    }
                    .navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { selected = nil } } }
                }
            }
        }
    }
}

private struct SubagentCard: View {
    let item: SubagentItem
    let session: ChatSession
    let open: () -> Void
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var expanded = false
    @State private var excerpt = ""
    @State private var loading = false

    private var tint: Color {
        switch SubagentItem.normalizedStatus(item.status) {
        case "running", "queued": return palette.accent
        case "completed": return palette.success
        case "pending_review", "waiting": return palette.warning
        case "failed": return palette.destructive
        default: return palette.textSecondary
        }
    }

    private var latest: String {
        if let id = item.childConversationId,
           let live = model.liveSessions.first(where: { $0.serverId == session.serverId && $0.conversationId == id }) {
            return live.state.displayText
        }
        if !excerpt.isEmpty { return excerpt }
        if !item.outputText.isEmpty { return item.outputText }
        return item.thinkingText
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(verbatim: item.title).font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.text).lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 5) {
                            Circle().fill(tint).frame(width: 6, height: 6)
                            Text(item.statusLabel).font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(tint).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(tint.opacity(0.12), in: Capsule()).fixedSize()
                    }
                    HStack(spacing: 6) {
                        DesktopAgentIcon(agent: item.agentName.lowercased(), size: 14)
                        Text(item.agentName).lineLimit(1)
                        if let id = item.childConversationId { Text("#\(id)").monospacedDigit() }
                        Spacer()
                        if let date = item.activityDate {
                            Text(date, format: .dateTime.month(.defaultDigits).day().hour().minute()).monospacedDigit()
                        }
                    }.font(.caption).foregroundStyle(palette.textSecondary)
                    if expanded {
                        VStack(alignment: .leading, spacing: 6) {
                            if let task = item.prompt, !task.isEmpty {
                                Text(verbatim: CodegPlainText.cleanSummary(task, maxChars: 120)).lineLimit(2)
                            }
                            if !latest.isEmpty {
                                Text(verbatim: CodegPlainText.cleanSummary(latest, maxChars: 220)).lineLimit(4)
                            } else if loading { ProgressView().controlSize(.small) }
                            else { Text(item.isRunning ? "等待子会话输出…" : "暂无输出") }
                        }
                        .font(.system(size: 13)).foregroundStyle(palette.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(reduced ? .opacity : .move(edge: .top).combined(with: .opacity))
                    }
                }.padding(14).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("打开子会话")
            Divider().overlay(palette.border).padding(.horizontal, 14)
            Button {
                withAnimation(reduced ? .linear(duration: 0.1) : .spring(duration: 0.26, bounce: 0.08)) {
                    expanded.toggle()
                }
            } label: {
                Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(palette.textSecondary)
                    .rotationEffect(.degrees(expanded ? 180 : 0))
                    .frame(maxWidth: .infinity, minHeight: 38).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(expanded ? "收起预览" : "展开预览")
        }
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.6))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .task(id: expanded ? item.activityDate?.description ?? item.status : nil) {
            guard expanded, let id = item.childConversationId else { return }
            loading = true
            defer { loading = false }
            let response = try? await session.client.getFolderConversation(conversationId: id, tailTurns: 4)
            guard !Task.isCancelled, let response else { return }
            excerpt = response.turns.reversed().compactMap { turn -> String? in
                guard turn.role == "assistant" else { return nil }
                let text = assistantPlainText(turn.blocks)
                return text.isEmpty ? nil : CodegPlainText.cleanSummary(text, maxChars: 220)
            }.first ?? ""
        }
    }
}
