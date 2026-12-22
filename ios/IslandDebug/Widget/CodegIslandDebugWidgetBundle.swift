import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct CodegIslandDebugWidgetBundle: WidgetBundle {
    var body: some Widget {
        CodegIslandDebugLiveActivity()
    }
}

struct CodegIslandDebugLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: IslandDebugAttributes.self) { context in
            lockScreenView(context)
                .activityBackgroundTint(Color(red: 0.08, green: 0.08, blue: 0.10))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(IslandDebugLink.url(action: "open", scenarioId: context.attributes.scenarioId))
        } dynamicIsland: { context in
            let state = context.state
            let _ = IslandDebugHeartbeat.recordRender(surface: "dynamicIsland", frameTag: state.frameTag)
            let accent = IslandDebugState.accentColor(
                for: state.activityState,
                isRecordingVoice: state.isRecordingVoice
            )

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        IslandDebugAgentMark(
                            agent: state.agent,
                            isRecordingVoice: state.isRecordingVoice,
                            isWaiting: state.activityState == IslandDebugState.waiting,
                            size: state.style.clampedIcon
                        )
                        Text(state.agent.displayName)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        IslandDebugSimulationTag()
                    }
                    .foregroundStyle(.white)
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    statusHeader(context)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(state.sessionTitle.isEmpty ? "[模拟] Codeg Island Debug" : state.sessionTitle)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        IslandDebugActivityLines(state: state)
                            .id(state.updatedAt)
                        IslandDebugProgressStrip(state: state)
                        if state.style.showDebugStrip {
                            IslandDebugMetadataStrip(state: state, isStale: context.isStale)
                        }
                        actionBar(context)
                            .layoutPriority(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    IslandDebugAgentMark(
                        agent: state.agent,
                        isRecordingVoice: state.isRecordingVoice,
                        isWaiting: state.activityState == IslandDebugState.waiting,
                        size: 17
                    )
                    if state.isLive {
                        Text(state.compactPhase)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(.white)
                    }
                }
            } compactTrailing: {
                if state.isLive {
                    Text(state.timerStartDate, style: .timer)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 48)
                } else {
                    Text(context.isStale ? "待同步" : IslandDebugState.compact(for: state.activityState))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                }
            } minimal: {
                IslandDebugAgentMark(
                    agent: state.agent,
                    isRecordingVoice: state.isRecordingVoice,
                    isWaiting: state.activityState == IslandDebugState.waiting,
                    size: 19
                )
            }
            .keylineTint(accent)
            .widgetURL(IslandDebugLink.url(action: "open", scenarioId: context.attributes.scenarioId))
        }
    }

    private func lockScreenView(_ context: ActivityViewContext<IslandDebugAttributes>) -> some View {
        let state = context.state
        let _ = IslandDebugHeartbeat.recordRender(surface: "lockScreen", frameTag: state.frameTag)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                IslandDebugAgentMark(
                    agent: state.agent,
                    isRecordingVoice: state.isRecordingVoice,
                    isWaiting: state.activityState == IslandDebugState.waiting,
                    size: max(20, state.style.clampedIcon)
                )
                Text(state.sessionTitle.isEmpty ? "[模拟] Codeg Island Debug" : state.sessionTitle)
                    .foregroundStyle(.white)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                statusHeader(context)
                    .layoutPriority(1)
            }
            IslandDebugActivityLines(state: state)
                .id(state.updatedAt)
            IslandDebugProgressStrip(state: state)
            if state.style.showDebugStrip {
                IslandDebugMetadataStrip(state: state, isStale: context.isStale)
            }
            actionBar(context)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
    }

    private func statusHeader(_ context: ActivityViewContext<IslandDebugAttributes>) -> some View {
        let state = context.state
        let tint = IslandDebugState.accentColor(
            for: state.activityState,
            isRecordingVoice: state.isRecordingVoice
        )
        return HStack(spacing: 6) {
            if state.isLive {
                Text(state.timerStartDate, style: .timer)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 52)
                    .foregroundStyle(.white.opacity(0.82))
            }
            Text(context.isStale && state.isLive ? "待同步" : state.compactPhase)
                .foregroundStyle(tint)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(tint.opacity(0.16), in: Capsule())
        }
        .font(.system(size: 12, weight: .semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    @ViewBuilder
    private func actionBar(_ context: ActivityViewContext<IslandDebugAttributes>) -> some View {
        let state = context.state
        HStack(spacing: 8) {
            if state.activityState == IslandDebugState.waiting {
                Button(intent: IslandDebugActionIntent(action: .allow)) {
                    actionLabel("允许", systemImage: "checkmark", fg: .white, bg: Color(red: 0.88, green: 0.48, blue: 0.32))
                }
                .buttonStyle(.plain)

                Button(intent: IslandDebugActionIntent(action: .deny)) {
                    actionLabel("拒绝", systemImage: "xmark", fg: .white.opacity(0.92), bg: .white.opacity(0.16))
                }
                .buttonStyle(.plain)
            } else if state.isRecordingVoice {
                Button(intent: IslandDebugActionIntent(action: .toggleVoice)) {
                    actionLabel("停录音", systemImage: "mic.slash.fill", fg: Color(red: 1, green: 0.55, blue: 0.55), bg: Color.red.opacity(0.24))
                }
                .buttonStyle(.plain)

                Button(intent: IslandDebugActionIntent(action: .nextStep)) {
                    actionLabel("下一步", systemImage: "forward.fill", fg: .white, bg: Color.blue.opacity(0.34))
                }
                .buttonStyle(.plain)
            } else if state.isLive {
                Button(intent: IslandDebugActionIntent(action: .nextStep)) {
                    actionLabel("下一步", systemImage: "forward.fill", fg: .white, bg: Color.blue.opacity(0.34))
                }
                .buttonStyle(.plain)

                Button(intent: IslandDebugActionIntent(action: .cancel)) {
                    actionLabel("终止", systemImage: "stop.fill", fg: Color(red: 1, green: 0.45, blue: 0.43), bg: Color.red.opacity(0.20))
                }
                .buttonStyle(.plain)

                if let voiceURL = IslandDebugLink.url(action: "voice", scenarioId: context.attributes.scenarioId) {
                    Link(destination: voiceURL) {
                        actionLabel("录音", systemImage: "mic.fill", fg: .white, bg: .white.opacity(0.15))
                            .frame(minWidth: 68)
                    }
                }
            } else {
                if let suggestion = state.usableSuggestion {
                    Button(intent: IslandDebugActionIntent(action: .applySuggestion, payload: suggestion)) {
                        actionLabel(suggestion, systemImage: "arrow.up.circle.fill", fg: .white, bg: Color.blue.opacity(0.36))
                    }
                    .buttonStyle(.plain)
                } else {
                    Button(intent: IslandDebugActionIntent(action: .replay)) {
                        actionLabel("重播", systemImage: "arrow.clockwise", fg: .white, bg: Color.blue.opacity(0.34))
                    }
                    .buttonStyle(.plain)
                }

                Button(intent: IslandDebugActionIntent(action: .end)) {
                    actionLabel("结束", systemImage: "xmark.circle", fg: .white.opacity(0.9), bg: .white.opacity(0.14))
                        .frame(maxWidth: 84)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: 36)
    }

    private func actionLabel(_ text: String, systemImage: String, fg: Color, bg: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .semibold))
            Text(text)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
        .background(bg, in: Capsule())
        .contentShape(Capsule())
    }
}
