import SwiftUI

extension PADispatchInfo {
    var activeWork: Bool { ["running", "queued", "in_progress", "waiting_input", "review"].contains(state) }
}

extension PersonalAgentRosterEntry {
    var overviewSession: String { "pa:\(apiBotId ?? 0)" }
    var currentWork: [PADispatchInfo] { live.workOnHand.filter(\.activeWork) }
    var needsOverview: Bool { live.isBusy || !currentWork.isEmpty || live.attention == "needs_you" }
    var latestAction: String {
        if let step = live.activity?.step { return PAStepFormatter.formatStepLine(step) }
        return currentWork.first?.title ?? live.lastLine?.text ?? "正在处理…"
    }
}

struct AssistantOverviewTile: View {
    @ObservedObject var node: OverviewNode
    let initial: PersonalAgentRosterEntry
    private var bot: PersonalAgentRosterEntry { node.assistant ?? initial }
    let open: () -> Void
    @Environment(\.codegPalette) private var palette
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    AssistantFace(avatar: bot.avatar, name: bot.displayName, star: bot.isPrimary, size: 28, live: bot.live)
                    Text(verbatim: node.item.serverName.isEmpty ? bot.displayName : node.item.serverName + " · " + bot.displayName).font(.headline).lineLimit(1)
                    Spacer()
                    ProgressView().controlSize(.small).tint(palette.accent)
                }
                if let text = bot.live.lastLine?.text, !text.isEmpty {
                    OverviewMarkdown(text: text, streaming: false, lines: 3).allowsHitTesting(false)
                }
                if bot.live.activity?.step != nil || (bot.currentWork.isEmpty && bot.live.lastLine == nil) {
                    Label(bot.latestAction, systemImage: "waveform.path.ecg").lineLimit(2)
                }
                ForEach(bot.currentWork.prefix(2)) { work in
                    Label(work.title, systemImage: "arrow.turn.down.right").lineLimit(1).foregroundStyle(palette.accent)
                }
                Spacer(minLength: 0)
                Text(node.item.isWaiting ? "等待你确认" : (bot.currentWork.isEmpty ? "正在处理…" : "执行中 · 已派出 \(bot.currentWork.count) 项任务"))
                    .font(CodegTheme.caption.weight(.semibold)).foregroundStyle(palette.accent)
            }.font(CodegTheme.secondary).foregroundStyle(palette.text).padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
