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
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(accentColor(for: state.activityState))
                            .frame(width: 8, height: 8)
                        Text(state.sessionTitle.isEmpty ? "Codeg" : state.sessionTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .padding(.leading, 2)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 6) {
                        if !state.agentName.isEmpty {
                            Text(state.agentName)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white.opacity(0.75))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(.white.opacity(0.12), in: Capsule())
                        }
                        if isLive(state.activityState) && !context.isStale {
                            Text(timerInterval: timerRange(state.updatedAt), countsDown: false)
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.white.opacity(0.85))
                                .frame(minWidth: 36, alignment: .trailing)
                        } else {
                            Text(CodegActivityState.compact(for: state.activityState))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(accentColor(for: state.activityState))
                        }
                    }
                    .padding(.trailing, 2)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        // Thinking / tool / reply live summary
                        VStack(alignment: .leading, spacing: 3) {
                            Text(phaseHeadline(context: context))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(accentColor(for: state.activityState))
                            if !summaryBody(context: context).isEmpty {
                                Text(summaryBody(context: context))
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.88))
                                    .lineLimit(3)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        // Interactive quick controls right inside the island
                        expandedActionBar(context: context)
                    }
                    .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: CodegActivityState.symbol(for: state.activityState))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accentColor(for: state.activityState))
            } compactTrailing: {
                if isLive(state.activityState) && !context.isStale {
                    Text(timerInterval: timerRange(state.updatedAt), countsDown: false)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: 46)
                } else {
                    Text(context.isStale ? "待同步" : CodegActivityState.compact(for: state.activityState))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accentColor(for: state.activityState))
                }
            } minimal: {
                Image(systemName: context.isStale ? "clock" : CodegActivityState.symbol(for: state.activityState))
                    .foregroundStyle(accentColor(for: state.activityState))
            }
            .widgetURL(link(for: context))
        }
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
                    Label("允许", systemImage: "checkmark")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.88, green: 0.48, blue: 0.32))

                if let denyId = state.pendingDenyOptionId {
                    Button(intent: CodegQuickPermissionIntent(
                        serverId: attrs.serverId,
                        connectionId: cid,
                        requestId: reqId,
                        optionId: denyId
                    )) {
                        Label("拒绝", systemImage: "xmark")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.bordered)
                    .tint(.white.opacity(0.7))
                }
            } else if state.activityState == CodegActivityState.running {
                if let cid = state.connectionId, !cid.isEmpty {
                    Button(intent: CodegQuickCancelIntent(serverId: attrs.serverId, connectionId: cid)) {
                        Label("停止", systemImage: "stop.fill")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                }
                if let composeURL = link(for: context, action: "compose") {
                    Link(destination: composeURL) {
                        Label("输入指令", systemImage: "keyboard")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                if let voiceURL = link(for: context, action: "voice") {
                    Link(destination: voiceURL) {
                        Image(systemName: "mic.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 30)
                            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            } else {
                if let cid = state.connectionId, !cid.isEmpty {
                    Button(intent: CodegQuickContinueIntent(
                        serverId: attrs.serverId,
                        sessionId: attrs.sessionId,
                        connectionId: cid,
                        promptText: "继续"
                    )) {
                        Label("继续", systemImage: "arrow.forward")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.88, green: 0.48, blue: 0.32))
                }
                if let composeURL = link(for: context, action: "compose") {
                    Link(destination: composeURL) {
                        Label("输入指令", systemImage: "keyboard")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                if let voiceURL = link(for: context, action: "voice") {
                    Link(destination: voiceURL) {
                        Image(systemName: "mic.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 30)
                            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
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
        return CodegActivityState.title(for: context.state.activityState)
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

    private func timerRange(_ updatedAt: Double) -> ClosedRange<Date> {
        let start = Date(timeIntervalSince1970: updatedAt / 1000)
        let begin = min(start, Date())
        return begin...begin.addingTimeInterval(24 * 60 * 60)
    }
}

private struct CodegLockScreenView: View {
    let context: ActivityViewContext<CodegActivityAttributes>

    var body: some View {
        let state = context.state
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: CodegActivityState.symbol(for: state.activityState))
                    .foregroundStyle(Color(red: 0.88, green: 0.48, blue: 0.32))
                Text(state.sessionTitle.isEmpty ? "Codeg" : state.sessionTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer()
                if !state.agentName.isEmpty {
                    Text(state.agentName)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.65))
                }
                Text(state.phaseLabel.isEmpty ? CodegActivityState.compact(for: state.activityState) : state.phaseLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
            }
            if !state.summaryText.isEmpty || state.pendingActionTitle != nil {
                Text(state.pendingActionTitle.map { "请求执行：\($0)" } ?? state.summaryText)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(3)
            }
        }
        .padding(14)
    }
}
