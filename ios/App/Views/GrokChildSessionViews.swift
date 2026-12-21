import SwiftUI

private struct ChildRoute: Identifiable {
    let id: String
}

private struct ChildAccess {
    let byTool: [String: String]
    let open: (String) -> Void
}

private enum ChildAccessKey: EnvironmentKey {
    static let defaultValue: ChildAccess? = nil
}

private extension EnvironmentValues {
    var childAccess: ChildAccess? {
        get { self[ChildAccessKey.self] }
        set { self[ChildAccessKey.self] = newValue }
    }
}

// Host above the timeline so the sheet survives a live tool becoming a history row.
struct GrokChildHost: ViewModifier {
    @ObservedObject var session: ChatSession
    @State private var selection: ChildRoute?

    func body(content: Content) -> some View {
        let access = ChildAccess(byTool: session.childIndex.byTool) { selection = ChildRoute(id: $0) }
        content
            .environment(\.childAccess, session.agentType == "grok" ? access : nil)
            .sheet(item: $selection) { route in
                ChildTranscriptSheet(session: session, childId: route.id)
            }
    }
}

struct GrokChildToolLink: View {
    @Environment(\.childAccess) private var access
    let tool: ToolPieceData

    var body: some View {
        if let access, let id = tool.childSessionId ?? tool.toolCallId.flatMap({ access.byTool[$0] }) {
            Button { access.open(id) } label: {
                Label("打开子会话", systemImage: "rectangle.stack")
                    .font(CodegTheme.caption.weight(.semibold))
                    .padding(.leading, 30)
                    .frame(minHeight: 32)
            }
            .buttonStyle(.borderless)
        }
    }
}

struct GrokChildStrip: View {
    @ObservedObject var session: ChatSession
    @Environment(\.childAccess) private var access
    @Environment(\.codegPalette) private var palette

    var body: some View {
        if let access {
            let children = session.visibleSubagents.filter { $0.childSessionId != nil }
            if !children.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(children) { child in
                            if let id = child.childSessionId {
                                Button { access.open(id) } label: {
                                    HStack(spacing: 6) {
                                        if child.isRunning {
                                            ProgressView().controlSize(.mini)
                                        } else {
                                            Image(systemName: "rectangle.stack")
                                        }
                                        Text("子会话 · \(child.title)").lineLimit(1)
                                        Image(systemName: "chevron.right")
                                    }
                                    .font(CodegTheme.caption.weight(.medium))
                                    .foregroundStyle(child.isRunning ? palette.accent : palette.text)
                                    .padding(.horizontal, 12)
                                    .frame(maxWidth: 255, minHeight: 36)
                                    .background(palette.elevated, in: Capsule())
                                }
                                .buttonStyle(CodegButtonStyle())
                            }
                        }
                    }
                }
            }
        }
    }
}

struct GrokChildPanelLink: View {
    @ObservedObject var session: ChatSession
    let childId: String
    var label: String = "进入子会话"
    @Environment(\.codegPalette) private var palette
    @State private var selection: ChildRoute?

    var body: some View {
        Button { selection = ChildRoute(id: childId) } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 13.5, weight: .semibold))
                Text(label)
                    .font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(palette.accentForeground)
            .frame(maxWidth: .infinity, minHeight: 42)
            .background(palette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(CodegButtonStyle())
        .sheet(item: $selection) { route in
            ChildTranscriptSheet(session: session, childId: route.id)
        }
    }
}

private struct ChildTranscriptSheet: View {
    @ObservedObject var session: ChatSession
    let childId: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.codegPalette) private var palette
    @State private var turns: [MessageTurn]?
    @State private var failed = false
    @State private var stopping = false
    @State private var stopFailed = false
    @State private var reload = 0

    var body: some View {
        let item = session.visibleSubagents.first { $0.childSessionId == childId }
        let live = item?.isRunning == true
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    Text(item?.title ?? "Grok 子会话").font(.headline)
                    Text(childId).font(CodegTheme.code).foregroundStyle(palette.textSecondary)
                        .textSelection(.enabled)
                    if live { ProgressView("子会话运行中…").controlSize(.small) }
                    if stopFailed { Text("停止失败，请重试").foregroundStyle(palette.destructive) }
                    Divider()
                    if let turns, !turns.isEmpty {
                        ForEach(turns) { turn in TurnView(turn: turn) }
                    } else if failed {
                        ContentUnavailableView("暂时无法读取子会话", systemImage: "exclamationmark.triangle")
                    } else if turns != nil {
                        ContentUnavailableView("子会话暂无消息", systemImage: "bubble.left")
                    } else {
                        ProgressView("正在读取子会话…")
                    }
                    if failed {
                        Button("重新加载") { reload += 1 }
                    }
                }
                .padding(16)
            }
            .background(palette.background)
            .navigationTitle("子会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if let taskId = item?.stopTaskId {
                        Button("停止", role: .destructive) {
                            stopping = true
                            Task {
                                let stopped = await session.stopAsyncTask(taskId: taskId)
                                stopFailed = !stopped
                                stopping = false
                            }
                        }.disabled(stopping)
                    }
                    Button("刷新", systemImage: "arrow.clockwise") { reload += 1 }
                }
            }
        }
        .environment(\.childAccess, nil)
        .task(id: "\(childId):\(live):\(reload)") {
            repeat {
                do {
                    let next = try await session.loadGrokChildTurns(sessionId: childId)
                    guard !Task.isCancelled else { return }
                    turns = next
                    failed = false
                } catch {
                    guard !Task.isCancelled else { return }
                    failed = true
                }
                guard live else { return }
                try? await Task.sleep(for: .seconds(2))
            } while !Task.isCancelled
        }
    }
}
