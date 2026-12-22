import SwiftUI

struct IslandDebugAgentMark: View {
    let agent: IslandDebugAgent
    let isRecordingVoice: Bool
    let isWaiting: Bool
    let size: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .fill(agent.tint.opacity(0.22))
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                        .strokeBorder(agent.tint.opacity(0.65), lineWidth: 1)
                )
            Image(systemName: agent.symbolName)
                .font(.system(size: size * 0.54, weight: .bold))
                .foregroundStyle(agent.tint)
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            if isRecordingVoice {
                Circle()
                    .fill(Color.red)
                    .frame(width: max(6, size * 0.32), height: max(6, size * 0.32))
                    .overlay(Circle().stroke(Color.black, lineWidth: 1))
            } else if isWaiting {
                Circle()
                    .fill(Color.orange)
                    .frame(width: max(6, size * 0.30), height: max(6, size * 0.30))
                    .overlay(Circle().stroke(Color.black, lineWidth: 1))
            }
        }
        .accessibilityHidden(true)
    }
}

struct IslandDebugSimulationTag: View {
    var body: some View {
        Text("模拟")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(Color(red: 0.72, green: 0.86, blue: 1.0))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Color.blue.opacity(0.24), in: Capsule())
    }
}

struct IslandDebugActivityLines: View {
    let state: IslandDebugAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let pending = state.pendingActionTitle, !pending.isEmpty {
                line("确认", pending, labelColor: Color(red: 0.98, green: 0.72, blue: 0.25))
            } else if let command = state.commandDescription, !command.isEmpty {
                line("命令", command, labelColor: Color.white.opacity(0.60))
            }

            if !state.summaryText.isEmpty {
                let tag: String = {
                    if state.isRecordingVoice { return "录音" }
                    if state.phaseLabel.contains("思考") { return "思考" }
                    if state.activityState == IslandDebugState.failed { return "错误" }
                    if state.activityState == IslandDebugState.completed { return "结果" }
                    return "流式"
                }()
                line(tag, state.summaryText, labelColor: state.isRecordingVoice ? Color(red: 1.0, green: 0.45, blue: 0.43) : Color.white.opacity(0.58))
            } else if state.commandDescription == nil && state.pendingActionTitle == nil {
                Text(state.phaseLabel.isEmpty ? IslandDebugState.title(for: state.activityState) : state.phaseLabel)
                    .font(.system(size: state.style.clampedFont))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ label: String, _ text: String, labelColor: Color) -> some View {
        let font = state.style.clampedFont
        let fade = state.style.clampedFade
        return HStack(spacing: 7) {
            Text(label)
                .foregroundStyle(labelColor)
                .layoutPriority(1)
            Text(verbatim: text)
                .foregroundStyle(.white.opacity(0.92))
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .clipped()
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: fade),
                            .init(color: .clear, location: 1.0),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
        }
        .font(.system(size: font))
        .lineLimit(1)
        .frame(height: font + 4)
    }
}

struct IslandDebugProgressStrip: View {
    let state: IslandDebugAttributes.ContentState

    var body: some View {
        let tint = IslandDebugState.accentColor(
            for: state.activityState,
            isRecordingVoice: state.isRecordingVoice
        )
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.12))
                Capsule()
                    .fill(tint.opacity(0.85))
                    .frame(width: max(8, geo.size.width * state.progressRatio))
            }
        }
        .frame(height: 3)
    }
}

struct IslandDebugMetadataStrip: View {
    let state: IslandDebugAttributes.ContentState
    let isStale: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(state.frameTag)
            Text("·")
            Text(state.activityState)
            if state.isRecordingVoice {
                Text("· REC(SIM)")
                    .foregroundStyle(Color(red: 1.0, green: 0.45, blue: 0.43))
            }
            if isStale {
                Text("· STALE")
                    .foregroundStyle(.orange)
            }
            Spacer(minLength: 4)
            Text(state.updatedClockString)
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .foregroundStyle(.white.opacity(0.50))
        .lineLimit(1)
    }
}
