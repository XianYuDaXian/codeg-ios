import SwiftUI

// MARK: - Personal Agent Cross-Session Notice Card Router (Web `notice-card.tsx` parity)

struct PANoticeCardRouter: View {
    @Environment(\.codegPalette) private var palette
    let row: PATimelineRow
    let dispatchesById: [Int: PADispatchInfo]
    let dispatchConversationIds: [Int: Int]
    var onActNotice: (_ action: String, _ text: String?) -> Void
    var onOpenConversation: (_ conversationId: Int, _ title: String?, _ agentType: String?) -> Void

    private var noticeKind: String {
        (row.data?["notice"]?.stringValue ?? "").lowercased()
    }

    var body: some View {
        switch noticeKind {
        case "check":
            PACheckNoticeCard(
                row: row,
                dispatchesById: dispatchesById,
                dispatchConversationIds: dispatchConversationIds,
                onRecheck: { onActNotice("recheck", nil) },
                onOpenConversation: onOpenConversation
            )
        case "proposal", "uncertain":
            PAProposalNoticeCard(
                row: row,
                isUncertain: noticeKind == "uncertain",
                dispatchesById: dispatchesById,
                dispatchConversationIds: dispatchConversationIds,
                onAct: { action in onActNotice(action, nil) },
                onOpenConversation: onOpenConversation
            )
        case "acceptance":
            PAAcceptanceNoticeCard(
                row: row,
                dispatchesById: dispatchesById,
                dispatchConversationIds: dispatchConversationIds,
                onAct: { action in onActNotice(action, nil) },
                onOpenConversation: onOpenConversation
            )
        case "choice", "ask":
            PAChoiceNoticeCard(
                row: row,
                dispatchesById: dispatchesById,
                dispatchConversationIds: dispatchConversationIds,
                onAct: { action, text in onActNotice(action, text) },
                onOpenConversation: onOpenConversation
            )
        default:
            PAGenericCrossSessionNoticeCard(
                row: row,
                noticeKind: noticeKind,
                dispatchesById: dispatchesById,
                dispatchConversationIds: dispatchConversationIds,
                onAct: { action in onActNotice(action, nil) },
                onOpenConversation: onOpenConversation
            )
        }
    }
}

// MARK: - 1. Fact-Check Card (Exact parity with Web `check-card.tsx` & Screenshot)

private struct PACheckNoticeCard: View {
    @Environment(\.codegPalette) private var palette
    let row: PATimelineRow
    let dispatchesById: [Int: PADispatchInfo]
    let dispatchConversationIds: [Int: Int]
    var onRecheck: () -> Void
    var onOpenConversation: (_ conversationId: Int, _ title: String?, _ agentType: String?) -> Void

    @State private var expandedMessage = false
    @State private var acting = false

    private var data: [String: PAJsonValue] { row.data ?? [:] }

    private var state: String {
        let raw = data["state"]?.stringValue ?? "checking"
        return (raw == "done" || raw == "failed" || raw == "checking") ? raw : "checking"
    }

    private var verdict: String? {
        guard let v = data["verdict"]?.stringValue,
              ["true", "false", "partly", "unsure"].contains(v) else { return nil }
        return v
    }

