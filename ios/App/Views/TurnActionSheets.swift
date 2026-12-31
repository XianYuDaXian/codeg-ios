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

/// Grok 原生三模式回溯面板 / 其他智能体编辑回溯面板：
/// Grok 会话调用原生 `acp_rewind`（支持仅对话、对话与文件、仅文件三种模式及变更/冲突预览）；
/// 其他支持回溯的智能体则通过 `acp_send_prompt(rewind:)` 原子截断并重发。
struct GrokRewindSheet: View {
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var session: ChatSession
    let turnId: String
    var onRestorePrompt: (String) -> Void

    // Grok 原生三模式回溯状态
    @State private var selectedMode: GrokRewindModeOption = .conversationOnly
    @State private var previewResult: GrokRewindResult?
    @State private var loadingPreview = false

    // 通用编辑并回溯状态
    @State private var userTurnId: String = ""
    @State private var originalText: String = ""
    @State private var editedText: String = ""
    @State private var restoreFiles = false

    @State private var executing = false
    @State private var stoppingId: String?
    @State private var errorText: String?

    private var isGrokNativeRewind: Bool {
        session.agentType.lowercased() == "grok"
    }

    private var runningTasks: [AsyncTaskRecord] {
        session.asyncTasks.filter { $0.isRunning }
    }

    private var isBusy: Bool {
        session.isPrompting || !runningTasks.isEmpty
    }

