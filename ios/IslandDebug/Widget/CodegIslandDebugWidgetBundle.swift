import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct CodegIslandPanel223Bundle: WidgetBundle {
    var body: some Widget {
        CodegPanel223LiveActivity()
    }
}

struct CodegPanel223LiveActivity: Widget {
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
                    IslandDebugPanel(state: state, controls: IslandDebugControls(state: state))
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
            .contentMargins(.horizontal, 12, for: .expanded)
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
                IslandDebugSimulationTag()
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
            IslandDebugControls(state: state)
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
}