    private var quote: String? {
        guard let q = data["quote"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty else { return nil }
        return q
    }

    private var messageText: String {
        data["message"]?.stringValue ?? ""
    }

    private var askedText: String? {
        guard let a = data["asked"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty else { return nil }
        return a
    }

    private var evidenceText: String? {
        guard let e = data["evidence"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !e.isEmpty else { return nil }
        return e
    }

    private var noteText: String? {
        MessageCheckFormatter.noteText(data["note"]?.stringValue)
    }

    private var sourceConversationId: Int? {
        data["conversation_id"]?.intValue
    }

    private var sourceConversationTitle: String? {
        guard let t = data["conversation_title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    private var processConversationId: Int? {
        if let direct = data["check_conversation_id"]?.intValue, direct > 0 { return direct }
        if let did = data["dispatch_id"]?.intValue {
            if let info = dispatchesById[did], let cid = info.conversationId, cid > 0 { return cid }
            if let mapped = dispatchConversationIds[did], mapped > 0 { return mapped }
        }
        return nil
    }

    private var processAgentType: String? {
        guard let did = data["dispatch_id"]?.intValue else { return nil }
        return dispatchesById[did]?.agentType
    }

    private var headlineText: String {
        let titlePart = sourceConversationTitle.map { "「\($0)」" } ?? "一个会话"
        let isSentence = quote != nil
        switch state {
        case "checking":
            return isSentence ? "正在核查\(titlePart)里的一句话" : "正在核查\(titlePart)里的一条消息"
        case "done":
            return isSentence ? "核查了\(titlePart)里的一句话" : "核查了\(titlePart)里的一条消息"
        default:
            return isSentence ? "\(titlePart)里的一句话没核查完" : "\(titlePart)里的一条消息没核查完"
        }
    }

    private var verdictWord: String {
        MessageCheckFormatter.verdictLabel(state: state, verdict: verdict)
    }

    private var verdictTint: Color {
        switch verdict {
        case "true": return palette.success
        case "false": return palette.destructive
        case "partly": return palette.warning
        default: return palette.textSecondary
        }
    }

    var body: some View {
        let cyan = Color(red: 0.16, green: 0.64, blue: 0.70)
        VStack(alignment: .leading, spacing: 0) {
            // Cyan header band
            HStack(spacing: 7) {
                if state == "checking" {
                    ProgressView().controlSize(.mini).tint(cyan)
                } else {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 13, weight: .semibold))
                }
                Text(MessageCheckFormatter.headingLabel(state: state))
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if let ts = shortTime(row.createdAt) {
                    Text(ts)
                        .font(CodegTheme.micro.monospacedDigit())
                        .opacity(0.75)
                }
            }
            .foregroundStyle(cyan)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(cyan.opacity(0.14))

            // Band 1: Headline + verdict badge + optional note
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) {
                    Text(headlineText)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if state == "done", verdict != nil {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.shield")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(verdictWord)
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(verdictTint)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(verdictTint.opacity(0.16), in: Capsule())
                        .overlay(Capsule().stroke(verdictTint.opacity(0.35), lineWidth: 0.6))
                    }
                }
                if let noteText {
                    Text(noteText)
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)

            // Band 2: Checked message / sentence
            if quote != nil || !messageText.isEmpty {
                Divider().overlay(palette.border.opacity(0.65))
                VStack(alignment: .leading, spacing: 8) {
                    Text(quote != nil ? "被核查的一句" : "被核查的消息")
                        .font(CodegTheme.caption.weight(.medium))
                        .foregroundStyle(palette.textTertiary)

                    if let askedText {
                        HStack(alignment: .top, spacing: 10) {
                            Text("它回答的是")
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textTertiary)
                                .fixedSize()
                            Text(askedText)
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        if let quote {
                            Text(quote)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(palette.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !messageText.isEmpty && (quote == nil || expandedMessage) {
                            Text(messageText)
                                .font(.system(size: quote != nil ? 12.5 : 14))
                                .foregroundStyle(quote != nil ? palette.textSecondary : palette.text)
                                .lineLimit(expandedMessage ? nil : 4)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !messageText.isEmpty && (quote != nil || messageText.count > 120) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    expandedMessage.toggle()
                                }
                            } label: {
                                HStack(spacing: 3) {
                                    Text(expandedMessage ? "收起" : "展开")
                                    Image(systemName: expandedMessage ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 9.5, weight: .semibold))
                                }
                                .font(CodegTheme.caption.weight(.medium))
                                .foregroundStyle(palette.textSecondary)
                            }
                            .buttonStyle(CodegButtonStyle())
                        }
                    }
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(palette.borderStrong)
                            .frame(width: 2)
                    }
                }
                .padding(14)
            }

            // Band 3: Evidence
            if state == "done" {
                Divider().overlay(palette.border.opacity(0.65))
                VStack(alignment: .leading, spacing: 6) {
                    Text("证据")
                        .font(CodegTheme.caption.weight(.medium))
                        .foregroundStyle(palette.textTertiary)
                    if let evidenceText {
                        ScrollView {
                            Text(evidenceText)
                                .font(.system(size: 12.5))
                                .foregroundStyle(palette.text.opacity(0.92))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxHeight: 220)
                    } else {
                        Text("没有给出证据。")
                            .font(CodegTheme.caption)
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                .padding(14)
            }

            // Bottom action buttons: [打开原会话] [重新核查] [看核查过程]
            Divider().overlay(palette.border.opacity(0.65))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let sourceId = sourceConversationId, sourceId > 0 {
                        Button {
                            onOpenConversation(sourceId, sourceConversationTitle ?? "原会话", nil)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("打开原会话")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(palette.text)
                            .padding(.horizontal, 13)
                            .frame(height: 32)
                            .background(palette.surface, in: Capsule())
                            .overlay(Capsule().stroke(palette.border, lineWidth: 0.6))
                        }
                        .buttonStyle(CodegButtonStyle())
                    }

                    Button {
                        acting = true
                        onRecheck()
                        Task {
                            try? await Task.sleep(nanoseconds: 800_000_000)
                            acting = false
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if acting {
                                ProgressView().controlSize(.mini).tint(palette.textSecondary)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            Text("重新核查")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 11)
                        .frame(height: 32)
                        .background(palette.background.opacity(0.5), in: Capsule())
                        .overlay(Capsule().stroke(palette.border.opacity(0.6), lineWidth: 0.5))
                    }
                    .buttonStyle(CodegButtonStyle())
                    .disabled(acting || state == "checking")
                    .opacity((acting || state == "checking") ? 0.45 : 1)

                    if let procId = processConversationId, procId > 0 {
                        Button {
                            onOpenConversation(procId, "核查过程", processAgentType)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "doc.text.magnifyingglass")
                                    .font(.system(size: 11.5, weight: .medium))
                                Text("看核查过程")
                                    .font(.system(size: 13, weight: .medium))
                            }
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 11)
                            .frame(height: 32)
                            .background(palette.accentSoft, in: Capsule())
                        }
                        .buttonStyle(CodegButtonStyle())
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.6))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func shortTime(_ iso: String) -> String? {
        guard let d = ChineseTime.parseDate(iso) else { return nil }
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df.string(from: d)
    }
}

