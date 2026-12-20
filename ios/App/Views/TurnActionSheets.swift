import SwiftUI

// MARK: - Message Check Pills Strip ("助手核查：...")

struct MessageCheckMarksStrip: View {
    @Environment(\.codegPalette) private var palette
    let checks: [MessageCheckView]
    var onSelect: (MessageCheckView) -> Void

    var body: some View {
        if !checks.isEmpty {
            FlowLayoutChips(spacing: 6) {
                ForEach(checks) { item in
                    Button {
                        onSelect(item)
                    } label: {
                        HStack(spacing: 5) {
                            if item.state == "checking" {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.78)
                                    .tint(toneColor(for: item))
                            } else {
                                Image(systemName: "checkmark.shield")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            Text(MessageCheckFormatter.markLabel(state: item.state, verdict: item.verdict, quote: item.quote))
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(toneColor(for: item))
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(toneBackground(for: item), in: Capsule())
                        .overlay(Capsule().stroke(toneBorder(for: item), lineWidth: 0.7))
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            }
        }
    }

    private func toneColor(for item: MessageCheckView) -> Color {
        guard item.state == "done" else { return palette.textSecondary }
        switch item.verdict {
        case "true": return palette.success
        case "false": return palette.destructive
        case "partly": return palette.warning
        default: return palette.textSecondary
        }
    }

    private func toneBackground(for item: MessageCheckView) -> Color {
        guard item.state == "done" else { return palette.elevated }
        switch item.verdict {
        case "true": return palette.success.opacity(0.12)
        case "false": return palette.destructive.opacity(0.12)
        case "partly": return palette.warning.opacity(0.14)
        default: return palette.elevated
        }
    }

    private func toneBorder(for item: MessageCheckView) -> Color {
        guard item.state == "done" else { return palette.border }
        switch item.verdict {
        case "true": return palette.success.opacity(0.4)
        case "false": return palette.destructive.opacity(0.4)
        case "partly": return palette.warning.opacity(0.42)
        default: return palette.border
        }
    }
}

/// Simple wrapping horizontal layout for pill badges.
struct FlowLayoutChips: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineH: CGFloat = 0
        for sub in subviews {
            let sz = sub.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > maxW {
                x = 0
                y += lineH + spacing
                lineH = 0
            }
            x += sz.width + spacing
            lineH = max(lineH, sz.height)
        }
        return CGSize(width: min(maxW, x), height: y + lineH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineH: CGFloat = 0
        for sub in subviews {
            let sz = sub.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX {
                x = bounds.minX
                y += lineH + spacing
                lineH = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            lineH = max(lineH, sz.height)
        }
    }
}

// MARK: - Message Check Detail Sheet ("助手核查详情")

struct MessageCheckDetailRequest: Identifiable {
    let id = UUID()
    let check: MessageCheckView
    let message: String
    let asked: String?
}

struct MessageCheckDetailSheet: View {
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    let check: MessageCheckView
    let isAsking: Bool
    var onRecheck: () -> Void
    var onOpenInAssistant: (_ botId: Int) -> Void
    var onOpenProcess: (_ conversationId: Int) -> Void

    private var verdictWord: String {
        MessageCheckFormatter.verdictLabel(state: check.state, verdict: check.verdict)
    }

    private var toneColor: Color {
        guard check.state == "done" else { return palette.textSecondary }
        switch check.verdict {
        case "true": return palette.success
        case "false": return palette.destructive
        case "partly": return palette.warning
        default: return palette.textSecondary
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Header verdict row
                    HStack(spacing: 10) {
                        if check.state == "checking" {
                            ProgressView()
                                .controlSize(.small)
                                .tint(palette.accent)
                        } else {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(toneColor)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(MessageCheckFormatter.headingLabel(state: check.state))
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textTertiary)
                            Text(verdictWord)
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(toneColor)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(palette.border, lineWidth: 0.6))

                    if let quote = check.quote, !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("被核查的一句")
                                .font(CodegTheme.caption.weight(.semibold))
                                .foregroundStyle(palette.textTertiary)
                            Text(quote)
                                .font(.system(size: 14))
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                                .padding(.leading, 10)
                                .overlay(alignment: .leading) {
                                    Rectangle()
                                        .fill(palette.accent.opacity(0.6))
                                        .frame(width: 2.5)
                                }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(palette.border, lineWidth: 0.6))
                    }

                    if check.state == "done" {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("证据")
                                .font(CodegTheme.caption.weight(.semibold))
                                .foregroundStyle(palette.textTertiary)
                            if let evidence = check.evidence, !evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text(evidence)
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.text)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text("没有给出证据。")
                                    .font(CodegTheme.secondary)
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(palette.border, lineWidth: 0.6))
                    }

                    if let note = MessageCheckFormatter.noteText(check.note) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 13))
                                .foregroundStyle(palette.textSecondary)
                            Text(note)
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    // Actions matching Web CheckMark popover
                    VStack(spacing: 8) {
                        if let procId = check.checkConversationId, procId > 0 {
                            Button {
                                dismiss()
                                onOpenProcess(procId)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "doc.text.magnifyingglass")
                                    Text("看核查过程")
                                }
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(palette.sendForeground)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .background(palette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(CodegButtonStyle())
                        }

                        HStack(spacing: 8) {
                            Button {
                                dismiss()
                                onRecheck()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "arrow.clockwise")
                                    Text("重新核查")
                                }
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(palette.text)
                                .frame(maxWidth: .infinity)
                                .frame(height: 40)
                                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))
                            }
                            .buttonStyle(CodegButtonStyle())
                            .disabled(check.state == "checking" || isAsking)
                            .opacity(check.state == "checking" || isAsking ? 0.45 : 1)

                            if check.rowId != nil {
                                Button {
                                    dismiss()
                                    onOpenInAssistant(check.botId)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "bubble.left.and.bubble.right")
                                        Text("在助手对话里看")
                                    }
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(palette.text)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 40)
                                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))
                                }
                                .buttonStyle(CodegButtonStyle())
                            }
                        }
                    }
                    .padding(.top, 4)
                }
                .padding(16)
            }
            .background(palette.background.ignoresSafeArea())
            .navigationTitle("助手核查")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Grok Rewind Sheet ("从此处回溯", Web GrokRewindDialog parity)

