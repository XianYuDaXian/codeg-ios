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
                    VStack(alignment: .leading, spacing: 5) {
                        Text(state.sessionTitle.isEmpty ? "Codeg" : state.sessionTitle)
                            .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            .foregroundStyle(.white.opacity(0.75))
                        ViewThatFits(in: .vertical) {
                            IslandPreviewText(state: state, lines: 3)
                            IslandPreviewText(state: state, lines: 2)
                            IslandPreviewText(state: state, lines: 1)
                        }
                        expandedActionBar(context: context).layoutPriority(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 2)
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
            .contentMargins(.horizontal, 10, for: .expanded)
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
            } else if !isPersonalAgent {
                let cid = state.connectionId ?? ""
                let question = state.compactPhase == "提问" ? (state.pendingRequestId ?? "") : ""
                Button(intent: IslandComposeIntent(attrs.serverId, attrs.sessionId, cid, question)) {
                    HStack(spacing: 7) {
                        Image(systemName: "keyboard")
                        Text(question.isEmpty ? "输入…" : "回答…").lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "bell").font(.caption2)
                    }
                    .padding(.horizontal, 14).foregroundStyle(.white.opacity(0.85))
                    .frame(maxWidth: .infinity, minHeight: 42).background(.white.opacity(0.14), in: Capsule())
                    .contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityLabel("通知快捷回复")
                Button(intent: CodegQuickVoiceToggleIntent(serverId: attrs.serverId, sessionId: attrs.sessionId, connectionId: cid)) {
                    Image(systemName: state.isRecordingVoice ? "waveform" : "mic.fill")
                        .font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 46, height: 42)
                        .background(state.isRecordingVoice ? Color.red : Color.white.opacity(0.17), in: Capsule())
                        .contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityLabel(state.isRecordingVoice ? "结束录音并发送" : "语音输入")
                if isLive(state.activityState) {
                    Button(intent: CodegQuickCancelIntent(serverId: attrs.serverId, connectionId: cid.isEmpty ? attrs.sessionId : cid)) {
                        Image(systemName: "stop.fill").foregroundStyle(.red).frame(width: 46, height: 42)
                            .background(Color.red.opacity(0.2), in: Capsule()).contentShape(Capsule())
                    }.buttonStyle(.plain).accessibilityLabel("停止生成")
                } else if let suggestion = state.usableSuggestion, !cid.isEmpty {
                    Button(intent: CodegQuickContinueIntent(serverId: attrs.serverId, sessionId: attrs.sessionId,
                                                           connectionId: cid, promptText: suggestion)) {
                        Text(suggestion).font(.caption).lineLimit(1).foregroundStyle(.white)
                            .padding(.horizontal, 8).frame(maxWidth: 112, minHeight: 42)
                            .background(Color.blue.opacity(0.35), in: Capsule())
                    }.buttonStyle(.plain)
                }
            } else if let url = link(for: context, action: "voice") {
                Link("助手语音", destination: url).frame(maxWidth: .infinity, minHeight: 40)
            }
        }
        .frame(height: 42)
        .padding(.horizontal, 3)
    }

    private func shortAgentLabel    private func shortAgentLabel(_ raw: String) -> String {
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

private struct IslandPreviewText: View {
    let state: CodegActivityAttributes.ContentState
    let lines: Int
    var body: some View {
        let fallback = state.summaryText.isEmpty ? state.phaseLabel : state.summaryText
        let text = state.isRecordingVoice ? fallback : (state.pendingActionTitle ?? state.commandDescription ?? fallback)
        Text(verbatim: text).font(.system(size: 13)).foregroundStyle(.white)
            .lineLimit(lines, reservesSpace: true).truncationMode(state.isRecordingVoice ? .head : .tail)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
