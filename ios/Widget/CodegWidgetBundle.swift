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
                .widgetURL(link(for: context))
        } dynamicIsland: { context in
            let state = context.state
            let timerOrigin = state.startedAt > 0 ? state.startedAt : state.updatedAt
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        ActivityAgentMark(state: state, size: state.labStyle?.icon ?? 19)
                        Text(shortAgentLabel(state.agentName))
                            .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.leading, 5)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    activityStatus(context).padding(.trailing, 5)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(state.sessionTitle.isEmpty ? "Codeg" : state.sessionTitle)
                            .font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            .foregroundStyle(.white)
                        ActivityLines(state: state).id(state.updatedAt)
                        expandedActionBar(context: context).layoutPriority(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 5)
                    .padding(.top, 2)
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    ActivityAgentMark(state: state, size: 17)
                    if isLive(state.activityState) {
                        Text(state.compactPhase).font(.system(size: 11, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(.white)
                    }
                }
            } compactTrailing: {
                if isLive(state.activityState) {
                    Text(timerStartDate(timerOrigin), style: .timer)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 46)
                } else {
                    Text(context.isStale ? "待同步" : CodegActivityState.compact(for: state.activityState))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accentColor(for: state.activityState))
                }
            } minimal: {
                ActivityAgentMark(state: state, size: 19)
            }
            .keylineTint(accentColor(for: state.activityState))
            .widgetURL(link(for: context))
        }
    }

    private func lockScreen(_ context: ActivityViewContext<CodegActivityAttributes>) -> some View {
        let state = context.state
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                ActivityAgentMark(state: state, size: state.labStyle?.icon ?? 23)
                Text(state.sessionTitle.isEmpty ? "Codeg" : state.sessionTitle)
                    .foregroundStyle(.white).font(.system(size: 15, weight: .semibold))
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                activityStatus(context).layoutPriority(1)
            }
            ActivityLines(state: state).id(state.updatedAt)
            expandedActionBar(context: context)
        }
        .padding(.horizontal, 15).padding(.vertical, 12)
    }

    private func activityStatus(_ context: ActivityViewContext<CodegActivityAttributes>) -> some View {
        let state = context.state
        return HStack(spacing: 6) {
            if isLive(state.activityState) {
                Text(timerStartDate(state.startedAt > 0 ? state.startedAt : state.updatedAt), style: .timer)
                    .monospacedDigit().multilineTextAlignment(.trailing)
                    .frame(width: 54).foregroundStyle(.white.opacity(0.8))
            }
            let tint = state.isRecordingVoice ? Color.red : accentColor(for: state.activityState)
            Text(context.isStale && isLive(state.activityState) ? "待同步" : state.compactPhase)
                .foregroundStyle(tint)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(tint.opacity(0.15), in: Capsule())
        }
        .font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
    }

    @ViewBuilder
    private func expandedActionBar(context: ActivityViewContext<CodegActivityAttributes>) -> some View {
        let state = context.state
        let attrs = context.attributes
        let isPersonalAgent = attrs.sessionId.hasPrefix("pa:")
            || state.agentName == "个人助手"
            || state.agentName == "助手"

        HStack(spacing: 10) {
            if attrs.sessionId == "island-lab" {
                Button(intent: IslandLabIntent(stop: false)) {
                    Text(state.promptSuggestion ?? "重播测试").lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 36).background(.blue.opacity(0.35), in: Capsule())
                }.buttonStyle(.plain)
                Button(intent: IslandLabIntent(stop: true)) {
                    Text("结束测试").frame(maxWidth: .infinity, minHeight: 36).background(.red.opacity(0.24), in: Capsule())
                }.buttonStyle(.plain)
            } else if state.activityState == CodegActivityState.waiting,
               let cid = state.connectionId,
               let reqId = state.pendingRequestId,
               let allowId = state.pendingAllowOptionId {
                Button(intent: CodegQuickPermissionIntent(
                    serverId: attrs.serverId,
                    connectionId: cid,
                    requestId: reqId,
                    optionId: allowId
                )) {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                        Text("允许")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
                    .background(Color(red: 0.88, green: 0.48, blue: 0.32), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                if let denyId = state.pendingDenyOptionId {
                    Button(intent: CodegQuickPermissionIntent(
                        serverId: attrs.serverId,
                        connectionId: cid,
                        requestId: reqId,
                        optionId: denyId
                    )) {
                        HStack(spacing: 5) {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                            Text("拒绝")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
                        .background(.white.opacity(0.16), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else if isLive(state.activityState), !isPersonalAgent {
                let token = state.connectionId.flatMap { $0.isEmpty ? nil : $0 } ?? attrs.sessionId
                Button(intent: CodegQuickCancelIntent(serverId: attrs.serverId, connectionId: token)) {
                    Label("终止", systemImage: "stop.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 1, green: 0.45, blue: 0.43))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(Color.red.opacity(0.18), in: Capsule())
                }
                .buttonStyle(.plain)
            } else if state.activityState == CodegActivityState.completed, !isPersonalAgent {
                if let suggestion = state.usableSuggestion, let connection = state.connectionId {
                    Button(intent: CodegQuickContinueIntent(serverId: attrs.serverId, sessionId: attrs.sessionId,
                                                           connectionId: connection, promptText: suggestion)) {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.circle.fill")
                            Text(suggestion).lineLimit(1)
                        }
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 36)
                        .background(Color.blue.opacity(0.36), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("使用建议：\(suggestion)")
                } else {
                    Text("暂无建议").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(.white.opacity(0.08), in: Capsule())
                }
            }
            if attrs.sessionId != "island-lab" {
                voiceJumpLink(context: context, label: "语音")
                    .frame(minWidth: 70)
            }
        }
        .frame(height: 36)
    }

    /// Symmetric pill Link that opens the App straight into the target conversation/assistant and auto-starts voice recording.
    @ViewBuilder
    private func voiceJumpLink(
        context: ActivityViewContext<CodegActivityAttributes>,
        label: String
    ) -> some View {
        if let dest = link(for: context, action: "voice") {
            Link(destination: dest) {
                HStack(spacing: 6) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(label)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
                .background(Color.white.opacity(0.16), in: Capsule())
                .contentShape(Capsule())
            }
        }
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

    private func link(
        for context: ActivityViewContext<CodegActivityAttributes>,
        action: String? = nil
    ) -> URL? {
        guard context.attributes.sessionId != "island-lab" else { return nil }
        return CodegActivityLink.url(
            sessionId: context.attributes.sessionId,
            serverId: context.attributes.serverId,
            turnId: context.state.turnId,
            action: action
        )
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
            .overlay(alignment: .bottomTrailing) {
                if state.isRecordingVoice {
                    Circle().fill(.red).frame(width: 6, height: 6)
                }
            }
    }
}

private struct ActivityLines: View {
    let state: CodegActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let pending = state.pendingActionTitle, !pending.isEmpty {
                line("确认", pending)
            } else if let command = state.commandDescription, !command.isEmpty {
                line("命令", command)
            }
            if !state.summaryText.isEmpty {
                line(state.isRecordingVoice ? "语音" : (state.phaseLabel.contains("思考") ? "思考" : "回复"), state.summaryText)
            } else if state.commandDescription == nil && state.pendingActionTitle == nil {
                Text(state.phaseLabel.isEmpty ? CodegActivityState.title(for: state.activityState) : state.phaseLabel)
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ label: String, _ text: String) -> some View {
        HStack(spacing: 7) {
            Text(label).foregroundStyle(.white.opacity(0.55)).layoutPriority(1)
            Text(verbatim: text).foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .clipped()
                .mask(LinearGradient(stops: [.init(color: .white, location: state.labStyle?.fade ?? 0.8), .init(color: .clear, location: 1)],
                                     startPoint: .leading, endPoint: .trailing))
        }
        .font(.system(size: state.labStyle?.font ?? 12)).lineLimit(1).frame(height: (state.labStyle?.font ?? 12) + 4)
    }
}