// MARK: - 2. Proposal / Uncertain Action Card (`proposal`, `uncertain`)

private struct PAProposalNoticeCard: View {
    @Environment(\.codegPalette) private var palette
    let row: PATimelineRow
    let isUncertain: Bool
    let dispatchesById: [Int: PADispatchInfo]
    let dispatchConversationIds: [Int: Int]
    var onAct: (String) -> Void
    var onOpenConversation: (_ conversationId: Int, _ title: String?, _ agentType: String?) -> Void

    private var data: [String: PAJsonValue] { row.data ?? [:] }
    private var display: [String: PAJsonValue] { data["display"]?.objectValue ?? [:] }

    private var state: String {
        (data["state"]?.stringValue ?? row.status ?? "open").lowercased()
    }

    private var linkedConversationId: Int? {
        for key in ["conversation_id", "target_conversation_id"] {
            if let v = data[key]?.intValue, v > 0 { return v }
            if let v = display[key]?.intValue, v > 0 { return v }
        }
        if let did = data["dispatch_id"]?.intValue ?? display["dispatch_id"]?.intValue {
            return dispatchesById[did]?.conversationId ?? dispatchConversationIds[did]
        }
        return nil
    }

    private var titleText: String {
        display["title"]?.stringValue
            ?? data["title"]?.stringValue
            ?? (isUncertain ? "需要确认的操作" : "待批准的派发建议")
    }

    private var promptText: String {
        display["prompt"]?.stringValue
            ?? data["prompt"]?.stringValue
            ?? row.body
    }

    private var statusBadge: (label: String, color: Color)? {
        switch state {
        case "running", "executing": return ("执行中", palette.accent)
        case "done", "approved", "completed": return ("已执行", palette.success)
        case "dismissed", "cancelled", "rejected": return ("已取消", palette.textTertiary)
        case "uncertain": return ("结果不确定", palette.warning)
        default: return nil
        }
    }

    var body: some View {
        let tint = isUncertain ? palette.warning : palette.accent
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: isUncertain ? "exclamationmark.circle" : "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                Text(isUncertain ? "操作结果待确认" : "行动建议")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if let badge = statusBadge {
                    Text(badge.label)
                        .font(CodegTheme.micro.weight(.semibold))
                        .foregroundStyle(badge.color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(badge.color.opacity(0.16), in: Capsule())
                }
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(tint.opacity(0.14))

            VStack(alignment: .leading, spacing: 8) {
                Text(titleText)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.text)
                if !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && promptText != titleText {
                    Text(promptText)
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(6)
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(palette.borderStrong).frame(width: 2)
                        }
                }
            }
            .padding(14)

            Divider().overlay(palette.border.opacity(0.65))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if state == "open" || state == "uncertain" {
                        Button {
                            onAct("approve")
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: isUncertain ? "arrow.clockwise" : "checkmark")
                                    .font(.system(size: 11.5, weight: .bold))
                                Text(isUncertain ? "再发一次" : "执行")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(palette.sendForeground)
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .background(palette.accent, in: Capsule())
                        }
                        .buttonStyle(CodegButtonStyle())

                        Button {
                            onAct("dismiss")
                        } label: {
                            Text(isUncertain ? "先不管" : "暂不")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                                .background(palette.surface, in: Capsule())
                                .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))
                        }
                        .buttonStyle(CodegButtonStyle())
                    }

                    if let cid = linkedConversationId, cid > 0 {
                        Button {
                            onOpenConversation(cid, titleText, display["agent_type"]?.stringValue)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("查看会话")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(palette.text)
                            .padding(.horizontal, 13)
                            .frame(height: 32)
                            .background(palette.surface, in: Capsule())
                            .overlay(Capsule().stroke(palette.border, lineWidth: 0.6))
                        }
                        .buttonStyle(CodegButtonStyle())
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.6))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - 3. Acceptance Check Card (`acceptance`)

