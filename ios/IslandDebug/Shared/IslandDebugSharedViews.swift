import AppIntents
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
        Text(IslandDebugConstants.panelTag)
            .accessibilityLabel("模拟 D223")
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

extension IslandDebugAttributes.ContentState {
    var islandActions: [IslandDebugIntentAction] {
        if activityState == IslandDebugState.waiting { return [.allow, .deny] }
        if isLive { return [.toggleVoice, .cancel] }
        return [usableSuggestion == nil ? .replay : .applySuggestion, .end]
    }

    var showsComposer: Bool { isLive && activityState != IslandDebugState.waiting }

    mutating func toggleRecordingSimulation() {
        isRecordingVoice.toggle()
        commandDescription = nil
        phaseLabel = isRecordingVoice ? "录音模拟" : "流式回复"
        summaryText = isRecordingVoice ? "正在模拟语音转写 · 未开启麦克风" : "已停止模拟录音，可继续输入"
        streamChunk += 1
        updatedAt = Date().timeIntervalSince1970 * 1000
    }
}

struct IslandDebugPanel<Controls: View>: View {
    let state: IslandDebugAttributes.ContentState
    let controls: Controls

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(state.sessionTitle.replacingOccurrences(of: "[模拟] ", with: ""))
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    descriptionText.lineLimit(2, reservesSpace: true)
                }.fixedSize(horizontal: false, vertical: true)
                descriptionText.lineLimit(2)
                descriptionText.lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            IslandDebugProgressStrip(state: state)
            controls.fixedSize(horizontal: false, vertical: true).layoutPriority(2)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.bottom, 5)
    }

    private var descriptionText: some View {
        let detail = [state.pendingActionTitle ?? state.commandDescription, state.summaryText]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return Text(verbatim: detail.isEmpty ? state.phaseLabel : detail)
            .font(.system(size: state.style.clampedFont))
            .foregroundStyle(.white.opacity(0.84))
            .truncationMode(.tail)
    }
}

struct IslandDebugControls: View {
    let state: IslandDebugAttributes.ContentState
    var previewAction: ((IslandDebugIntentAction) -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            if state.showsComposer, let url = IslandDebugLink.url(action: "compose") {
                Link(destination: url) {
                    HStack(spacing: 6) {
                        Image(systemName: "keyboard")
                        Text("输入…").lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.forward.app").font(.caption)
                    }
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.horizontal, 13)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(.white.opacity(0.13), in: Capsule())
                    .contentShape(Capsule())
                }.accessibilityLabel("打开调试输入框")
            }
            ForEach(state.islandActions, id: \.rawValue) { action in
                if let previewAction {
                    Button { previewAction(action) } label: { label(action) }
                } else {
                    Button(intent: IslandDebugActionIntent(action: action, payload: action == .applySuggestion ? state.usableSuggestion ?? "" : "")) {
                        label(action)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .frame(height: 40)
        .padding(.horizontal, 6)
    }

    @ViewBuilder private func label(_ action: IslandDebugIntentAction) -> some View {
        switch action {
        case .toggleVoice:
            icon(state.isRecordingVoice ? "mic.slash.fill" : "mic.fill", name: state.isRecordingVoice ? "停止模拟录音" : "模拟录音", color: state.isRecordingVoice ? .red : .white)
        case .cancel: icon("stop.fill", name: "终止任务", color: .red)
        case .allow: pill("允许", color: .orange)
        case .deny: pill("拒绝", color: .gray)
        case .applySuggestion: pill(state.usableSuggestion ?? "继续", color: .blue)
        case .replay: pill("重播", color: .blue)
        case .end: pill("结束", color: .gray)
        case .nextStep: pill("下一步", color: .blue)
        }
    }

    private func icon(_ symbol: String, name: String, color: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
            .foregroundStyle(color).frame(width: 44, height: 40)
            .background(color.opacity(0.16), in: Capsule()).contentShape(Capsule()).accessibilityLabel(name)
    }

    private func pill(_ title: String, color: Color) -> some View {
        Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
            .lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, minHeight: 36)
            .background(color.opacity(0.38), in: Capsule()).contentShape(Capsule())
    }
}
