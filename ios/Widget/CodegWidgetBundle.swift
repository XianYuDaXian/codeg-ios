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
            CodegLockScreenView(context: context)
                .activityBackgroundTint(Color(red: 0.08, green: 0.08, blue: 0.09))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(link(for: context))
        } dynamicIsland: { context in
            let state = context.state
            let timerOrigin = state.startedAt > 0 ? state.startedAt : state.updatedAt
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(state.isRecordingVoice ? Color.red : accentColor(for: state.activityState))
                            .frame(width: 7, height: 7)
                        Text(state.sessionTitle.isEmpty ? "Codeg" : state.sessionTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(maxWidth: 150, alignment: .leading)
                            .clipped()
                            .mask(trailingFadeMask)
                    }
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 6) {
                        if !state.agentName.isEmpty {
                            Text(state.agentName)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white.opacity(0.76))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(maxWidth: 74, alignment: .leading)
                                .clipped()
                                .mask(trailingFadeMask)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.white.opacity(0.11), in: Capsule())
                        }
                        if isLive(state.activityState) && !context.isStale {
                            Text(timerStartDate(timerOrigin), style: .timer)
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.white.opacity(0.9))
                                .multilineTextAlignment(.trailing)
                                .fixedSize(horizontal: true, vertical: false)
                        } else {
                            Text(CodegActivityState.compact(for: state.activityState))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(accentColor(for: state.activityState))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .padding(.trailing, 4)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(phaseHeadline(context: context))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(state.isRecordingVoice ? Color.red : accentColor(for: state.activityState))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .clipped()
                                .mask(trailingFadeMask)
                            let bodyText = summaryBody(context: context)
                            if !bodyText.isEmpty {
                                Text(bodyText)
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.88))
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .mask(bottomTrailingFadeMask)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        expandedActionBar(context: context)
                    }
                    .padding(.horizontal, 2)
                    .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: state.isRecordingVoice ? "waveform" : CodegActivityState.symbol(for: state.activityState))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(state.isRecordingVoice ? Color.red : accentColor(for: state.activityState))
            } compactTrailing: {
                if isLive(state.activityState) && !context.isStale {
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
                Image(systemName: state.isRecordingVoice ? "waveform" : (context.isStale ? "clock" : CodegActivityState.symbol(for: state.activityState)))
                    .foregroundStyle(state.isRecordingVoice ? Color.red : accentColor(for: state.activityState))
            }
            .widgetURL(link(for: context))
        }
    }

    private var trailingFadeMask: some View {
        LinearGradient(
            stops: [
                .init(color: .black, location: 0.0),
                .init(color: .black, location: 0.84),
                .init(color: .clear, location: 1.0),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private var bottomTrailingFadeMask: some View {
        LinearGradient(
            stops: [
                .init(color: .black, location: 0.0),
                .init(color: .black, location: 0.78),
                .init(color: .black.opacity(0.35), location: 1.0),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    @ViewBuilder
    private func expandedActionBar(context: ActivityViewContext<CodegActivityAttributes>) -> some View {
        let state = context.state
        let attrs = context.attributes

        HStack(spacing: 8) {
            if state.activityState == CodegActivityState.waiting,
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
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(Color(red: 0.88, green: 0.48, blue: 0.32), in: Capsule())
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
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else if state.activityState == CodegActivityState.running {
                if let cid = state.connectionId, !cid.isEmpty {
                    Button(intent: CodegQuickCancelIntent(serverId: attrs.serverId, connectionId: cid)) {
                        HStack(spacing: 5) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 11, weight: .bold))
                            Text("停止")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(Color(red: 1.0, green: 0.38, blue: 0.35))
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(Color.red.opacity(0.2), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                splitInputVoiceCapsule(context: context)
            } else {
                if let cid = state.connectionId, !cid.isEmpty {
                    Button(intent: CodegQuickContinueIntent(
                        serverId: attrs.serverId,
                        sessionId: attrs.sessionId,
                        connectionId: cid,
                        promptText: "继续"
                    )) {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.forward")
                                .font(.system(size: 11, weight: .bold))
                            Text("继续")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(Color(red: 0.88, green: 0.48, blue: 0.32), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                splitInputVoiceCapsule(context: context)
            }
        }
        .frame(height: 34)
    }

    /// Unified icon-only fixed-size capsule split left/right:
    /// - Left: Keyboard (opens focused composer)
    /// - Right: Background Voice Toggle (LiveActivityIntent — records & sends in background without opening App)
    private func splitInputVoiceCapsule(context: ActivityViewContext<CodegActivityAttributes>) -> some View {
        let state = context.state
        let attrs = context.attributes
        let cid = state.connectionId ?? ""
        return HStack(spacing: 0) {
            if let composeURL = link(for: context, action: "compose") {
                Link(destination: composeURL) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 51, height: 34)
                        .contentShape(Rectangle())
                }
            }
            Rectangle()
                .fill(.white.opacity(0.22))
                .frame(width: 0.5, height: 16)
            Button(intent: CodegQuickVoiceToggleIntent(
                serverId: attrs.serverId,
                sessionId: attrs.sessionId,
                connectionId: cid
            )) {
                Image(systemName: state.isRecordingVoice ? "stop.fill" : "mic.fill")
                    .font(.system(size: state.isRecordingVoice ? 12 : 14, weight: .semibold))
                    .foregroundStyle(state.isRecordingVoice ? Color(red: 1.0, green: 0.34, blue: 0.32) : .white)
                    .frame(width: 51, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: 104, height: 34)
        .background(
            Capsule().fill(state.isRecordingVoice ? Color.red.opacity(0.24) : Color.white.opacity(0.15))
        )
    }

    private func link(
        for context: ActivityViewContext<CodegActivityAttributes>,
        action: String? = nil
    ) -> URL? {
        CodegActivityLink.url(
            sessionId: context.attributes.sessionId,
            serverId: context.attributes.serverId,
            turnId: context.state.turnId,
            action: action
        )
    }

    private func isLive(_ state: String) -> Bool {
        state == CodegActivityState.running || state == CodegActivityState.waiting
    }

    private func phaseHeadline(context: ActivityViewContext<CodegActivityAttributes>) -> String {
        if context.state.isRecordingVoice {
            return "正在后台语音输入 · 再次点击停止并发送"
        }
        if context.isStale {
            return "连接已暂停 · 点击打开刷新"
        }
        if !context.state.phaseLabel.isEmpty {
            return context.state.phaseLabel
        }
        return CodegActivityState.title(for: context.state.activityState)
    }

    private func summaryBody(context: ActivityViewContext<CodegActivityAttributes>) -> String {
        if let pending = context.state.pendingActionTitle, !pending.isEmpty {
            return "请求执行：\(pending)"
        }
        let text = context.state.summaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text }
        if context.state.isRecordingVoice { return "请说话…" }
        return ""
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

private struct CodegLockScreenView: View {
    let context: ActivityViewContext<CodegActivityAttributes>

    var body: some View {
        let state = context.state
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: state.isRecordingVoice ? "waveform" : CodegActivityState.symbol(for: state.activityState))
                    .foregroundStyle(state.isRecordingVoice ? Color.red : Color(red: 0.88, green: 0.48, blue: 0.32))
                Text(state.sessionTitle.isEmpty ? "Codeg" : state.sessionTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: 160, alignment: .leading)
                    .clipped()
                    .mask(
                        LinearGradient(
                            stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                Spacer(minLength: 4)
                if !state.agentName.isEmpty {
                    Text(state.agentName)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Text(state.isRecordingVoice ? "语音中" : (state.phaseLabel.isEmpty ? CodegActivityState.compact(for: state.activityState) : state.phaseLabel))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if !state.summaryText.isEmpty || state.pendingActionTitle != nil {
                Text(state.pendingActionTitle.map { "请求执行：\($0)" } ?? state.summaryText)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.84))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
    }
}
