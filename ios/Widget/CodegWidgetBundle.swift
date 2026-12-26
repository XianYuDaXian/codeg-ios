import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct CodegWidgetBundle: WidgetBundle {
    var body: some Widget {
        CodegLiveActivityWidget()
    }
}

struct CodegLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CodegActivityAttributes.self) { context in
            lockScreen(context)
                .activityBackgroundTint(Color(red: 0.08, green: 0.08, blue: 0.09))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(context.attributes.destination(for: context.state))
        } dynamicIsland: { context in
            IslandLabReceipt.island.record(context.attributes)
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        ActivityAgentMark(state: state, size: state.labStyle?.icon ?? 19)
                        Text(shortAgentLabel(state.agentName))
                            .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.leading, 12)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    activityStatus(context).padding(.trailing, 12)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    activityBody(context, height: 100, expanded: true)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 3)
                }
            } compactLeading: {
                ActivityAgentMark(state: state, size: 18)
            } compactTrailing: {
                PhaseBadge(state: state, compact: true)
            } minimal: {
                ActivityAgentMark(state: state, size: 19)
            }
            .contentMargins(.horizontal, 16, for: .expanded)
            .keylineTint(accentColor(for: state.activityState))
            .widgetURL(context.attributes.destination(for: context.state))
        }
    }

    private func lockScreen(_ context: ActivityViewContext<CodegActivityAttributes>) -> some View {
        IslandLabReceipt.lock.record(context.attributes)
        let state = context.state
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 9) {
                ActivityAgentMark(state: state, size: state.labStyle?.icon ?? 23)
                Text(state.sessionTitle.isEmpty ? "Codeg" : state.sessionTitle)
                    .foregroundStyle(.white).font(.system(size: 15, weight: .semibold))
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                activityStatus(context).layoutPriority(1)
            }
            activityBody(context, height: 114)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func activityStatus(_ context: ActivityViewContext<CodegActivityAttributes>) -> some View {
        let state = context.state
        return HStack(spacing: 6) {
            if isLive(state.activityState) {
                Text(timerStartDate(state.startedAt > 0 ? state.startedAt : state.updatedAt), style: .timer)
                    .monospacedDigit().multilineTextAlignment(.trailing)
                    .frame(width: 44).foregroundStyle(.white.opacity(0.8))
            }
            PhaseBadge(state: state, compact: false)
        }
        .font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
    }

    private func activityBody(_ context: ActivityViewContext<CodegActivityAttributes>, height: CGFloat, expanded: Bool = false) -> some View {
        let state = context.state
        let actions = state.actions
        return Group {
            if !actions.isEmpty, let request = state.pendingRequestId {
                let split = actions.count > 3 || (actions.count == 3 && state.compactPhase == "提问")
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: state.displayText)
                        .font(.system(size: 14, weight: .medium))
                        .lineLimit(split ? (height >= 114 ? 2 : 1) : 3).minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    if split {
                        buttons(Array(actions.prefix(2)), request, context)
                        buttons(Array(actions.dropFirst(2)), request, context)
                    } else {
                        buttons(actions, request, context)
                    }
                }
                .foregroundStyle(.white).padding(.horizontal, 5)
            } else if state.activityState == CodegActivityState.waiting {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: state.displayText)
                        .font(.system(size: 14, weight: .medium)).lineLimit(3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    Label("点按进入会话处理", systemImage: "arrow.up.right.circle")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.orange)
                }
                .foregroundStyle(.white).padding(.horizontal, 5)
            } else {
                IslandProgress(state: state, expanded: expanded)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
    }

    private func buttons(_ actions: [IslandAction], _ request: String,
                         _ context: ActivityViewContext<CodegActivityAttributes>) -> some View {
        let attrs = context.attributes
        let connection = context.state.connectionId ?? attrs.sessionId
        return HStack(spacing: 7) {
            ForEach(actions.indices, id: \.self) { index in
                switch actions[index] {
                case .permission(let title, let id):
                    Button(intent: CodegQuickPermissionIntent(serverId: attrs.serverId, connectionId: connection,
                                                             requestId: request, optionId: id)) {
                        IslandPill(title: title, tint: id == context.state.pendingDenyOptionId ? .red :
                                    (id == context.state.pendingAllowOptionId ? .orange : .white))
                    }
                case .choice(let title, let option):
                    Button(intent: IslandActionIntent(attrs, connection, String(option), request)) {
                        IslandPill(title: title, tint: .white)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .frame(height: actions.count == 3 ? 38 : 35)
    }

    private func shortAgentLabel(_ raw: String) -> String {
        let trimmed = CodegActivityAttributes.badgeName(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()
        if lower.contains("claude") { return "Claude" }
        if lower.contains("codex") { return "Codex" }
        if lower.contains("gemini") { return "Gemini" }
        if lower.contains("opencode") { return "OpenCode" }
        if lower.contains("grok") { return "Grok" }
        if lower.contains("个人助手") || lower.contains("personal") { return "助手" }
        return trimmed.count <= 8 ? trimmed : String(trimmed.prefix(7)) + "…"
    }

    private func isLive(_ state: String) -> Bool {
        state == CodegActivityState.running || state == CodegActivityState.waiting
    }

    private func accentColor(for state: String) -> Color {
        switch state {
        case CodegActivityState.waiting: return Color(red: 0.96, green: 0.65, blue: 0.14)
        case CodegActivityState.completed: return Color(red: 0.20, green: 0.78, blue: 0.35)
        case CodegActivityState.failed: return Color(red: 1.0, green: 0.27, blue: 0.23)
        case CodegActivityState.cancelled: return Color.gray
        default: return Color(red: 0.88, green: 0.48, blue: 0.32)
        }
    }

    private func timerStartDate(_ startedAtMs: Double) -> Date {
        let start = Date(timeIntervalSince1970: startedAtMs / 1000)
        return min(start, Date())
    }
}

private struct ActivityAgentMark: View {
    let state: CodegActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        DesktopAgentIcon(agent: state.agentType ?? (state.agentName.isEmpty ? "Codeg" : state.agentName), size: size)
            .foregroundStyle(.white)
    }
}

private struct IslandPill: View {
    let title: String
    let tint: Color

    var body: some View {
        Text(verbatim: title)
            .font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
            .foregroundStyle(tint).padding(.horizontal, 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(tint.opacity(0.16), in: Capsule()).contentShape(Capsule())
    }
}

private struct PhaseBadge: View {
    let state: CodegActivityAttributes.ContentState
    let compact: Bool
    private var style: (String, Color) {
        switch state.compactPhase {
        case "读取": return ("doc.text", .blue)
        case "编辑": return ("pencil", .purple)
        case "搜索": return ("magnifyingglass", .cyan)
        case "压缩": return ("archivebox", .teal)
        case "计划": return ("checklist", .purple)
        case "提问": return ("questionmark.circle", .purple)
        case "权限": return ("checkmark.shield", .orange)
        case "思考": return ("sun.max", .yellow)
        case "回复": return ("ellipsis.message", .cyan)
        case "已完成": return ("checkmark.circle", .green)
        case "失败": return ("exclamationmark.circle", .red)
        default: return ("terminal", .orange)
        }
    }
    var body: some View {
        let label = state.compactPhase == "命令" ? "工具" : state.compactPhase
        HStack(spacing: 4) {
            Image(systemName: style.0).foregroundStyle(style.1)
            Text(label).foregroundStyle(compact ? .white : style.1)
        }
        .font(.system(size: compact ? 11 : 12, weight: .medium)).lineLimit(1)
        .padding(.horizontal, compact ? 0 : 7).padding(.vertical, compact ? 0 : 3)
        .background(style.1.opacity(compact ? 0 : 0.14), in: Capsule())
    }
}