private struct PAAcceptanceNoticeCard: View {
    @Environment(\.codegPalette) private var palette
    let row: PATimelineRow
    let dispatchesById: [Int: PADispatchInfo]
    let dispatchConversationIds: [Int: Int]
    var onAct: (String) -> Void
    var onOpenConversation: (_ conversationId: Int, _ title: String?, _ agentType: String?) -> Void

    private var data: [String: PAJsonValue] { row.data ?? [:] }

    private var verdict: String? { data["verdict"]?.stringValue }
    private var verdictLabel: String {
        switch verdict {
        case "pass": return "通过"
        case "fail": return "未通过"
        case "unverified": return "未核实"
        default: return "待定"
        }
    }
    private var verdictColor: Color {
        switch verdict {
        case "pass": return palette.success
        case "fail": return palette.destructive
        default: return palette.warning
        }
    }

    private func convId(dispatchKey: String, directKey: String? = nil) -> Int? {
        if let directKey, let v = data[directKey]?.intValue, v > 0 { return v }
        if let did = data[dispatchKey]?.intValue {
            return dispatchesById[did]?.conversationId ?? dispatchConversationIds[did]
        }
        return nil
    }

    var body: some View {
        let title = data["title"]?.stringValue ?? (row.body.split(separator: "\n").first.map(String.init) ?? "任务验收")
        let reason = data["reason"]?.stringValue ?? data["summary"]?.stringValue
        let workConv = convId(dispatchKey: "work_dispatch_id", directKey: "conversation_id")
        let checkConv = convId(dispatchKey: "check_dispatch_id", directKey: "check_conversation_id")
        let state = (data["state"]?.stringValue ?? "open").lowercased()

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "checkmark.seal")
                    .font(.system(size: 13, weight: .semibold))
                Text("成果验收")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Text(verdictLabel)
                    .font(CodegTheme.micro.weight(.semibold))
                    .foregroundStyle(verdictColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(verdictColor.opacity(0.16), in: Capsule())
            }
            .foregroundStyle(verdictColor)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(verdictColor.opacity(0.13))

            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.text)
                if let reason, !reason.isEmpty {
                    Text(reason)
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !row.body.isEmpty && row.body != title {
                    Text(row.body)
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)

            Divider().overlay(palette.border.opacity(0.65))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let workConv, workConv > 0 {
                        Button {
                            onOpenConversation(workConv, title, nil)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
                                Text("查看工作会话").font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(palette.text)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(palette.surface, in: Capsule())
                            .overlay(Capsule().stroke(palette.border, lineWidth: 0.6))
                        }
                        .buttonStyle(CodegButtonStyle())
                    }
                    if let checkConv, checkConv > 0 {
                        Button {
                            onOpenConversation(checkConv, "验收过程", nil)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.text.magnifyingglass").font(.system(size: 11.5))
                                Text("看验收过程").font(.system(size: 13, weight: .medium))
                            }
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(palette.accentSoft, in: Capsule())
                        }
                        .buttonStyle(CodegButtonStyle())
                    }
                    if state == "open" {
                        Button {
                            onAct("recheck")
                        } label: {
                            Text("重新核查")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                                .padding(.horizontal, 11)
                                .frame(height: 32)
                                .background(palette.surface, in: Capsule())
                                .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))
                        }
                        .buttonStyle(CodegButtonStyle())
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.6))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - 4. Choice / Ask Card (`choice`, `ask`)

