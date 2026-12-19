import SwiftUI

struct SidebarDrawerView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette

    let selectedConversationId: Int?
    var onSelectConversation: (DbConversationSummary) -> Void
    var onNewChat: () -> Void
    var onClose: () -> Void
    var onOpenServers: () -> Void
    var onOpenSettings: () -> Void

    @State private var query = ""
    @State private var selectedFolderId: Int? = nil // nil = 全部
    @State private var cachedSections: [ConvSection] = []
    @State private var cachedFolderNames: [Int: String] = [:]

    var body: some View {
        VStack(spacing: 0) {
            header
            folderFilterBar
            conversationList
            footer
        }
        .background(palette.drawerBackground.ignoresSafeArea())
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(palette.border)
                .frame(width: 0.5)
                .ignoresSafeArea()
        }
        .onAppear { rebuildCache() }
        .onChange(of: query) { _, _ in rebuildCache() }
        .onChange(of: selectedFolderId) { _, _ in rebuildCache() }
        .onChange(of: model.conversations) { _, _ in rebuildCache() }
        .onChange(of: model.folders) { _, _ in rebuildCache() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.textTertiary)
                TextField("搜索会话或项目", text: $query)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textTertiary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(palette.surface, in: Capsule())
            .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))

            Button(action: onClose) {
                Image(systemName: "chevron.left.2")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("收起侧栏")
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var folderFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                filterChip(title: "全部", isSelected: selectedFolderId == nil) {
                    selectedFolderId = nil
                }
                ForEach(model.folders) { folder in
                    let label = (folder.alias?.isEmpty == false ? folder.alias! : folder.name)
                    filterChip(title: label, isSelected: selectedFolderId == folder.id) {
                        selectedFolderId = folder.id
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
    }

    private func filterChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(CodegTheme.caption.weight(.medium))
                .foregroundStyle(isSelected ? palette.text : palette.textSecondary)
                .padding(.horizontal, 11)
                .frame(height: 28)
                .background(isSelected ? palette.surface : Color.clear, in: Capsule())
                .overlay(
                    Capsule().stroke(isSelected ? palette.borderStrong : palette.border, lineWidth: 0.6)
                )
        }
        .buttonStyle(CodegButtonStyle())
    }

    private var conversationList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if let error = model.listError {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error)
                            .font(CodegTheme.caption)
                            .foregroundStyle(palette.destructive)
                        Button("重试") {
                            Task { await model.refresh() }
                        }
                        .font(CodegTheme.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                    }
                    .padding(12)
                } else if model.isLoadingList && model.conversations.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在同步会话…")
                            .font(CodegTheme.secondary)
                            .foregroundStyle(palette.textSecondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 60)
                } else if cachedSections.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 24))
                            .foregroundStyle(palette.textTertiary)
                        Text(query.isEmpty ? "还没有会话" : "没有匹配的会话")
                            .font(CodegTheme.secondary)
                            .foregroundStyle(palette.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                } else {
                    ForEach(cachedSections, id: \.title) { section in
                        Text(section.title)
                            .font(CodegTheme.micro.weight(.semibold))
                            .foregroundStyle(palette.textTertiary)
                            .padding(.horizontal, 10)
                            .padding(.top, 12)
                            .padding(.bottom, 4)

                        ForEach(section.items) { conversation in
                            conversationRow(conversation)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 16)
        }
        .refreshable {
            await model.refresh()
        }
    }

    private func conversationRow(_ conversation: DbConversationSummary) -> some View {
        let isSelected = selectedConversationId == conversation.id
        let folderLabel = folderName(conversation)
        return Button {
            onSelectConversation(conversation)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(displayTitle(conversation))
                        .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(ChineseTime.relative(conversation.updatedAt ?? conversation.createdAt))
                        .font(CodegTheme.micro)
                        .foregroundStyle(palette.textTertiary)
                }
                HStack(spacing: 6) {
                    if let dotColor = statusColor(conversation.status) {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 6, height: 6)
                    }
                    Text(model.agentDisplayName(conversation.agentType))
                        .font(CodegTheme.micro)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                    if !folderLabel.isEmpty {
                        Text("·")
                            .font(CodegTheme.micro)
                            .foregroundStyle(palette.textTertiary)
                        Text(folderLabel)
                            .font(CodegTheme.micro)
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if conversation.pinnedAt != nil {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(palette.accent)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? palette.surface : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(CodegButtonStyle())
        .contextMenu {
            Button {
                Task { await model.togglePin(conversation) }
            } label: {
                Label(conversation.pinnedAt == nil ? "置顶会话" : "取消置顶", systemImage: conversation.pinnedAt == nil ? "pin" : "pin.slash")
            }
            Button(role: .destructive) {
                Task { await model.deleteConversation(conversation) }
            } label: {
                Label("删除会话", systemImage: "trash")
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button(action: onOpenServers) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(CodegTheme.phaseColor(model.phase))
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.activeServer?.name ?? "未选择服务器")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                        Text(serverSubtitle)
                            .font(CodegTheme.micro)
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                }
                .padding(.horizontal, 10)
                .frame(height: 44)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(palette.border, lineWidth: 0.5)
                )
            }
            .buttonStyle(CodegButtonStyle())

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(palette.text)
                    .frame(width: 44, height: 44)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(palette.border, lineWidth: 0.5)
                    )
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("设置中心")

            Button(action: onNewChat) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(palette.accentForeground)
                    .frame(width: 44, height: 44)
                    .background(palette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("新对话")
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(palette.drawerBackground)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.border).frame(height: 0.5)
        }
    }

    private var serverSubtitle: String {
        var parts: [String] = []
        switch model.phase {
        case .online: parts.append("在线")
        case .connecting: parts.append("连接中")
        case .recovering: parts.append("恢复中")
        case .failed: parts.append("离线")
        case .idle: parts.append("未连接")
        }
        if let ms = model.serverLatencyMs { parts.append("\(ms) ms") }
        if let ver = model.serverVersion, !ver.isEmpty { parts.append("v\(ver)") }
        return parts.joined(separator: " · ")
    }

    private struct ConvSection {
        let title: String
        let items: [DbConversationSummary]
    }

    private func rebuildCache() {
        var folderMap: [Int: String] = [:]
        folderMap.reserveCapacity(model.folders.count)
        for f in model.folders {
            folderMap[f.id] = (f.alias?.isEmpty == false ? f.alias! : f.name)
        }
        cachedFolderNames = folderMap

        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let items = model.conversations.filter { conversation in
            if let fid = selectedFolderId, conversation.folderId != fid {
                return false
            }
            guard !needle.isEmpty else { return true }
            let title = (conversation.title ?? "").lowercased()
            let agent = conversation.agentType.lowercased()
            let folder = (folderMap[conversation.folderId] ?? "").lowercased()
            return title.contains(needle) || agent.contains(needle) || folder.contains(needle)
        }

        let pinned = items.filter { $0.pinnedAt != nil }
        let normal = items.filter { $0.pinnedAt == nil }

        var today: [DbConversationSummary] = []
        var yesterday: [DbConversationSummary] = []
        var week: [DbConversationSummary] = []
        var earlier: [DbConversationSummary] = []

        let cal = Calendar.current
        let now = Date()
        for conv in normal {
            if let date = ChineseTime.parseDate(conv.updatedAt ?? conv.createdAt) {
                if cal.isDateInToday(date) {
                    today.append(conv)
                } else if cal.isDateInYesterday(date) {
                    yesterday.append(conv)
                } else if now.timeIntervalSince(date) < 7 * 86_400 {
                    week.append(conv)
                } else {
                    earlier.append(conv)
                }
            } else {
                earlier.append(conv)
            }
        }

        var result: [ConvSection] = []
        if !pinned.isEmpty { result.append(ConvSection(title: "置顶", items: pinned)) }
        if !today.isEmpty { result.append(ConvSection(title: "今天", items: today)) }
        if !yesterday.isEmpty { result.append(ConvSection(title: "昨天", items: yesterday)) }
        if !week.isEmpty { result.append(ConvSection(title: "近 7 天", items: week)) }
        if !earlier.isEmpty { result.append(ConvSection(title: "更早", items: earlier)) }
        cachedSections = result
    }

    private func displayTitle(_ conversation: DbConversationSummary) -> String {
        let raw = conversation.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? "未命名会话" : raw
    }

    private func folderName(_ conversation: DbConversationSummary) -> String {
        cachedFolderNames[conversation.folderId] ?? ""
    }

    private func statusColor(_ status: String?) -> Color? {
        switch status {
        case "in_progress": return palette.accent
        case "pending_review": return palette.warning
        default: return nil
        }
    }
}
