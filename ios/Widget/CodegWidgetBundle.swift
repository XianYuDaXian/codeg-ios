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
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        ActivityAgentMark(state: state, size: state.labStyle?.icon ?? 19)
                        Text(shortAgentLabel(state.agentName))
                            .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.leading, 16)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    activityStatus(context).padding(.trailing, 16)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(state.sessionTitle.isEmpty ? "Codeg" : state.sessionTitle)
                            .font(.system(size: 14, weight: .semibold)).lineLimit(1).foregroundStyle(.white)
                        activityBody(context)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.bottom, 4)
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
            activityBody(context)
        }
        .padding(.horizontal, 15).padding(.vertical, 12)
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

    private func activityBody(_ context: ActivityViewContext<CodegActivityAttributes>) -> some View {
        let state = context.state
        let attrs = context.attributes
        let normal = state.voice == nil && state.activityState != CodegActivityState.waiting &&
            attrs.sessionId != "island-lab" && !attrs.sessionId.hasPrefix("pa:") &&
            state.agentName != "个人助手" && state.agentName != "助手" && state.detail?.openInApp != true
        let buttons: CGFloat? = normal ? (isLive(state.activityState) ? 148 : 176) : nil
        return ZStack(alignment: .bottomTrailing) {
            IslandBody(state: state, buttons: buttons.map { $0 + 6 })
            expandedActionBar(context: context)
                .frame(width: buttons).padding(.horizontal, 6)
        }
        .frame(height: 76)
    }

    @ViewBuilder
    private func expandedActionBar(context: ActivityViewContext<CodegActivityAttributes>) -> some View {
        let state = context.state
        let attrs = context.attributes
        let cid = state.connectionId ?? attrs.sessionId
        let live = isLive(state.activityState)
        let question = state.compactPhase == "提问"
        let personal = attrs.sessionId.hasPrefix("pa:") || state.agentName == "个人助手" || state.agentName == "助手"
        HStack(spacing: 7) {
            if attrs.sessionId == "island-lab" {
                Button(intent: IslandLabIntent(stop: false)) { IslandPill("重播测试", "repeat") }
                Button(intent: IslandLabIntent(stop: true)) { IslandPill("结束测试", "stop.fill", .red) }
            } else if let voice = state.voice {
                if voice.stage == .draft {
                    if live { stop(attrs, cid) }
                    Button(intent: IslandActionIntent(attrs, cid, "clear", voice.token)) { IslandPill("清除", "trash") }
                    Button(intent: IslandActionIntent(attrs, cid, "send", voice.token)) { IslandPill("发送", "paperplane.fill", .blue, solid: true) }
                } else if voice.stage == .recording {
                    Spacer(minLength: 0)
                    Button(intent: IslandActionIntent(attrs, cid, "stopVoice", voice.token)) {
                        IslandPill("结束语音", "mic.fill", .red, solid: true).frame(width: 114)
                    }
                    if live { stop(attrs, cid).frame(width: 78) }
                } else if voice.stage == .error {
                    Button(intent: IslandActionIntent(attrs, cid, "clearError", voice.token)) { IslandPill("关闭", "xmark") }
                    if let url = link(for: context, action: "voice") {
                        Link(destination: url) { IslandPill("打开录音", "mic.fill") }
                    }
                } else if voice.stage != .sending {
                    Spacer(minLength: 0)
                    Button(intent: IslandActionIntent(attrs, cid, "clear", voice.token)) { IslandPill("取消", "xmark").frame(width: 82) }
                } else { Text("发送中…").font(.caption).foregroundStyle(.secondary) }
            } else if state.activityState == CodegActivityState.waiting,
                      let request = state.pendingRequestId, state.detail?.openInApp != true,
                      state.pendingAllowOptionId != nil || state.detail?.allowAlways != nil {
                if let deny = state.pendingDenyOptionId { permission(attrs, cid, request, deny, "拒绝", .red) }
                if let always = state.detail?.allowAlways { permission(attrs, cid, request, always, "一直允许", .white) }
                if let once = state.pendingAllowOptionId { permission(attrs, cid, request, once, "允许这一次", .orange) }
            } else if question, let options = state.detail?.choices, !options.isEmpty, let request = state.pendingRequestId {
                ForEach(options.indices, id: \.self) { i in
                    Button(intent: IslandActionIntent(attrs, cid, String(i), request)) { IslandPill(options[i], "") }
                }
                microphone(attrs, cid, title: "语音回答").frame(width: 85)
            } else if state.detail?.openInApp == true || personal {
                if let url = link(for: context) { Link(destination: url) { IslandPill("查看会话", "bubble.left") } }
                if live { stop(attrs, cid) }
            } else {
                if question { Spacer(minLength: 0) }
                microphone(attrs, cid, title: question ? "语音回答" : "语音").frame(width: question ? 112 : 70)
                if live { stop(attrs, cid).frame(width: 70) }
                else if let url = link(for: context) {
                    Link(destination: url) { IslandPill("查看会话", "bubble.left.fill", .blue, solid: true).frame(width: 98) }
                }
            }
        }
        .buttonStyle(.plain).frame(height: 36)
    }

    private func stop(_ attrs: CodegActivityAttributes, _ cid: String) -> some View {
        Button(intent: CodegQuickCancelIntent(serverId: attrs.serverId, connectionId: cid)) {
            IslandPill("终止", "stop.fill", .red)
        }
    }

    private func microphone(_ attrs: CodegActivityAttributes, _ cid: String, title: String) -> some View {
        Button(intent: CodegQuickVoiceToggleIntent(serverId: attrs.serverId, sessionId: attrs.sessionId, connectionId: cid)) {
            IslandPill(title, "mic.fill")
        }
    }

    private func permission(_ attrs: CodegActivityAttributes, _ cid: String, _ request: String,
                            _ id: String, _ title: String, _ tint: Color) -> some View {
        Button(intent: CodegQuickPermissionIntent(serverId: attrs.serverId, connectionId: cid, requestId: request, optionId: id)) {
            IslandPill(title, "", tint)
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

private struct IslandPill: View {
    let title: String
    let symbol: String
    let tint: Color
    let solid: Bool
    init(_ title: String, _ symbol: String, _ tint: Color = .white, solid: Bool = false) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.solid = solid
    }
    var body: some View {
        HStack(spacing: 5) {
            if !symbol.isEmpty { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
            Text(verbatim: title).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.78)
        }
        .foregroundStyle(solid ? .white : tint)
        .padding(.horizontal, 5).frame(maxWidth: .infinity, minHeight: 36)
        .background(tint.opacity(solid ? 0.82 : 0.14), in: Capsule()).contentShape(Capsule())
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
        case "提问", "计划": return ("questionmark.circle", .purple)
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

private struct IslandBody: View {
    let state: CodegActivityAttributes.ContentState
    let buttons: CGFloat?

    var body: some View {
        let fontSize = min(14, state.labStyle?.font ?? 13)
        let detail = state.voice == nil ? state.detail : nil
        let file = detail?.tool
        let voice = state.voice
        let recording = voice?.stage == .recording
        let header = file != nil || recording
        let raw = file == nil ? state.displayText : state.summaryText
        let followTail = recording || (voice == nil && state.activityState == CodegActivityState.running &&
                                       state.commandDescription == nil && file == nil)
        GeometryReader { geo in
            let lines = IslandTextFlow.lines(raw, width: geo.size.width, fontSize: fontSize,
                                             fullRows: header ? 1 : 2, buttons: buttons, followTail: followTail)
            VStack(alignment: .leading, spacing: 0) {
                if recording, let voice {
                    waveform(voice).frame(height: 18)
                } else if let file {
                    HStack(spacing: 7) {
                        Text(verbatim: file).lineLimit(1).truncationMode(.middle)
                        if let plus = detail?.additions, let minus = detail?.deletions, plus + minus > 0 {
                            Text("+\(plus)").foregroundStyle(.green).layoutPriority(1)
                            Text("−\(minus)").foregroundStyle(.red).layoutPriority(1)
                        }
                    }.monospacedDigit().frame(height: 18)
                }
                ForEach(lines.indices, id: \.self) { index in
                    let line = lines[index]
                    Text(verbatim: line.text)
                        .lineLimit(1).minimumScaleFactor(0.94)
                        .frame(width: line.width, height: 18, alignment: .leading)
                        .foregroundStyle(.white.opacity(file == nil ? 0.94 : 0.76))
                        .mask {
                            if line.fade {
                                LinearGradient(stops: [.init(color: .white, location: state.labStyle?.fade ?? 0.78),
                                                       .init(color: .clear, location: 1)],
                                                       startPoint: followTail ? .trailing : .leading,
                                                       endPoint: followTail ? .leading : .trailing)
                            } else { Color.white }
                        }
                        .padding(.top, index == (header ? 1 : 2) ? 3 : 0)
                }
            }
            .font(.system(size: fontSize))
            .foregroundStyle(.white)
        }
    }

    private func waveform(_ voice: IslandVoice) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                let bars = Array(repeating: 0, count: max(0, 30 - voice.samples.count)) + Array(voice.samples.suffix(30))
                ForEach(0..<30, id: \.self) { index in
                    Capsule().fill(Color.red.opacity(bars[index] == 0 ? 0.32 : 0.95))
                        .frame(width: 3, height: CGFloat(2 + bars[index]))
                }
            }
            .animation(.easeInOut(duration: 0.35), value: voice.samples).accessibilityHidden(true)
            if let start = voice.started {
                Text(start, style: .timer).monospacedDigit().foregroundStyle(.white.opacity(0.75))
            }
        }
    }
}
