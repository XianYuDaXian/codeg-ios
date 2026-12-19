import SwiftUI

struct ConversationListView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var path: [ChatRoute]
    var openSheet: (RootSheet) -> Void
    @State private var query = ""
    @State private var showAgents = false

    var body: some View {
        List {
            if !model.inbox.isEmpty {
                Section {
                    Label("收件箱有 \(model.inbox.count) 项可导入", systemImage: "tray.full")
                        .font(CodegTheme.secondary)
                        .foregroundStyle(CodegTheme.textSecondary)
                        .accessibilityLabel("分享收件箱有 \(model.inbox.count) 个项目")
                }
            }
            if let error = model.listError {
                Section {
                    VStack(alignment: .leading, spacing: CodegTheme.s8) {
                        Text(error)
                            .font(CodegTheme.secondary)
                            .foregroundStyle(CodegTheme.destructive)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("重试") {
                            Task { await model.refresh() }
                        }
                        .frame(minHeight: 44)
                    }
                }
            }
            if model.isLoadingList && model.conversations.isEmpty && model.listError == nil {
                Section {
                    HStack(spacing: CodegTheme.s8) {
                        ProgressView()
                        Text("正在加载会话")
                            .font(CodegTheme.secondary)
                            .foregroundStyle(CodegTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
            } else if filtered.isEmpty {
                Section {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView(
                            "还没有会话",
                            systemImage: "bubble.left.and.bubble.right",
                            description: Text("点右上角加号，选一个代理开始。")
                        )
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
            } else {
                if !pinned.isEmpty {
                    Section("置顶") {
                        ForEach(pinned) { conversation in
                            link(conversation)
                        }
                    }
                }
                if !others.isEmpty {
                    Section("全部") {
                        ForEach(others) { conversation in
                            link(conversation)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(CodegTheme.background)
        .navigationTitle("会话")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜索会话")
        .refreshable { await model.refresh() }
        .toolbar { toolbar }
        .toolbarBackground(CodegTheme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .sheet(isPresented: $showAgents) {
            AgentPickerSheet { agent in
                path.append(ChatRoute(conversationId: nil, agentType: agent))
            }
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            ServerMenuButton { openSheet(.switcher) }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showAgents = true
            } label: {
                Image(systemName: "plus")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())
            .disabled(!model.hasToken)
            .accessibilityLabel("新对话")
        }
    }

    private var filtered: [DbConversationSummary] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return model.conversations }
        return model.conversations.filter { conversation in
            let title = (conversation.title ?? "").lowercased()
            let agent = conversation.agentType.lowercased()
            let folder = folderName(conversation).lowercased()
            return title.contains(needle) || agent.contains(needle) || folder.contains(needle)
        }
    }

    private var pinned: [DbConversationSummary] {
        filtered.filter { $0.pinnedAt != nil }
    }

    private var others: [DbConversationSummary] {
        filtered.filter { $0.pinnedAt == nil }
    }

    private func link(_ conversation: DbConversationSummary) -> some View {
        NavigationLink(value: ChatRoute(conversationId: conversation.id, agentType: conversation.agentType)) {
            ConversationRow(conversation: conversation, folder: folderName(conversation))
        }
    }

    private func folderName(_ conversation: DbConversationSummary) -> String {
        model.folders.first { $0.id == conversation.folderId }?.name ?? ""
    }
}

private struct ConversationRow: View {
    let conversation: DbConversationSummary
    let folder: String

    var body: some View {
        VStack(alignment: .leading, spacing: CodegTheme.s4) {
            HStack(alignment: .firstTextBaseline, spacing: CodegTheme.s8) {
                Text(title)
                    .font(CodegTheme.body.weight(.semibold))
                    .foregroundStyle(CodegTheme.text)
                    .lineLimit(1)
                if conversation.pinnedAt != nil {
                    Image(systemName: "pin.fill")
                        .font(CodegTheme.caption)
                        .foregroundStyle(CodegTheme.accent)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 8)
                Text(ChineseTime.relative(conversation.updatedAt ?? conversation.createdAt))
                    .font(CodegTheme.caption)
                    .foregroundStyle(CodegTheme.textSecondary)
                    .lineLimit(1)
            }
            HStack(spacing: CodegTheme.s8) {
                Text(conversation.agentType)
                    .font(CodegTheme.secondary)
                    .foregroundStyle(CodegTheme.textSecondary)
                    .lineLimit(1)
                if !folder.isEmpty {
                    Text(folder)
                        .font(CodegTheme.secondary)
                        .foregroundStyle(CodegTheme.textSecondary)
                        .lineLimit(1)
                }
                if let status = statusLabel {
                    Text(status)
                        .font(CodegTheme.caption)
                        .foregroundStyle(CodegTheme.text)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(CodegTheme.muted, in: Capsule())
                }
            }
        }
        .padding(.vertical, CodegTheme.s4)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        let raw = conversation.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? "未命名会话" : raw
    }

    private var statusLabel: String? {
        switch conversation.status {
        case "in_progress": return "进行中"
        case "pending_review": return "待确认"
        case "completed": return "已完成"
        case "cancelled": return "已取消"
        default: return nil
        }
    }
}

struct AgentPickerSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var onPick: (String) -> Void

    var body: some View {
        NavigationStack {
            List {
                if model.agents.filter(\.available).isEmpty {
                    Section {
                        Button("使用 Grok") { pick("grok") }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    } footer: {
                        Text("没有可用代理时，用 grok 开新对话。")
                    }
                }
                if !model.agents.isEmpty {
                    Section {
                        ForEach(model.agents) { agent in
                            Button {
                                pick(agent.agentType)
                            } label: {
                                VStack(alignment: .leading, spacing: CodegTheme.s4) {
                                    Text(agent.name.isEmpty ? agent.agentType : agent.name)
                                        .foregroundStyle(CodegTheme.text)
                                    if let description = agent.description, !description.isEmpty {
                                        Text(description)
                                            .font(CodegTheme.caption)
                                            .foregroundStyle(CodegTheme.textSecondary)
                                            .lineLimit(2)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .frame(minHeight: 44)
                            }
                            .disabled(!agent.available)
                        }
                    }
                }
            }
            .navigationTitle("选择代理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .frame(minHeight: 44)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func pick(_ agent: String) {
        onPick(agent.isEmpty ? "grok" : agent)
        dismiss()
    }
}

enum ChineseTime {
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let internet: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    static func relative(_ raw: String?) -> String {
        guard let date = parse(raw) else { return "" }
        let delta = Date().timeIntervalSince(date)
        if delta < 60 { return "刚刚" }
        if delta < 3_600 { return "\(max(1, Int(delta / 60))) 分钟前" }
        if delta < 86_400 { return "\(max(1, Int(delta / 3_600))) 小时前" }
        if Calendar.current.isDateInYesterday(date) { return "昨天" }
        return day.string(from: date)
    }

    static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return fractional.date(from: raw) ?? internet.date(from: raw)
    }

    private static func parse(_ raw: String?) -> Date? {
        parseDate(raw)
    }
}
