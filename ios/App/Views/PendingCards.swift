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
    var availableHeight: CGFloat = 720
    @FocusState private var focusedOther: String?
    @State private var questionHeight: CGFloat = 460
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
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(pending.questions.enumerated()), id: \.offset) { _, spec in
                            questionBlock(spec).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        GeometryReader { geo in
                            Color.clear.onChange(of: geo.size.height, initial: true) { _, height in
                                if height > 0 { questionHeight = ceil(height) }
                            }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: focusedOther) { _, id in
                    if let id { reader.scrollTo("other-" + id, anchor: .bottom) }
                }
                .onChange(of: availableHeight) { _, _ in
                    if let id = focusedOther { reader.scrollTo("other-" + id, anchor: .bottom) }
                }
            }
            .frame(height: min(questionHeight, max(100, min(460, availableHeight - 292))))
            .layoutPriority(1)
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
                Group {
                    if spec.isSecret == true {
                        SecureField("请输入回答", text: otherBinding(spec.id))
                    } else {
                        TextField("请输入回答", text: otherBinding(spec.id), axis: .vertical)
                            .lineLimit(2...5)
                    }
                }
                .focused($focusedOther, equals: spec.id)
                .textFieldStyle(.plain).font(CodegTheme.body)
                .padding(12).frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                .background(CodegTheme.muted, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(CodegTheme.accent.opacity(0.65), lineWidth: 1))
                .id("other-" + spec.id)
                .onAppear { focusedOther = spec.id }
            }
        }
    }

    private func chip(_ spec: QuestionSpec, label: String, description: String?) -> some View {
        let selected = picks[spec.id]?.contains(label) == true
        return Button {
            toggle(spec, label: label)
        } label: {
            optionLabel(spec, label: label.isEmpty ? "选项" : label, subtitle: description, selected: selected)
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func optionLabel(_ spec: QuestionSpec, label: String, subtitle: String?, selected: Bool) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: spec.multiSelect ? (selected ? "checkmark.square.fill" : "square") :
                    (selected ? "checkmark.circle.fill" : "circle"))
                .font(.system(size: 16)).foregroundStyle(selected ? CodegTheme.accent : CodegTheme.textSecondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(CodegTheme.secondary.weight(.semibold)).foregroundStyle(CodegTheme.text)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(CodegTheme.caption).foregroundStyle(CodegTheme.textSecondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .lineLimit(nil).multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12).padding(.vertical, 11)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(selected ? CodegTheme.accent.opacity(0.13) : CodegTheme.muted, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? CodegTheme.accent : Color.clear, lineWidth: 1))
        .contentShape(Rectangle())
    }

    private func otherChip(_ spec: QuestionSpec) -> some View {
        let selected = useOther[spec.id] == true
        return Button {
            useOther[spec.id] = !selected
            if selected { focusedOther = nil }
            if !selected && !spec.multiSelect { picks[spec.id] = [] }
        } label: {
            optionLabel(spec, label: "其他", subtitle: nil, selected: selected)
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: false, vertical: true)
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
            if !set.isEmpty { useOther[spec.id] = false; focusedOther = nil }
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
    @Environment(\.codegPalette) private var palette
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 7) {
                    Image(systemName: "questionmark.bubble")
                    Text(card.answer == nil ? "提问" : "提问回答").fontWeight(.semibold)
                    Text(verbatim: card.answer ?? card.prompt).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
                }
                .font(CodegTheme.secondary).foregroundStyle(palette.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "已展开" : "已收起")
            .accessibilityHint(expanded ? "收起问题和选项" : "展开问题和选项")
            if expanded {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(card.questions.indices, id: \.self) { index in
                        question(card.questions[index], index: index)
                    }
                }
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(palette.border, lineWidth: 0.7))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func question(_ item: QuestionPresentation.Item, index: Int) -> some View {
        let spec = item.spec
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if card.questions.count > 1 { Text("第 \(index + 1) 题") }
                Text(spec.options.isEmpty ? "填写" : spec.multiSelect ? "多选" : "单选")
                if let header = spec.header, !header.isEmpty { Text(verbatim: header) }
            }.font(CodegTheme.caption).foregroundStyle(palette.textSecondary)
            Text(verbatim: spec.question).font(CodegTheme.body.weight(.medium)).foregroundStyle(palette.text)
            ForEach(spec.options.indices, id: \.self) { index in
                let choice = spec.options[index]
                option(choice.label, description: choice.description,
                       selected: item.selected.contains(choice.label), multiple: spec.multiSelect)
            }
            if spec.isSecret == true {
                Label("已隐藏私密回答", systemImage: "lock.fill").font(CodegTheme.caption)
            } else if !item.other.isEmpty || (item.allowOther && !spec.options.isEmpty) {
                option(spec.options.isEmpty ? "回答" : "其他", description: item.other.joined(separator: "\n"),
                       selected: !item.other.isEmpty, multiple: spec.multiSelect)
            }
        }
    }

    private func option(_ label: String, description: String?, selected: Bool, multiple: Bool) -> some View {
        let title = QuestionPresentation.optionTitle(label)
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: multiple ? (selected ? "checkmark.square.fill" : "square") :
                    (selected ? "checkmark.circle.fill" : "circle"))
                .foregroundStyle(selected ? palette.accent : palette.textTertiary)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: title).font(CodegTheme.secondary.weight(.semibold))
                    if title != label { Text("推荐").font(CodegTheme.micro).foregroundStyle(palette.accent).fixedSize() }
                }
                if let description, !description.isEmpty {
                    Text(verbatim: description).font(CodegTheme.caption).foregroundStyle(palette.textSecondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(palette.text).padding(10)
        .background(selected ? palette.accentSoft : palette.elevated, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? palette.accent : palette.border, lineWidth: 0.7))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