private struct PAChoiceNoticeCard: View {
    @Environment(\.codegPalette) private var palette
    let row: PATimelineRow
    let dispatchesById: [Int: PADispatchInfo]
    let dispatchConversationIds: [Int: Int]
    var onAct: (_ action: String, _ text: String?) -> Void
    var onOpenConversation: (_ conversationId: Int, _ title: String?, _ agentType: String?) -> Void

    private var data: [String: PAJsonValue] { row.data ?? [:] }

    var body: some View {
        let question = data["question"]?.stringValue ?? data["title"]?.stringValue ?? row.body
        let options = data["options"]?.arrayValue ?? []
        let state = (data["state"]?.stringValue ?? "open").lowercased()
        let picked = data["picked"]?.stringValue ?? data["answer"]?.stringValue
        let linkedConv = data["conversation_id"]?.intValue
            ?? data["dispatch_id"]?.intValue.flatMap { dispatchesById[$0]?.conversationId ?? dispatchConversationIds[$0] }

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "questionmark.bubble")
                    .font(.system(size: 13, weight: .semibold))
                Text("等待你选择")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if let picked, !picked.isEmpty {
                    Text("已选：\(picked)")
                        .font(CodegTheme.micro.weight(.semibold))
                        .foregroundStyle(palette.success)
                }
            }
            .foregroundStyle(palette.accent)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(palette.accentSoft)

            VStack(alignment: .leading, spacing: 10) {
                if !question.isEmpty {
                    Text(question)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !options.isEmpty && state == "open" {
                    VStack(spacing: 6) {
                        ForEach(Array(options.enumerated()), id: \.offset) { _, opt in
                            let optId = opt["id"]?.stringValue ?? opt["value"]?.stringValue ?? opt["label"]?.stringValue ?? ""
                            let label = opt["label"]?.stringValue ?? optId
                            let desc = opt["description"]?.stringValue
                            if !label.isEmpty {
                                Button {
                                    onAct(optId, label)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(label)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(palette.text)
                                        if let desc, !desc.isEmpty {
                                            Text(desc)
                                                .font(CodegTheme.caption)
                                                .foregroundStyle(palette.textSecondary)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.6))
                                }
                                .buttonStyle(CodegButtonStyle())
                            }
                        }
                    }
                }
                if let linkedConv, linkedConv > 0 {
                    Button {
                        onOpenConversation(linkedConv, "相关会话", nil)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
                            Text("查看相关会话").font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(palette.accent)
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            }
            .padding(14)
        }
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.6))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - 5. Enhanced Generic Cross-Session Notice Card (PR / Forge / Memory / Reminder / Plan / Fallback)

private struct PAGenericCrossSessionNoticeCard: View {
    @Environment(\.codegPalette) private var palette
    let row: PATimelineRow
    let noticeKind: String
    let dispatchesById: [Int: PADispatchInfo]
    let dispatchConversationIds: [Int: Int]
    var onAct: (String) -> Void
    var onOpenConversation: (_ conversationId: Int, _ title: String?, _ agentType: String?) -> Void

    @State private var expanded = false

    private var data: [String: PAJsonValue] { row.data ?? [:] }

    private var headerMeta: (icon: String, label: String, color: Color) {
        switch noticeKind {
        case "pr": return ("arrow.triangle.pull", "PR 动态", Color(red: 0.28, green: 0.58, blue: 0.94))
        case "forge": return ("hammer", "仓库动态", Color(red: 0.28, green: 0.58, blue: 0.94))
        case "reminder": return ("alarm", "事项提醒", palette.warning)
        case "memory", "tidy": return ("brain", "记忆更新", Color(red: 0.62, green: 0.44, blue: 0.92))
        case "skill": return ("wand.and.stars", "技能更新", Color(red: 0.20, green: 0.66, blue: 0.56))
        case "plan": return ("list.bullet.clipboard", "执行计划", palette.accent)
        case "stopped": return ("stop.circle", "已停止的任务", palette.textSecondary)
        case "changed": return ("slider.horizontal.3", "设置已更新", palette.textSecondary)
        case "brief": return ("newspaper", "简报", Color(red: 0.20, green: 0.66, blue: 0.56))
        default: return ("bell.badge", "提醒", Color(red: 0.62, green: 0.44, blue: 0.92))
        }
    }