struct RewindTurnRequest: Identifiable {
    let id = UUID()
    let turnId: String
}

enum GrokRewindModeOption: String, CaseIterable, Identifiable {
    case conversationOnly = "conversation_only"
    case all = "all"
    case filesOnly = "files_only"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .conversationOnly: return "仅对话"
        case .all: return "对话与文件"
        case .filesOnly: return "仅文件"
        }
    }

    var subtitle: String {
        switch self {
        case .conversationOnly: return "撤回此回合及之后的对话，保留工作区文件"
        case .all: return "同时撤回对话并还原此回合之后的文件改动"
        case .filesOnly: return "保留对话记录，仅还原此回合之后的文件改动"
        }
    }
}

struct GrokRewindSheet: View {
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var session: ChatSession
    let turnId: String
    var onRestorePrompt: (String) -> Void

    @State private var mode: GrokRewindModeOption = .conversationOnly
    @State private var preview: GrokRewindResult?
    @State private var loading = true
    @State private var executing = false
    @State private var stoppingId: String?
    @State private var errorText: String?

    private var runningTasks: [AsyncTaskRecord] {
        session.asyncTasks.filter { $0.isRunning }
    }

    private var isBusy: Bool {
        session.isPrompting || !runningTasks.isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("回溯到这条回答对应的提问执行之前。")
                        .font(CodegTheme.secondary)
                        .foregroundStyle(palette.textSecondary)

                    if isBusy {
                        busySection
                    }

                    // Mode picker
                    VStack(spacing: 8) {
                        ForEach(GrokRewindModeOption.allCases) { option in
                            let selected = option == mode
                            Button {
                                guard !executing else { return }
                                mode = option
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(selected ? palette.accent : palette.textTertiary)
                                        .padding(.top, 1)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(option.label)
                                            .font(.system(size: 14.5, weight: .semibold))
                                            .foregroundStyle(palette.text)
                                        Text(option.subtitle)
                                            .font(CodegTheme.caption)
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                    Spacer()
                                }
                                .padding(12)
                                .background(selected ? palette.accentSoft : palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(selected ? palette.accent.opacity(0.55) : palette.border, lineWidth: selected ? 1 : 0.6)
                                )
                            }
                            .buttonStyle(CodegButtonStyle())
                            .disabled(executing)
                        }
                    }

