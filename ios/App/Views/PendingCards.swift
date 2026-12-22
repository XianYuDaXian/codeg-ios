import SwiftUI

struct PermissionCard: View {
    let permission: PendingPermission
    var onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: CodegTheme.s8) {
            Label(permission.toolCallTitle ?? "需要权限", systemImage: "lock.shield")
                .font(CodegTheme.body.weight(.semibold))
                .foregroundStyle(CodegTheme.text)
                .fixedSize(horizontal: false, vertical: true)
            if let queued = permission.queued, queued > 0 {
                Text("还有 \(queued) 个请求在排队")
                    .font(CodegTheme.caption)
                    .foregroundStyle(CodegTheme.textSecondary)
            }
            ForEach(Array(permission.options.enumerated()), id: \.offset) { _, option in
                Button(option.name.isEmpty ? option.optionId : option.name) {
                    onSelect(option.optionId)
                }
                .buttonStyle(.bordered)
                .tint(isReject(option.kind) ? CodegTheme.destructive : CodegTheme.accent)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        }
        .padding(CodegTheme.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CodegTheme.surface, in: RoundedRectangle(cornerRadius: CodegTheme.radiusCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CodegTheme.radiusCard, style: .continuous)
                .stroke(CodegTheme.border, lineWidth: 1)
        )
    }

    private func isReject(_ kind: String) -> Bool {
        let value = kind.lowercased()
        return value.contains("reject") || value.contains("deny") || value.contains("cancel") || value.contains("refuse")
    }
}