    private var linkedConversation: (id: Int, title: String?, agent: String?)? {
        for key in ["conversation_id", "check_conversation_id", "source_conversation_id"] {
            if let id = data[key]?.intValue, id > 0 {
                return (id, data["conversation_title"]?.stringValue ?? data["title"]?.stringValue, nil)
            }
        }
        for dKey in ["dispatch_id", "work_dispatch_id", "check_dispatch_id"] {
            if let did = data[dKey]?.intValue {
                if let info = dispatchesById[did], let cid = info.conversationId, cid > 0 {
                    return (cid, info.title, info.agentType)
                }
                if let cid = dispatchConversationIds[did], cid > 0 {
                    return (cid, data["title"]?.stringValue, nil)
                }
            }
        }
        return nil
    }

    var body: some View {
        let meta = headerMeta
        let title = data["title"]?.stringValue ?? data["heading"]?.stringValue ?? row.body
        let items = data["items"]?.arrayValue ?? []
        let muted = row.status == "muted" || row.status == "dismissed" || data["muted"]?.boolValue == true
        let visibleItems = expanded ? items : Array(items.prefix(3))
        let hiddenCount = max(0, items.count - visibleItems.count)

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: meta.icon)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(items.isEmpty ? meta.label : "\(meta.label) · \(items.count) 条")
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                if let d = ChineseTime.parseDate(row.createdAt) {
                    Text(formatHM(d))
                        .font(CodegTheme.micro.monospacedDigit())
                        .opacity(0.75)
                }
            }
            .foregroundStyle(meta.color)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(meta.color.opacity(0.14))

            if !visibleItems.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(visibleItems.enumerated()), id: \.offset) { idx, item in
                        let name = item["title"]?.stringValue ?? item["name"]?.stringValue ?? item["label"]?.stringValue ?? "条目 \(idx + 1)"
                        let subtitle = item["subtitle"]?.stringValue ?? item["since"]?.stringValue ?? item["detail"]?.stringValue
                        let path = item["path"]?.stringValue
                        VStack(alignment: .leading, spacing: 3) {
                            Text(name)
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(palette.text)
                            if let subtitle, !subtitle.isEmpty {
                                Text(subtitle)
                                    .font(CodegTheme.caption)
                                    .foregroundStyle(palette.textSecondary)
                            }
                            if let path, !path.isEmpty {
                                Text(path)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(palette.textTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        if idx < visibleItems.count - 1 {
                            Divider().overlay(palette.border.opacity(0.6))
                        }
                    }
                    if hiddenCount > 0 || (expanded && items.count > 3) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                        } label: {
                            Text(expanded ? "收起" : "展开全部（还有 \(hiddenCount) 条）")
                                .font(CodegTheme.caption.weight(.semibold))
                                .foregroundStyle(palette.text)
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .background(palette.surface, in: Capsule())
                        }
                        .buttonStyle(CodegButtonStyle())
                    }
                }
                .padding(14)
            } else if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                MarkdownText(title)
                    .padding(14)
            }

            Divider().overlay(palette.border.opacity(0.7))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    if let linked = linkedConversation {
                        Button {
                            onOpenConversation(linked.id, linked.title, linked.agent)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
                                Text("查看相关会话").font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(palette.text)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(palette.surface, in: Capsule())
                            .overlay(Capsule().stroke(palette.border, lineWidth: 0.6))
                        }
                        .buttonStyle(CodegButtonStyle())
                    }

                    if (noticeKind == "memory" || noticeKind == "tidy") && row.status != "undone" {
                        Button { onAct("undo") } label: {
                            Label("撤销", systemImage: "arrow.uturn.backward")
                                .font(CodegTheme.caption.weight(.medium))
                                .foregroundStyle(palette.textSecondary)
                        }
                        .buttonStyle(CodegButtonStyle())
                    }

                    if muted {
                        Label("已静音，此类不再提醒", systemImage: "bell.slash")
                            .font(CodegTheme.caption)
                            .foregroundStyle(palette.textTertiary)
                    } else {
                        Button { onAct("dismiss") } label: {
                            Label("忽略", systemImage: "xmark.circle")
                                .font(CodegTheme.caption.weight(.medium))
                                .foregroundStyle(palette.textSecondary)
                        }
                        .buttonStyle(CodegButtonStyle())

                        Button { onAct("mute_kind") } label: {
                            Label("此类不再提醒", systemImage: "bell.slash")
                                .font(CodegTheme.caption.weight(.medium))
                                .foregroundStyle(palette.textSecondary)
                        }
                        .buttonStyle(CodegButtonStyle())
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.6))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func formatHM(_ date: Date) -> String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df.string(from: date)
    }
}