    private var resolvedTargetTurnId: String {
        userTurnId.isEmpty ? turnId : userTurnId
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if isGrokNativeRewind {
                        grokNativeRewindBody
                    } else {
                        editAndResendBody
                    }
                }
                .padding(16)
            }
            .background(palette.background.ignoresSafeArea())
            .navigationTitle(isGrokNativeRewind ? "从此处回溯" : "编辑并回溯")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if let ctx = session.findUserContextForTurn(turnId) {
                    userTurnId = ctx.id
                    originalText = ctx.text
                    if editedText.isEmpty { editedText = ctx.text }
                } else {
                    userTurnId = turnId
                    if !isGrokNativeRewind {
                        errorText = "未能定位到对应的用户提问，请先加载完整对话后再试。"
                    }
                }
            }
            .task(id: "\(isGrokNativeRewind)|\(selectedMode.rawValue)|\(isBusy)|\(resolvedTargetTurnId)") {
                guard isGrokNativeRewind else { return }
                await loadGrokPreview()
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private var grokNativeRewindBody: some View {
        Text("选择回溯范围并预览受影响的文件改动，确认后会将原提问恢复到输入框以便修改重发。")
            .font(CodegTheme.secondary)
            .foregroundStyle(palette.textSecondary)

        if isBusy {
            busySection
        }

        VStack(spacing: 8) {
            ForEach(GrokRewindModeOption.allCases, id: \.self) { option in
                let isSelected = selectedMode == option
                Button {
                    guard !executing, selectedMode != option else { return }
                    selectedMode = option
                    previewResult = nil
                    errorText = nil
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                            .font(.system(size: 16))
                            .foregroundStyle(isSelected ? palette.accent : palette.textTertiary)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(option.label)
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(palette.text)
                            Text(option.subtitle)
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(isSelected ? palette.accentSoft.opacity(0.65) : palette.elevated,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(isSelected ? palette.accent.opacity(0.6) : palette.border, lineWidth: isSelected ? 1 : 0.6)
                    )
                }
                .buttonStyle(CodegButtonStyle())
                .disabled(executing)
            }
        }

        if selectedMode != .conversationOnly {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.destructive)
                Text("已选择还原文件，该回合之后的工作区文件改动将被回退。")
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.destructive)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.destructive.opacity(0.1), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }

        if loadingPreview && !isBusy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在检查回溯点与文件变更…")
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.textSecondary)
            }
            .padding(.vertical, 4)
        }

        if let preview = previewResult, selectedMode != .conversationOnly {
            let affectedFiles = preview.cleanFiles + preview.conflicts
            if !affectedFiles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("受影响文件（\(affectedFiles.count)）")
                        .font(CodegTheme.caption.weight(.semibold))
                        .foregroundStyle(palette.textTertiary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(affectedFiles, id: \.self) { path in
                                let isConflict = preview.conflicts.contains(path)
                                HStack(spacing: 6) {
                                    Image(systemName: isConflict ? "exclamationmark.circle.fill" : "doc.text")
                                        .font(.system(size: 11))
                                        .foregroundStyle(isConflict ? palette.destructive : palette.textSecondary)
                                    Text(path)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(isConflict ? palette.destructive : palette.text)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 150)
                    if !preview.conflicts.isEmpty {
                        Text("部分文件在工作区被外部修改，继续执行将会覆盖这些本地改动。")
                            .font(CodegTheme.caption)
                            .foregroundStyle(palette.destructive)
                            .padding(.top, 4)
                    }
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))
            } else if !loadingPreview && errorText == nil {
                Text("此回合之后没有需要还原的文件变更。")
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.textSecondary)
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

            let canConfirm = !executing && !isBusy && !loadingPreview && previewResult != nil && errorText == nil
            Button {
                Task { await performGrokExecute() }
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
                .background(selectedMode != .conversationOnly ? palette.destructive : palette.accent,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .opacity(canConfirm ? 1 : 0.4)
            }
            .buttonStyle(CodegButtonStyle())
            .disabled(!canConfirm)
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var editAndResendBody: some View {
        Text("将当前会话截断到该轮提问之前，并立即发送下方编辑后的消息。")
            .font(CodegTheme.secondary)
            .foregroundStyle(palette.textSecondary)

        if isBusy {
            busySection
        }

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("编辑提问内容")
                    .font(CodegTheme.caption.weight(.semibold))
                    .foregroundStyle(palette.textTertiary)
                Spacer()
                if !originalText.isEmpty && editedText != originalText {
                    Button("恢复原文") {
                        editedText = originalText
                    }
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.accent)
                }
            }
            TextEditor(text: $editedText)
                .font(.system(size: 14.5))
                .foregroundStyle(palette.text)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 110, maxHeight: 220)
                .padding(10)
                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))
        }

        Toggle(isOn: $restoreFiles) {
            VStack(alignment: .leading, spacing: 2) {
                Text("同时恢复该轮之后修改的文件")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.text)
                Text("仅当当前智能体支持文件回滚时生效，未提交改动可能被覆盖。")
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.textSecondary)
            }
        }
        .tint(palette.destructive)
        .padding(12)
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))

        if restoreFiles {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.destructive)
                Text("已开启文件还原，该轮之后的工作区文件修改将被回退。")
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.destructive)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.destructive.opacity(0.1), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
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

            let canConfirm = !executing && !isBusy && !userTurnId.isEmpty
                && !editedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            Button {
                Task { await performExecute() }
            } label: {
                HStack(spacing: 6) {
                    if executing {
                        ProgressView().controlSize(.small).tint(palette.sendForeground)
                    } else {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    Text("回溯并重发")
                }
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(palette.sendForeground)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(restoreFiles ? palette.destructive : palette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .opacity(canConfirm ? 1 : 0.4)
            }
            .buttonStyle(CodegButtonStyle())
            .disabled(!canConfirm)
        }
        .padding(.top, 4)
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

    private func loadGrokPreview() async {
        guard !isBusy else {
            loadingPreview = false
            previewResult = nil
            return
        }
        loadingPreview = true
        previewResult = nil
        errorText = nil
        defer { loadingPreview = false }
        do {
            let result = try await session.rewindGrok(
                turnId: resolvedTargetTurnId,
                mode: selectedMode.rawValue,
                execute: false,
                expectedFingerprint: nil
            )
            guard !Task.isCancelled else { return }
            previewResult = result
            errorText = result.conflicts.isEmpty ? result.error : nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorText = error.localizedDescription
        }
    }

    private func performGrokExecute() async {
        guard !executing, !isBusy, !loadingPreview, let preview = previewResult, errorText == nil else { return }
        executing = true
        defer { executing = false }
        do {
            let result = try await session.rewindGrok(
                turnId: resolvedTargetTurnId,
                mode: selectedMode.rawValue,
                execute: true,
                expectedFingerprint: preview.pointFingerprint
            )
            if !result.success {
                errorText = result.error ?? "回溯执行失败，请重试"
                return
            }
            if selectedMode != .filesOnly, let restored = result.promptText, !restored.isEmpty {
                onRestorePrompt(restored)
            }
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func performExecute() async {
        guard !executing, !isBusy, !userTurnId.isEmpty else { return }
        executing = true
        errorText = nil
        defer { executing = false }
        do {
            try await session.rewindAndResend(
                userTurnId: userTurnId,
                originalText: originalText,
                newText: editedText,
                restoreFiles: restoreFiles
            )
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
