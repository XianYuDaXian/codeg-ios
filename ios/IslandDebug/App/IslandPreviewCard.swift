import SwiftUI

/// In-app local visual preview mirroring the WidgetKit Live Activity layout.
/// Explicitly labeled as an in-app preview (NOT the system Dynamic Island).
struct IslandPreviewCard: View {
    let state: IslandDebugAttributes.ContentState
    let onTapAction: (IslandDebugIntentAction) -> Void

    @State private var selectedSurface: Surface = .expanded

    enum Surface: String, CaseIterable, Identifiable {
        case compact = "紧凑/最小"
        case expanded = "展开态"
        case lockScreen = "锁屏横幅"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("应用内本地预览（非系统岛）", systemImage: "eye.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                IslandDebugSimulationTag()
            }

            Picker("预览形态", selection: $selectedSurface) {
                ForEach(Surface.allCases) { surface in
                    Text(surface.rawValue).tag(surface)
                }
            }
            .pickerStyle(.segmented)

            Group {
                switch selectedSurface {
                case .compact:
                    compactAndMinimalPreview
                case .expanded:
                    expandedIslandPreview
                case .lockScreen:
                    lockScreenPreview
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var compactAndMinimalPreview: some View {
        VStack(spacing: 14) {
            // Compact pill preview
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    IslandDebugAgentMark(
                        agent: state.agent,
                        isRecordingVoice: state.isRecordingVoice,
                        isWaiting: state.activityState == IslandDebugState.waiting,
                        size: 17
                    )
                    if state.isLive {
                        Text(state.compactPhase)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 36)
                if state.isLive {
                    Text(state.timerStartDate, style: .timer)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                } else {
                    Text(IslandDebugState.compact(for: state.activityState))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(IslandDebugState.accentColor(for: state.activityState, isRecordingVoice: state.isRecordingVoice))
                }
            }
            .padding(.horizontal, 14)
            .frame(width: 240, height: 37)
            .background(Color.black, in: Capsule())
            .overlay(
                Capsule().strokeBorder(
                    IslandDebugState.accentColor(for: state.activityState, isRecordingVoice: state.isRecordingVoice).opacity(0.6),
                    lineWidth: 1
                )
            )

            // Minimal bubble preview
            HStack(spacing: 10) {
                Text("最小态：")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ZStack {
                    Circle().fill(Color.black).frame(width: 36, height: 36)
                    IslandDebugAgentMark(
                        agent: state.agent,
                        isRecordingVoice: state.isRecordingVoice,
                        isWaiting: state.activityState == IslandDebugState.waiting,
                        size: 19
                    )
                }
                .overlay(
                    Circle().strokeBorder(
                        IslandDebugState.accentColor(for: state.activityState, isRecordingVoice: state.isRecordingVoice).opacity(0.7),
                        lineWidth: 1
                    )
                )
            }
        }
        .padding(.vertical, 8)
    }

    private var expandedIslandPreview: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 6) {
                    IslandDebugAgentMark(
                        agent: state.agent,
                        isRecordingVoice: state.isRecordingVoice,
                        isWaiting: state.activityState == IslandDebugState.waiting,
                        size: state.style.clampedIcon
                    )
                    Text(state.agent.displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                    IslandDebugSimulationTag()
                }
                Spacer()
                statusHeader
            }

            Text(state.sessionTitle)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)

            IslandDebugActivityLines(state: state)
            IslandDebugProgressStrip(state: state)
            if state.style.showDebugStrip {
                IslandDebugMetadataStrip(state: state, isStale: false)
            }
            previewActionBar
        }
        .padding(14)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .strokeBorder(
                    IslandDebugState.accentColor(for: state.activityState, isRecordingVoice: state.isRecordingVoice).opacity(0.5),
                    lineWidth: 1
                )
        )
    }

    private var lockScreenPreview: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                IslandDebugAgentMark(
                    agent: state.agent,
                    isRecordingVoice: state.isRecordingVoice,
                    isWaiting: state.activityState == IslandDebugState.waiting,
                    size: max(20, state.style.clampedIcon)
                )
                Text(state.sessionTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                statusHeader
            }
            IslandDebugActivityLines(state: state)
            IslandDebugProgressStrip(state: state)
            if state.style.showDebugStrip {
                IslandDebugMetadataStrip(state: state, isStale: false)
            }
            previewActionBar
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
        .background(Color(red: 0.08, green: 0.08, blue: 0.10), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var statusHeader: some View {
        let tint = IslandDebugState.accentColor(for: state.activityState, isRecordingVoice: state.isRecordingVoice)
        return HStack(spacing: 6) {
            if state.isLive {
                Text(state.timerStartDate, style: .timer)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.8))
            }
            Text(state.compactPhase)
                .foregroundStyle(tint)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(tint.opacity(0.16), in: Capsule())
        }
        .font(.system(size: 12, weight: .semibold))
        .lineLimit(1)
    }

    @ViewBuilder
    private var previewActionBar: some View {
        HStack(spacing: 8) {
            if state.activityState == IslandDebugState.waiting {
                pillButton("允许", systemImage: "checkmark", bg: Color(red: 0.88, green: 0.48, blue: 0.32), fg: .white) {
                    onTapAction(.allow)
                }
                pillButton("拒绝", systemImage: "xmark", bg: .white.opacity(0.16), fg: .white) {
                    onTapAction(.deny)
                }
            } else if state.isRecordingVoice {
                pillButton("停录音", systemImage: "mic.slash.fill", bg: Color.red.opacity(0.28), fg: Color(red: 1, green: 0.55, blue: 0.55)) {
                    onTapAction(.toggleVoice)
                }
                pillButton("下一步", systemImage: "forward.fill", bg: Color.blue.opacity(0.32), fg: .white) {
                    onTapAction(.nextStep)
                }
            } else if state.isLive {
                pillButton("下一步", systemImage: "forward.fill", bg: Color.blue.opacity(0.32), fg: .white) {
                    onTapAction(.nextStep)
                }
                pillButton("终止", systemImage: "stop.fill", bg: Color.red.opacity(0.20), fg: Color(red: 1, green: 0.45, blue: 0.43)) {
                    onTapAction(.cancel)
                }
            } else {
                if let suggestion = state.usableSuggestion {
                    pillButton(suggestion, systemImage: "arrow.up.circle.fill", bg: Color.blue.opacity(0.36), fg: .white) {
                        onTapAction(.applySuggestion)
                    }
                } else {
                    pillButton("重播", systemImage: "arrow.clockwise", bg: Color.blue.opacity(0.32), fg: .white) {
                        onTapAction(.replay)
                    }
                }
                pillButton("结束", systemImage: "xmark.circle", bg: .white.opacity(0.14), fg: .white.opacity(0.9)) {
                    onTapAction(.end)
                }
            }
        }
        .frame(height: 36)
    }

    private func pillButton(
        _ title: String,
        systemImage: String,
        bg: Color,
        fg: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(fg)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
            .background(bg, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