struct QuestionCard: View {
    let pending: PendingQuestion
    var onSubmit: ([(questionId: String, labels: [String])]) -> Void
    var onSkip: () -> Void
    @State private var picks: [String: Set<String>] = [:]
    @State private var others: [String: String] = [:]
    @State private var useOther: [String: Bool] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: CodegTheme.s12) {
            Label("需要你的选择", systemImage: "questionmark.bubble")
                .font(CodegTheme.body.weight(.semibold))
                .foregroundStyle(CodegTheme.text)
            ForEach(Array(pending.questions.enumerated()), id: \.offset) { _, spec in
                questionBlock(spec)
            }
            HStack(spacing: CodegTheme.s8) {
                Button("跳过", action: onSkip)
                    .frame(minHeight: 44)
                Spacer()
                Button("提交") { onSubmit(answers()) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit)
                    .frame(minHeight: 44)
            }
        }
        .padding(CodegTheme.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CodegTheme.surface, in: RoundedRectangle(cornerRadius: CodegTheme.radiusCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CodegTheme.radiusCard, style: .continuous)
                .stroke(CodegTheme.border, lineWidth: 1)
        )
    }

    private func questionBlock(_ spec: QuestionSpec) -> some View {
        VStack(alignment: .leading, spacing: CodegTheme.s8) {
            if let header = spec.header, !header.isEmpty {
                Text(header)
                    .font(CodegTheme.caption)
                    .foregroundStyle(CodegTheme.textSecondary)
            }
            Text(spec.question)
                .font(CodegTheme.body)
                .foregroundStyle(CodegTheme.text)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: CodegTheme.s8) {
                ForEach(Array(spec.options.enumerated()), id: \.offset) { _, option in
                    chip(spec, label: option.label, description: option.description)
                }
                otherChip(spec)
            }
            if useOther[spec.id] == true {
                if spec.isSecret == true {
                    SecureField("其他", text: otherBinding(spec.id))
                        .textFieldStyle(.roundedBorder)
                        .frame(minHeight: 44)
                } else {
                    TextField("其他", text: otherBinding(spec.id), axis: .vertical)
                        .lineLimit(1...3)
                        .textFieldStyle(.roundedBorder)
                }
            }
        }
    }

    private func chip(_ spec: QuestionSpec, label: String, description: String?) -> some View {
        let selected = picks[spec.id]?.contains(label) == true
        return Button {
            toggle(spec, label: label)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(label.isEmpty ? "选项" : label)
                    .font(CodegTheme.secondary.weight(.semibold))
                if let description, !description.isEmpty {
                    Text(description)
                        .font(CodegTheme.caption)
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 9)
            .foregroundStyle(selected ? Color.white : CodegTheme.text)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(selected ? CodegTheme.accent : CodegTheme.muted, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(CodegButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func otherChip(_ spec: QuestionSpec) -> some View {
        let selected = useOther[spec.id] == true
        return Button {
            let next = !selected
            useOther[spec.id] = next
            if next, !spec.multiSelect {
                picks[spec.id] = []
            }
        } label: {
            Text("其他")
                .font(CodegTheme.secondary.weight(.semibold))
                .foregroundStyle(selected ? Color.white : CodegTheme.text)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(selected ? CodegTheme.info : CodegTheme.muted, in: Capsule())
        }
        .buttonStyle(CodegButtonStyle())
        .accessibilityLabel("其他")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func toggle(_ spec: QuestionSpec, label: String) {
        var set = picks[spec.id] ?? []
        if spec.multiSelect {
            if set.contains(label) {
                set.remove(label)
            } else {
                set.insert(label)
            }
        } else {
            set = set == [label] ? [] : [label]
            if !set.isEmpty { useOther[spec.id] = false }
        }
        picks[spec.id] = set
    }

    private func otherBinding(_ id: String) -> Binding<String> {
        Binding(
            get: { others[id] ?? "" },
            set: { others[id] = $0 }
        )
    }

    private var canSubmit: Bool {
        for spec in pending.questions {
            if !(picks[spec.id] ?? []).isEmpty { return true }
            let other = (others[spec.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if useOther[spec.id] == true && !other.isEmpty { return true }
        }
        return false
    }

    private func answers() -> [(questionId: String, labels: [String])] {
        pending.questions.compactMap { spec in
            var labels = Array(picks[spec.id] ?? []).sorted()
            if useOther[spec.id] == true {
                let other = (others[spec.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !other.isEmpty { labels.append(other) }
            }
            if labels.isEmpty { return nil }
            return (questionId: spec.id, labels: labels)
        }
    }
}

struct PlanApprovalCard: View {
    let pending: PendingPlanApproval
    var onDecide: (_ decision: String, _ feedback: String?) -> Void
    @State private var feedback = ""
    @State private var askingChanges = false

    var body: some View {
        VStack(alignment: .leading, spacing: CodegTheme.s12) {
            Label("计划需要批准", systemImage: "list.bullet")
                .font(CodegTheme.body.weight(.semibold))
                .foregroundStyle(CodegTheme.text)
            ScrollView {
                MarkdownText(pending.planMarkdown)
            }
            .frame(maxHeight: 220)
            if askingChanges {
                TextField("想怎么改", text: $feedback, axis: .vertical)
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)
                Button("提交修改") {
                    let text = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
                    onDecide("request_changes", text.isEmpty ? nil : text)
                }
                .frame(minHeight: 44)
            }
            HStack(spacing: CodegTheme.s8) {
                Button("批准") { onDecide("approve", nil) }
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
                Button("要求修改") { askingChanges = true }
                    .frame(minHeight: 44)
                Button("放弃", role: .destructive) { onDecide("abandon", nil) }
                    .frame(minHeight: 44)
            }
        }
        .padding(CodegTheme.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CodegTheme.surface, in: RoundedRectangle(cornerRadius: CodegTheme.radiusCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CodegTheme.radiusCard, style: .continuous)
                .stroke(CodegTheme.border, lineWidth: 1)
        )
    }
}

struct ChipWrap: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: size.width, height: size.height))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct AnsweredQuestionCard: View {
    let card: QuestionPresentation
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(card.prompt, systemImage: "questionmark.bubble")
                .font(CodegTheme.secondary.weight(.semibold))
            if let answer = card.answer {
                Label(answer, systemImage: answer == "已跳过" ? "forward.end" : "checkmark.circle")
                    .font(CodegTheme.body).foregroundStyle(CodegTheme.textSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(CodegTheme.muted, in: RoundedRectangle(cornerRadius: 12))
    }
}