                    if mode != .conversationOnly {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(palette.destructive)
                            Text("这会还原文件，未提交的改动可能丢失。")
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.destructive)
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.destructive.opacity(0.1), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }

                    if loading && !isBusy {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small).tint(palette.accent)
                            Text("正在加载回溯预览…")
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                        .padding(.vertical, 6)
                    }

                    if let preview, mode != .conversationOnly {
                        let allFiles = preview.cleanFiles + preview.conflicts
                        if !allFiles.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("涉及文件（\(allFiles.count)）")
                                    .font(CodegTheme.caption.weight(.semibold))
                                    .foregroundStyle(palette.textTertiary)
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(allFiles, id: \.self) { path in
                                        let isConflict = preview.conflicts.contains(path)
                                        HStack(spacing: 6) {
                                            Image(systemName: isConflict ? "exclamationmark.circle" : "doc")
                                                .font(.system(size: 11))
                                                .foregroundStyle(isConflict ? palette.destructive : palette.textSecondary)
                                            Text(path)
                                                .font(.system(size: 12, design: .monospaced))
                                                .foregroundStyle(isConflict ? palette.destructive : palette.text)
                                                .lineLimit(2)
                                        }
                                    }
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(palette.border, lineWidth: 0.6))

                                if !preview.conflicts.isEmpty {
                                    Text("部分文件在会话外被修改，确认后将覆盖这些改动。")
                                        .font(CodegTheme.caption)
                                        .foregroundStyle(palette.destructive)
                                }
                            }
                        }
                    }

                    if let errorText, !errorText.isEmpty {
                        Text(errorText)
                            .font(CodegTheme.caption)
                            .foregroundStyle(palette.destructive)
                            .padding(11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.destructive.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    HStack(spacing: 10) {
                        Button("取消") { dismiss() }
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(palette.text)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))
                            .disabled(executing)

                        let canConfirm = !executing && !isBusy && !loading && preview != nil && errorText == nil
                        Button {
                            Task { await performExecute() }
                        } label: {
                            HStack(spacing: 6) {
                                if executing {
                                    ProgressView().controlSize(.small).tint(palette.sendForeground)
                                } else {
                                    Image(systemName: "arrow.uturn.backward")
                                }
                                Text("确认回溯")
                            }
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(palette.sendForeground)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(mode == .conversationOnly ? palette.accent : palette.destructive, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .opacity(canConfirm ? 1 : 0.4)
                        }
                        .buttonStyle(CodegButtonStyle())
                        .disabled(!canConfirm)
                    }
                    .padding(.top, 4)
                }
                .padding(16)
            }
            .background(palette.background.ignoresSafeArea())
            .navigationTitle("从此处回溯")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: "\(mode.rawValue)-\(isBusy)") {
                await loadPreview()
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var busySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("请先停止当前回合或后台任务再回溯")
                .font(CodegTheme.caption.weight(.semibold))
                .foregroundStyle(palette.warning)
            if session.isPrompting {
                Button {
                    Task {
                        stoppingId = "turn"
                        await session.cancel()
                        stoppingId = nil
                    }
                } label: {
                    HStack(spacing: 6) {
                        if stoppingId == "turn" {
                            ProgressView().controlSize(.mini).tint(palette.text)
                        } else {
                            Image(systemName: "stop.fill").font(.system(size: 10))
                        }
                        Text("停止当前回合")
                            .font(CodegTheme.caption.weight(.semibold))
                    }
                    .foregroundStyle(palette.text)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(palette.surface, in: Capsule())
                    .overlay(Capsule().stroke(palette.border, lineWidth: 0.6))
                }
                .buttonStyle(CodegButtonStyle())
                .disabled(stoppingId != nil)
            }
            ForEach(runningTasks) { task in
                HStack(spacing: 8) {
                    let isChild = session.agentType == "grok" && (task.childSessionId != nil || task.toolCallId.flatMap { session.childIndex.byTool[$0] } != nil)
                    Text((isChild ? "子会话 · " : "") + (task.name.isEmpty ? task.taskId : task.name))
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        Task {
                            stoppingId = task.taskId
                            let ok = await session.stopAsyncTask(taskId: task.taskId)
                            if !ok { errorText = "原生任务未确认停止，请重试" }
                            stoppingId = nil
                        }
                    } label: {
                        if stoppingId == task.taskId {
                            ProgressView().controlSize(.mini).tint(palette.text)
                        } else {
                            Text("停止任务")
                                .font(CodegTheme.micro.weight(.semibold))
                                .foregroundStyle(palette.destructive)
                        }
                    }
                    .disabled(stoppingId != nil || !task.canStop)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.warning.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.warning.opacity(0.35), lineWidth: 0.6))
    }

    private func loadPreview() async {
        guard !isBusy else {
            loading = false
            preview = nil
            return
        }
        loading = true
        preview = nil
        errorText = nil
        do {
            let res = try await session.previewRewind(turnId: turnId, mode: mode.rawValue)
            preview = res
            errorText = res.conflicts.isEmpty ? res.error : nil
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }

    private func performExecute() async {
        guard !executing, !isBusy, let preview, errorText == nil else { return }
        executing = true
        defer { executing = false }
        do {
            let res = try await session.executeRewind(
                turnId: turnId,
                mode: mode.rawValue,
                fingerprint: preview.pointFingerprint
            )
            if !res.success {
                errorText = res.error ?? "回溯失败"
                return
            }
            if mode != .filesOnly, let restored = res.promptText, !restored.isEmpty {
                onRestorePrompt(restored)
            }
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - Token Count Formatter (Web `formatTokenCount` parity)

enum CodegTokenFormatter {
    static func format(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fk", Double(count) / 1_000.0)
        }
        return "\(count)"
    }
}
