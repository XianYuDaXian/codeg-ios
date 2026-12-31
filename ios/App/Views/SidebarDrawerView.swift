import SwiftUI

struct SidebarDrawerView: View {
    enum RecentFilter: String, CaseIterable {
        case all = "全部"
        case chats = "聊天"
        case folders = "文件夹"
    }

    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette

    let selectedConversationId: Int?
    let isViewingPersonalAgent: Bool
    let selectedPersonalBotId: Int?
    var onSelectConversation: (DbConversationSummary) -> Void
    var onNewChat: () -> Void
    var onNewChatMode: () -> Void
    var onNewConversationInFolder: (Int) -> Void
    var onOpenFolderPicker: (_ startBrowsing: Bool) -> Void
    var onOpenConversationDetails: (DbConversationSummary) -> Void
    var onMentionConversation: (DbConversationSummary) -> Void
    var onSelectAssistant: (AssistantInfo) -> Void
    var onSelectPersonalBot: (PersonalAgentRosterEntry) -> Void
    var onCreatePersonalBot: () -> Void
    var onClose: () -> Void
    var onOpenServers: () -> Void
    var onOpenLiveOverview: () -> Void
    var onOpenSettings: () -> Void

    @State private var query = ""
    @State private var deleteTarget: DbConversationSummary?
    @State private var pinnedExpanded = true
    @State private var foldersExpanded = false
    @State private var expandedFolderIds: Set<Int> = []
    @State private var chatsExpanded = false
    @State private var assistantsExpanded = true
    @State private var showHiddenAssistants = false
    @State private var recentExpanded = true
    @State private var recentFilter: RecentFilter = .all
    @State private var showAllRecent = false
    @State private var renamingConversation: DbConversationSummary?
    @State private var renameDraft = ""
    @State private var detailAssistant: AssistantInfo?
    @State private var remoteSearchResults: [DbConversationSummary]? = nil
    @State private var remoteSearchHits: [ConversationSearchHit]? = nil
    @State private var searchStatus: ConversationSearchStatus? = nil
    @State private var searchHasMore = false
    @State private var enablingSearchIndex = false
    @State private var isSearchingContent = false
    @State private var contentSearchTask: Task<Void, Never>?

    // Cached derived lists (recomputed only when underlying data/filter changes — zero work during 120fps drag)
    @State private var cachedFolderNames: [Int: String] = [:]
    @State private var cachedListing = ConversationListing([])
    @State private var expandedConversations = Set<Int>()
    @State private var cachedProjectFolders: [FolderDetail] = []
    @State private var cachedByFolder: [Int: [DbConversationSummary]] = [:]
    @State private var cachedPinned: [DbConversationSummary] = []
    @State private var cachedChats: [DbConversationSummary] = []
    @State private var cachedRecentLayout = SidebarRecentLayout.empty

    private let recentInitialLimit = 10

    var body: some View {
        SidebarMenuHost(onOpenServers: onOpenServers, onOpenLiveOverview: onOpenLiveOverview,
                        onOpenSettings: onOpenSettings, onNewChat: onNewChat) {
            header
            conversationList
        }
        .background(palette.drawerBackground.ignoresSafeArea())
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(palette.border)
                .frame(width: 0.5)
                .ignoresSafeArea()
        }
        .onAppear { rebuildCache() }
        .onChange(of: query) { _, next in
            remoteSearchResults = nil
            remoteSearchHits = nil
            searchHasMore = false
            rebuildCache()
            scheduleContentSearch(next)
        }
        .onChange(of: remoteSearchResults) { _, hits in if hits != nil { rebuildCache() } }
        .onChange(of: recentFilter) { _, _ in rebuildCache() }
        .onChange(of: showAllRecent) { _, _ in rebuildCache() }
        .onChange(of: expandedConversations) { _, _ in rebuildCache() }
        .onChange(of: model.conversationSummaries) { _, _ in queueRebuild() }
        .onChange(of: model.folders) { _, _ in queueRebuild() }
        .alert("删除会话？", isPresented: Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }
        ), presenting: deleteTarget) { row in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                Task { await model.deleteConversation(row) }
            }
        } message: { row in
            Text("确认删除「\(displayTitle(row))」？")
        }
        .onChange(of: model.activeServerId) { _, _ in deleteTarget = nil }
        .alert("重命名会话", isPresented: Binding(
            get: { renamingConversation != nil },
            set: { if !$0 { renamingConversation = nil } }
        )) {
            TextField("新标题", text: $renameDraft)
            Button("保存") {
                if let target = renamingConversation {
                    let nextTitle = renameDraft
                    renamingConversation = nil
                    Task { await model.renameConversation(target, title: nextTitle) }
                }
            }
            Button("取消", role: .cancel) { renamingConversation = nil }
        }
        .sheet(item: $detailAssistant) { assistant in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle.badge.checkmark")
                                .font(.system(size: 28))
                                .foregroundStyle(palette.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(assistant.name)
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(palette.text)
                                Text(model.agentDisplayName(assistant.agentType))
                                    .font(CodegTheme.caption)
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                        if !assistant.description.isEmpty {
                            Text(assistant.description)
                                .font(CodegTheme.secondary)
                                .foregroundStyle(palette.text)
                        }
                        if !assistant.instructions.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("系统指令")
                                    .font(CodegTheme.caption.weight(.semibold))
                                    .foregroundStyle(palette.textTertiary)
                                Text(assistant.instructions)
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .foregroundStyle(palette.textSecondary)
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                        Button {
                            detailAssistant = nil
                            onSelectAssistant(assistant)
                        } label: {
                            Text("使用此助手发起会话")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(palette.accentForeground)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(palette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(CodegButtonStyle())
                    }
                    .padding(16)
                }
                .background(palette.sheetBackground.ignoresSafeArea())
                .navigationTitle("助手详情")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("关闭") { detailAssistant = nil }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.textTertiary)
                TextField("搜索会话标题或内容", text: $query)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if isSearchingContent {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(palette.accent)
                        .scaleEffect(0.8)
                }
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
            .frame(height: 36)
            .background(palette.surface, in: Capsule())
            .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))

            Button(action: onClose) {
                Image(systemName: "chevron.left.2")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 34, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("收起侧栏")
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private var conversationList: some View {
        ScrollView {
            // `pinnedViews: [.sectionHeaders]` freezes each section's header at the top (like Excel freeze-row)
            // until the user finishes scrolling past that section's content.
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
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
                    .padding(14)
                } else if model.isLoadingList && model.conversations.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在同步会话…")
                            .font(CodegTheme.secondary)
                            .foregroundStyle(palette.textSecondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 60)
                } else {
                    // v0.61 全局全文搜索结果视图（输入关键词时优先展示服务端全文检索与高亮摘录）
                    if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       let hits = remoteSearchHits {
                        fullTextSearchResultsSection(hits: hits)
                    } else {
                    // 0. 置顶 (Pinned) — only shown when pinned items exist
                    if !cachedPinned.isEmpty {
                        Section {
                            if pinnedExpanded {
                                ForEach(cachedPinned) { conv in
                                    conversationBranch(conv, showFolderHint: true, byCreation: true)
                                }
                            }
                        } header: {
                            sectionHeader(
                                title: "置顶",
                                count: cachedPinned.count,
                                expanded: pinnedExpanded,
                                onToggle: { pinnedExpanded.toggle() }
                            ) {
                                EmptyView()
                            }
                        }
                    }

                    // 1. 文件夹 (Folders)
                    Section {
                        if foldersExpanded && cachedProjectFolders.isEmpty {
                            Text(query.isEmpty ? "暂无工作区文件夹，点右上角打开目录" : "没有匹配的文件夹")
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textTertiary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                        }
                    } header: {
                        sectionHeader(
                            title: "文件夹",
                            count: nil,
                            expanded: foldersExpanded,
                            onToggle: { foldersExpanded.toggle() }
                        ) {
                            HStack(spacing: 2) {
                                headerIconButton("arrow.clockwise", label: "刷新列表") {
                                    Task { await model.refresh() }
                                }
                                headerIconButton("folder.badge.plus", label: "浏览并打开文件夹") {
                                    onOpenFolderPicker(true)
                                }
                                headerIconButton("folder", label: "选择工作区") {
                                    onOpenFolderPicker(false)
                                }
                            }
                        }
                    }

                    // Each expanded project folder is its OWN Section so its header + "+ 新会话" button
                    // stays frozen at the top while scrolling through long folder conversation lists!
                    if foldersExpanded {
                        ForEach(cachedProjectFolders) { folder in
                            let convs = cachedByFolder[folder.id] ?? []
                            let isFolderOpen = expandedFolderIds.contains(folder.id) || !query.isEmpty
                            Section {
                                if isFolderOpen {
                                    if convs.isEmpty {
                                        Text("暂无会话")
                                            .font(CodegTheme.micro)
                                            .foregroundStyle(palette.textTertiary)
                                            .padding(.leading, ConversationTreeMetrics.sidebar.contentOriginX(hasFolderRootGuide: true) + ConversationTreeMetrics.sidebar.chevronSlotWidth)
                                            .padding(.vertical, 6)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .overlay(alignment: .leading) {
                                                Rectangle()
                                                    .fill(palette.borderStrong.opacity(0.65))
                                                    .frame(width: ConversationTreeMetrics.sidebar.guideLineWidth)
                                                    .offset(x: ConversationTreeMetrics.sidebar.folderGuideX - ConversationTreeMetrics.sidebar.guideLineWidth / 2)
                                            }
                                    } else {
                                        ForEach(convs) { conv in
                                            conversationBranch(conv, byCreation: true, hasFolderRootGuide: true)
                                        }
                                    }
                                }
                            } header: {
                                folderGroupHeader(folder: folder, count: convs.count, expanded: isFolderOpen)
                            }
                        }
                    }

                    // 2. 聊天 (Chats)
                    Section {
                        if chatsExpanded || !query.isEmpty {
                            if cachedChats.isEmpty {
                                Text(query.isEmpty ? "暂无聊天模式会话" : "没有匹配的聊天")
                                    .font(CodegTheme.caption)
                                    .foregroundStyle(palette.textTertiary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                            } else {
                                ForEach(cachedChats) { conv in
                                    conversationBranch(conv)
                                }
                            }
                        }
                    } header: {
                        sectionHeader(
                            title: "聊天",
                            count: nil,
                            expanded: chatsExpanded || !query.isEmpty,
                            onToggle: { chatsExpanded.toggle() }
                        ) {
                            headerIconButton("square.and.pencil", label: "新建聊天") {
                                onNewChatMode()
                            }
                        }
                    }

                    // 2b. 助手 (Personal Agents Roster — full parity with Web/Desktop)
                    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let hiddenBotCount = model.personalBots.filter { $0.hidden || $0.roster.hidden }.count
                    let visiblePersonalBots = model.personalBots.filter { bot in
                        let isHidden = bot.hidden || bot.roster.hidden
                        if isHidden && !showHiddenAssistants && needle.isEmpty { return false }
                        if needle.isEmpty { return true }
                        return bot.displayName.lowercased().contains(needle)
                            || bot.persona.lowercased().contains(needle)
                            || (bot.live.lastLine?.text.lowercased().contains(needle) ?? false)
                    }
                    Section {
                        if assistantsExpanded || !query.isEmpty {
                            if visiblePersonalBots.isEmpty {
                                Button {
                                    onCreatePersonalBot()
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "plus.circle.fill")
                                            .font(.system(size: 14))
                                            .foregroundStyle(palette.accent)
                                        Text(query.isEmpty ? "新建你的第一个个人助手" : "没有匹配的个人助手")
                                            .font(CodegTheme.caption)
                                            .foregroundStyle(palette.textSecondary)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(CodegButtonStyle())
                            } else {
                                ForEach(visiblePersonalBots) { bot in
                                    personalBotRow(bot)
                                }
                            }
                        }
                    } header: {
                        sectionHeader(
                            title: "助手",
                            count: visiblePersonalBots.isEmpty ? nil : visiblePersonalBots.count,
                            expanded: assistantsExpanded || !query.isEmpty,
                            onToggle: { assistantsExpanded.toggle() }
                        ) {
                            HStack(spacing: 2) {
                                Menu {
                                    Button {
                                        showHiddenAssistants.toggle()
                                    } label: {
                                        if showHiddenAssistants {
                                            Label("显示隐藏的助手 (\(hiddenBotCount))", systemImage: "checkmark")
                                        } else {
                                            Text("显示隐藏的助手 (\(hiddenBotCount))")
                                        }
                                    }
                                } label: {
                                    Image(systemName: "line.3.horizontal.decrease")
                                        .font(.system(size: 13.5, weight: .medium))
                                        .foregroundStyle(showHiddenAssistants ? palette.accent : palette.textSecondary)
                                        .frame(width: 28, height: 28)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityLabel("筛选助手")

                                headerIconButton("plus", label: "新建个人助手") {
                                    onCreatePersonalBot()
                                }
                            }
                        }
                    }

                    // 3. 最近 (Recent)
                    Section {
                        if recentExpanded {
                            if cachedRecentLayout.rows.isEmpty {
                                Text(query.isEmpty ? "还没有最近会话" : "没有匹配的会话")
                                    .font(CodegTheme.caption)
                                    .foregroundStyle(palette.textTertiary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                            } else {
                                ForEach(cachedRecentLayout.rows) { entry in
                                    switch entry {
                                    case .header(_, let title, let icon):
                                        recentSubheader(title: title, icon: icon)
                                    case .conversation(_, let treeRow):
                                        ConversationTreeRowView(
                                            row: treeRow,
                                            expanded: $expandedConversations,
                                            metrics: .sidebar
                                        ) { item in
                                            conversationRow(item, showFolderHint: false, byCreation: false)
                                        }
                                    }
                                }
                                if !showAllRecent && query.isEmpty && cachedRecentLayout.hiddenCount > 0 {
                                    let hiddenCount = cachedRecentLayout.hiddenCount
                                    Button {
                                        showAllRecent = true
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: "chevron.down")
                                                .font(.system(size: 11, weight: .semibold))
                                            Text("显示更多 (\(hiddenCount))")
                                                .font(CodegTheme.caption)
                                        }
                                        .foregroundStyle(palette.textTertiary)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(CodegButtonStyle())
                                }
                            }
                        }
                    } header: {
                        sectionHeader(
                            title: "最近",
                            count: nil,
                            expanded: recentExpanded,
                            onToggle: { recentExpanded.toggle() }
                        ) {
                            HStack(spacing: 2) {
                                Menu {
                                    ForEach(RecentFilter.allCases, id: \.self) { opt in
                                        Button {
                                            recentFilter = opt
                                        } label: {
                                            if recentFilter == opt {
                                                Label(opt.rawValue, systemImage: "checkmark")
                                            } else {
                                                Text(opt.rawValue)
                                            }
                                        }
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 13.5, weight: .medium))
                                        .foregroundStyle(recentFilter == .all ? palette.textTertiary : palette.accent)
                                        .frame(width: 28, height: 28)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityLabel("筛选最近会话")

                                headerIconButton("square.and.pencil", label: "新建会话") {
                                    onNewChat()
                                }
                            }
                        }
                    }
                    }
                }
            }
            .padding(.bottom, 16)
        }
        .refreshable {
            await model.refresh()
        }
    }

    // MARK: - Sticky Section Headers (Excel Freeze-Row Style)

    private func sectionHeader<Trailing: View>(
        title: String,
        count: Int?,
        expanded: Bool,
        onToggle: @escaping () -> Void,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 4) {
            Button(action: onToggle) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                    if let count {
                        Text("\(count)")
                            .font(CodegTheme.micro)
                            .foregroundStyle(palette.textTertiary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())

            trailing()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .background(palette.drawerBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.border.opacity(0.35)).frame(height: 0.5)
        }
    }

    private func folderGroupHeader(folder: FolderDetail, count: Int, expanded: Bool) -> some View {
        let label = (folder.alias?.isEmpty == false ? folder.alias! : folder.name)
        return HStack(spacing: 6) {
            Button {
                if expandedFolderIds.contains(folder.id) {
                    expandedFolderIds.remove(folder.id)
                } else {
                    expandedFolderIds.insert(folder.id)
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: expanded ? "folder.fill" : "folder")
                        .font(.system(size: 13))
                        .foregroundStyle(expanded ? palette.accent : palette.textSecondary)
                        .frame(width: 16, alignment: .center)
                    Text(label)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                    if count > 0 {
                        Text("\(count)")
                            .font(CodegTheme.micro)
                            .foregroundStyle(palette.textTertiary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Spacer(minLength: 4)
                }
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())

            headerIconButton("square.and.pencil", label: "在 \(label) 中新建会话") {
                onNewConversationInFolder(folder.id)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 12)
        .background(palette.drawerBackground)
    }

    private func recentSubheader(title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.textTertiary)
            Text(title)
                .font(CodegTheme.caption)
                .foregroundStyle(palette.textTertiary)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private func headerIconButton(_ systemName: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(palette.textSecondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(CodegButtonStyle())
        .accessibilityLabel(label)
    }

    // MARK: - Personal Agent Roster Row (Matches Web Screenshot 2)

    private func personalBotRow(_ bot: PersonalAgentRosterEntry) -> some View {
        let isSelected = isViewingPersonalAgent && selectedPersonalBotId == bot.apiBotId
        let isWorking = bot.live.isBusy
        let previewText: String = {
            if isWorking, let act = bot.live.activity {
                let stepDesc = PAStepFormatter.doingText(act.step)
                if let work = act.work {
                    let prefix = work.workTaskId != nil ? "#\(work.workTaskId!) \(work.title)" : work.title
                    return "\(prefix)：\(stepDesc)"
                }
                return stepDesc
            }
            if let last = bot.live.lastLine?.text, !last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return CodegPlainText.cleanSummary(last, maxChars: 48)
            }
            if !bot.persona.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return CodegPlainText.cleanSummary(bot.persona, maxChars: 48)
            }
            return "随时发话，后台自动处理"
        }()
        let timeLabel: String = {
            if let iso = bot.live.lastLine?.at ?? bot.live.lastActivityAt,
               let date = ChineseTime.parseDate(iso) {
                if Calendar.current.isDateInToday(date) {
                    let df = DateFormatter()
                    df.dateFormat = "HH:mm"
                    return df.string(from: date)
                }
                return compactRelativeTime(iso)
            }
            return ""
        }()

        return Button {
            onSelectPersonalBot(bot)
        } label: {
            HStack(spacing: 10) {
                AssistantFace(avatar: bot.avatar, name: bot.displayName, star: bot.isPrimary,
                              size: 36, live: bot.live, working: isWorking)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(bot.displayName)
                            .font(.system(size: 14.5, weight: isSelected ? .bold : .semibold))
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                        if bot.roster.pinnedAt != nil {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(palette.textTertiary)
                        }
                        if bot.roster.muted {
                            Image(systemName: "bell.slash.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(palette.textTertiary)
                        }
                        Spacer(minLength: 4)
                        if isWorking {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(palette.accent)
                                .scaleEffect(0.75)
                        } else if !timeLabel.isEmpty {
                            Text(timeLabel)
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(palette.textTertiary)
                        }
                    }

                    HStack(spacing: 6) {
                        Text(previewText)
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if bot.live.unread > 0 {
                            Text("\(bot.live.unread)")
                                .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .frame(minWidth: 18, minHeight: 18)
                                .background(palette.accent, in: Capsule())
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? palette.surface : Color.clear,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(CodegButtonStyle())
        .padding(.horizontal, 8)
        .contextMenu {
            Button {
                onSelectPersonalBot(bot)
            } label: {
                Label("进入助手对话", systemImage: "bubble.left.and.bubble.right")
            }
            Button {
                let act = bot.roster.pinnedAt == nil ? "pin" : "unpin"
                Task { await model.actPersonalBotRoster(botId: bot.id, act: act) }
            } label: {
                Label(bot.roster.pinnedAt == nil ? "置顶" : "取消置顶", systemImage: bot.roster.pinnedAt == nil ? "pin" : "pin.slash")
            }
            Button {
                let act = bot.roster.muted ? "unmute" : "mute"
                Task { await model.actPersonalBotRoster(botId: bot.id, act: act) }
            } label: {
                Label(bot.roster.muted ? "取消静音" : "静音提醒", systemImage: bot.roster.muted ? "bell" : "bell.slash")
            }
            if !bot.isPrimary {
                Button {
                    let act = (bot.hidden || bot.roster.hidden) ? "unhide" : "hide"
                    Task { await model.actPersonalBotRoster(botId: bot.id, act: act) }
                } label: {
                    Label((bot.hidden || bot.roster.hidden) ? "取消隐藏" : "隐藏助手", systemImage: (bot.hidden || bot.roster.hidden) ? "eye" : "eye.slash")
                }
                Divider()
                Button(role: .destructive) {
                    Task { await model.deletePersonalBot(botId: bot.id, deleteWorkdir: false) }
                } label: {
                    Label("删除助手", systemImage: "trash")
                }
            }
        }
    }

    // MARK: - Conversation Row (Web/Desktop Compact Style)

    private func conversationBranch(
        _ root: DbConversationSummary,
        showFolderHint: Bool = false,
        byCreation: Bool = false,
        hasFolderRootGuide: Bool = false
    ) -> some View {
        ConversationBranch(
            root: root,
            listing: cachedListing,
            expanded: $expandedConversations,
            hasFolderRootGuide: hasFolderRootGuide,
            metrics: .sidebar
        ) { item in
            conversationRow(item, showFolderHint: showFolderHint, byCreation: byCreation)
        }
    }

    private func conversationRow(
        _ conversation: DbConversationSummary, showFolderHint: Bool, byCreation: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            parentRow(conversation, showFolderHint: showFolderHint, byCreation: byCreation)
            if let server = model.activeServerId, ["grok", "codex"].contains(conversation.agentType) {
                if let chat = model.sidebarSession(conversation.id) {
                    LiveSidebarChildren(session: chat)
                } else {
                    SidebarChildren(children: model.cachedNativeChildren(conversation.id),
                                    server: server, provider: conversation.agentType)
                }
            }
        }
    }

    private func parentRow(
        _ conversation: DbConversationSummary,
        showFolderHint: Bool,
        byCreation: Bool
    ) -> some View {
        let isSelected = selectedConversationId == conversation.id
        let isRunning = conversation.status == "in_progress"
        let isError = conversation.status == "cancelled" || conversation.status == "error" || conversation.status == "failed"
        let folderLabel = showFolderHint ? (cachedFolderNames[conversation.folderId] ?? "") : ""

        return Button {
            onSelectConversation(conversation)
        } label: {
            HStack(spacing: 8) {
                // Agent emblem + status dot
                ZStack(alignment: .bottomTrailing) {
                    DesktopAgentIcon(agent: conversation.agentType, size: 18)
                        .foregroundStyle(palette.text)
                    Circle()
                        .fill(statusDotColor(conversation.status))
                        .frame(width: 5.5, height: 5.5)
                        .offset(x: 2, y: 1)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if conversation.isUnread && !isSelected {
                            Circle()
                                .fill(Color(red: 0.25, green: 0.56, blue: 0.98))
                                .frame(width: 6.5, height: 6.5)
                        }
                        Text(displayTitle(conversation))
                            .font(.system(size: 13.5, weight: (isSelected || conversation.isUnread) ? .semibold : .regular))
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    if let snippet = conversation.searchSnippet?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !snippet.isEmpty, !query.isEmpty {
                        Text(snippet)
                            .font(CodegTheme.micro)
                            .foregroundStyle(palette.accent.opacity(0.9))
                            .lineLimit(2)
                    } else if showFolderHint && !folderLabel.isEmpty {
                        Text(folderLabel)
                            .font(CodegTheme.micro)
                            .foregroundStyle(palette.textTertiary)
                            .lineLimit(1)
                    }
                }
                .frame(minWidth: 0, alignment: .leading)
                .layoutPriority(0)

                Spacer(minLength: 6)

                HStack(spacing: 5) {
                    if conversation.pinnedAt != nil {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(palette.textTertiary)
                    }

                    if isRunning {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(palette.warning)
                            .scaleEffect(0.85)
                            .id("running-\(conversation.id)")
                    } else if conversation.waitsForBackgroundWork {
                        Image(systemName: "gearshape.2.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.accent)
                            .accessibilityLabel("后台任务运行中")
                    } else if conversation.turnFailed {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.destructive)
                            .accessibilityLabel("上一回合执行失败")
                    } else if isError {
                        Image(systemName: "xmark.circle")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.destructive)
                    } else {
                        Text(compactRelativeTime(byCreation || conversation.parentId != nil ? conversation.createdAt : conversation.updatedAt ?? conversation.createdAt))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(palette.textTertiary)
                            .lineLimit(1)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? palette.surface : Color.clear,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(CodegButtonStyle())
        .padding(.trailing, 8)
        .contextMenu {
            Button {
                onNewConversationInFolder(conversation.folderId)
            } label: {
                Label("新建会话", systemImage: "square.and.pencil")
            }

            Button {
                renameDraft = displayTitle(conversation)
                renamingConversation = conversation
            } label: {
                Label("重命名", systemImage: "pencil")
            }

            Button {
                Task { await model.togglePin(conversation) }
            } label: {
                Label(
                    conversation.pinnedAt == nil ? "置顶" : "取消置顶",
                    systemImage: conversation.pinnedAt == nil ? "pin" : "pin.slash"
                )
            }

            Button {
                onOpenConversationDetails(conversation)
            } label: {
                Label("会话详情", systemImage: "info.circle")
            }

            Button {
                onMentionConversation(conversation)
            } label: {
                Label("添加到会话", systemImage: "at")
            }

            if !model.conversationTags.isEmpty {
                Menu {
                    ForEach(model.conversationTags) { tag in
                        Button {
                            Task { await model.toggleConversationTag(conversation, tagId: tag.id, add: true) }
                        } label: {
                            Label(tag.name, systemImage: "tag")
                        }
                    }
                } label: {
                    Label("标签", systemImage: "tag")
                }
            }

            Menu {
                Button {
                    Task { await model.updateConversationStatus(conversation, status: "in_progress") }
                } label: {
                    Label("进行中", systemImage: "circle.dotted")
                }
                Button {
                    Task { await model.updateConversationStatus(conversation, status: "pending_review") }
                } label: {
                    Label("待审阅", systemImage: "clock")
                }
                Button {
                    Task { await model.updateConversationStatus(conversation, status: "completed") }
                } label: {
                    Label("已完成", systemImage: "checkmark.circle")
                }
                Button {
                    Task { await model.updateConversationStatus(conversation, status: "cancelled") }
                } label: {
                    Label("已取消", systemImage: "xmark.circle")
                }
            } label: {
                Label("状态", systemImage: "circle")
            }

            Divider()

            Button(role: .destructive) {
                deleteTarget = conversation
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    // MARK: - Cache & Grouping

    @State private var rebuildQueued = false
    private func queueRebuild() {
        guard !rebuildQueued else { return }
        rebuildQueued = true
        DispatchQueue.main.async {
            rebuildQueued = false
            rebuildCache()
        }
    }

    private func rebuildCache() {
        var folderMap: [Int: String] = [:]
        var chatIds: Set<Int> = []
        var projFolders: [FolderDetail] = []
        folderMap.reserveCapacity(model.folders.count)

        for f in model.folders {
            let label = (f.alias?.isEmpty == false ? f.alias! : f.name)
            folderMap[f.id] = label
            if f.kind == "chat" || f.name.lowercased() == "chat" {
                chatIds.insert(f.id)
            } else {
                projFolders.append(f)
            }
        }
        cachedFolderNames = folderMap
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let listing = model.listing(query: needle, folders: folderMap, hits: remoteSearchResults ?? [])
        cachedListing = listing
        cachedPinned = listing.pinned
        func isChat(_ item: DbConversationSummary) -> Bool {
            item.kind == "chat" || (item.kind == nil && chatIds.contains(item.folderId))
        }
        cachedChats = listing.recent.filter(isChat)
        let byFolder = Dictionary(grouping: listing.projects.filter { !isChat($0) }, by: \.folderId)
        cachedByFolder = byFolder

        // Filter project folders when searching (keep folders whose name matches OR that have matching conversations)
        if needle.isEmpty {
            cachedProjectFolders = projFolders
        } else {
            cachedProjectFolders = projFolders.filter { f in
                let label = (folderMap[f.id] ?? "").lowercased()
                return label.contains(needle) || !(byFolder[f.id]?.isEmpty ?? true)
            }
        }

        // Build Recent section (respecting recentFilter) as a flat list for LazyVStack
        let recentPool = listing.recent.filter { conv in
            guard isChat(conv) || folderMap[conv.folderId] != nil else { return false }
            switch recentFilter {
            case .all: return true
            case .chats: return isChat(conv)
            case .folders: return !isChat(conv)
            }
        }
        cachedRecentLayout = SidebarRecentLayout.build(
            pool: recentPool,
            listing: listing,
            expanded: expandedConversations,
            initialLimit: recentInitialLimit,
            showAll: showAllRecent,
            isSearching: !needle.isEmpty,
            metrics: .sidebar
        )
    }

    /// v0.61 全局全文搜索：调用 `conversation_search` 返回标题与正文高亮摘录及索引状态；
    /// 若服务端版本不支持则降级为按标题搜索。
    private func scheduleContentSearch(_ rawQuery: String) {
        contentSearchTask?.cancel()
        contentSearchTask = nil
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isSearchingContent = false
            remoteSearchResults = nil
            remoteSearchHits = nil
            searchHasMore = false
            return
        }
        guard let client = model.apiClient else {
            isSearchingContent = false
            return
        }
        isSearchingContent = true
        contentSearchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled else { return }
            do {
                let response = try await client.conversationSearch(query: trimmed, limit: 60)
                guard !Task.isCancelled else { return }
                if query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed {
                    remoteSearchHits = response.hits
                    searchStatus = response.status
                    searchHasMore = response.more
                    remoteSearchResults = response.hits.map(\.conversation)
                    isSearchingContent = false
                }
            } catch {
                // 低版本服务端无 `conversation_search` 时回退标题过滤。
                if let fallback = try? await client.listAllConversations(search: trimmed),
                   !Task.isCancelled,
                   query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed {
                    remoteSearchResults = fallback
                    remoteSearchHits = nil
                }
                if !Task.isCancelled {
                    isSearchingContent = false
                }
            }
        }
    }

    /// 估算字符显示宽度，中文及全角字符按 2 计、ASCII 按 1 计。
    private static func displayWidthUnits(_ ch: Character) -> Int {
        guard let scalar = ch.unicodeScalars.first else { return 1 }
        return scalar.value > 0xFF ? 2 : 1
    }

    /// 限制首个命中标记 `\u{0002}` 前的前导上下文宽度，确保两行摘录内始终能看到高亮关键词。
    private static func trimMarkedExcerpt(_ raw: String, maxLeadUnits: Int = 34) -> String {
        let markOpen: Character = "\u{0002}"
        guard let openIdx = raw.firstIndex(of: markOpen) else { return raw }
        let lead = raw[..<openIdx]
        var kept: [Character] = []
        var units = 0
        for ch in lead.reversed() {
            let w = displayWidthUnits(ch)
            if units + w > maxLeadUnits {
                break
            }
            units += w
            kept.append(ch)
        }
        if kept.count == lead.count {
            return raw
        }
        let trimmedLead = String(kept.reversed()).trimmingCharacters(in: .whitespaces)
        return "…" + trimmedLead + String(raw[openIdx...])
    }

    /// 渲染 v0.61 全文搜索摘录中的 `\u{2}...\u{3}` 命中高亮片段。
    private func highlightedExcerpt(_ raw: String, role: String) -> AttributedString {
        let visibleRaw = Self.trimMarkedExcerpt(raw)
        var result = AttributedString()
        let prefix: String
        switch role {
        case "owner": prefix = "你："
        case "agent": prefix = "助手："
        case "prompt": prefix = "提示："
        default: prefix = ""
        }
        if !prefix.isEmpty {
            var p = AttributedString(prefix)
            p.foregroundColor = palette.textTertiary
            p.font = .system(size: 11.5, weight: .medium)
            result.append(p)
        }
        let markOpen: Character = "\u{0002}"
        let markClose: Character = "\u{0003}"
        var buffer = ""
        var highlighted = false
        func flush() {
            guard !buffer.isEmpty else { return }
            var seg = AttributedString(buffer)
            if highlighted {
                seg.foregroundColor = palette.accent
                seg.font = .system(size: 11.5, weight: .semibold)
                seg.backgroundColor = palette.accentSoft
            } else {
                seg.foregroundColor = palette.textSecondary
                seg.font = .system(size: 11.5)
            }
            result.append(seg)
            buffer.removeAll(keepingCapacity: true)
        }
        for ch in visibleRaw {
            if ch == markOpen {
                flush()
                highlighted = true
            } else if ch == markClose {
                flush()
                highlighted = false
            } else {
                buffer.append(ch)
            }
        }
        flush()
        return result
    }

    /// v0.61 全局全文搜索结果列表（对齐网页端搜索弹窗样式与跳转行为）。
    @ViewBuilder
    private func fullTextSearchResultsSection(hits: [ConversationSearchHit]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(searchHasMore ? "找到 \(hits.count)+ 个会话" : "找到 \(hits.count) 个会话")
                    .font(CodegTheme.caption.weight(.semibold))
                    .foregroundStyle(palette.textTertiary)
                Spacer()
                if let status = searchStatus, status.building {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini).tint(palette.accent)
                        Text("索引 \(status.done)/\(status.total)")
                            .font(CodegTheme.micro)
                            .foregroundStyle(palette.textTertiary)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)

            if let status = searchStatus, !status.enabled {
                HStack(spacing: 8) {
                    Text("服务端全文索引未开启，当前仅支持标题搜索")
                        .font(CodegTheme.micro)
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                    Button {
                        guard !enablingSearchIndex, let client = model.apiClient else { return }
                        enablingSearchIndex = true
                        Task {
                            defer { enablingSearchIndex = false }
                            if let updated = try? await client.conversationSearchSetEnabled(true) {
                                searchStatus = updated
                                scheduleContentSearch(query)
                            }
                        }
                    } label: {
                        Text(enablingSearchIndex ? "开启中…" : "开启索引")
                            .font(CodegTheme.micro.weight(.semibold))
                            .foregroundStyle(palette.accent)
                    }
                    .disabled(enablingSearchIndex)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 10)
            }

            if hits.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 22))
                        .foregroundStyle(palette.textTertiary)
                    Text("没有找到匹配的会话或消息内容")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
            } else {
                ForEach(hits) { hit in
                    let conv = hit.conversation
                    let isSelected = selectedConversationId == conv.id
                    let folderLabel = cachedFolderNames[conv.folderId] ?? ""
                    let agentLabel = model.agentDisplayName(conv.agentType)
                    let timeLabel = compactRelativeTime(hit.best?.at ?? conv.updatedAt ?? conv.createdAt)
                    Button {
                        if let best = hit.best {
                            model.queueSearchLocate(conversationId: conv.id, matchId: best.matchId, query: query)
                        }
                        onSelectConversation(conv)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .center, spacing: 7) {
                                DesktopAgentIcon(agent: conv.agentType, size: 15)
                                    .foregroundStyle(palette.text)
                                if conv.isUnread && !isSelected {
                                    Circle()
                                        .fill(Color(red: 0.25, green: 0.56, blue: 0.98))
                                        .frame(width: 6, height: 6)
                                }
                                Text(displayTitle(conv))
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(palette.text)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if hit.matches > 0 {
                                    Text("\(hit.matches) 处")
                                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                                        .foregroundStyle(palette.textTertiary)
                                }
                            }
                            if let best = hit.best, !best.excerpt.isEmpty {
                                Text(highlightedExcerpt(best.excerpt, role: best.role))
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            HStack(spacing: 4) {
                                if !folderLabel.isEmpty {
                                    Text(folderLabel)
                                    Text("·")
                                }
                                Text(agentLabel)
                                if !timeLabel.isEmpty {
                                    Text("·")
                                    Text(timeLabel)
                                }
                            }
                            .font(CodegTheme.micro)
                            .foregroundStyle(palette.textTertiary)
                            .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(isSelected ? palette.surface : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(CodegButtonStyle())
                    .padding(.horizontal, 6)
                    Divider().overlay(palette.border.opacity(0.6)).padding(.leading, 14)
                }
            }
        }
    }

    private func displayTitle(_ conversation: DbConversationSummary) -> String {
        let raw = conversation.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? "未命名会话" : raw
    }

    private func statusDotColor(_ status: String?) -> Color {
        switch status {
        case "in_progress": return palette.warning
        case "cancelled", "failed", "error": return palette.destructive
        default: return Color(red: 0.25, green: 0.56, blue: 0.98)
        }
    }

    private func compactRelativeTime(_ raw: String?) -> String {
        guard let date = ChineseTime.parseDate(raw) else { return "" }
        let secs = max(0, Int(Date().timeIntervalSince(date)))
        if secs < 60 { return "刚刚" }
        let mins = secs / 60
        if mins < 60 { return "\(mins)m" }
        let hours = mins / 60
        if hours < 24 { return "\(hours)h" }
        let days = hours / 24
        return "\(days)d"
    }
}

// Keep the expensive list outside the menu's animation and latency updates.
private struct SidebarMenuHost<Content: View>: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    var onOpenServers: () -> Void
    var onOpenLiveOverview: () -> Void
    var onOpenSettings: () -> Void
    var onNewChat: () -> Void
    let content: Content
    @State private var showServerMenu = false

    init(onOpenServers: @escaping () -> Void, onOpenLiveOverview: @escaping () -> Void,
         onOpenSettings: @escaping () -> Void, onNewChat: @escaping () -> Void,
         @ViewBuilder content: () -> Content) {
        self.onOpenServers = onOpenServers
        self.onOpenLiveOverview = onOpenLiveOverview
        self.onOpenSettings = onOpenSettings
        self.onNewChat = onNewChat
        self.content = content()
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                content
                footer
            }

            if showServerMenu {
                Color.black.opacity(0.32)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.88)) {
                            showServerMenu = false
                        }
                    }
                    .transition(.opacity)

                inlineServerMenu
                    .padding(.horizontal, 12)
                    .padding(.bottom, 74)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.interactiveSpring(response: 0.26, dampingFraction: 0.86), value: showServerMenu)
        .task(id: showServerMenu) {
            guard showServerMenu else { return }
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            model.refreshServerStatuses()
        }
    }

    // MARK: - Inline Server Switcher Popover & Footer

    private var inlineServerMenu: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "server.rack")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Text("已配置服务器")
                        .font(CodegTheme.caption.weight(.semibold))
                        .foregroundStyle(palette.text)
                }
                Spacer()
                Text("\(model.displayServers.count) 台")
                    .font(CodegTheme.micro.monospacedDigit())
                    .foregroundStyle(palette.textTertiary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(palette.surface, in: Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider().overlay(palette.border)

            if model.displayServers.isEmpty {
                Text("还没有配置服务器")
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(model.displayServers) { server in
                            let isActive = server.id == model.activeServerId
                            let probe = model.probes.results[server.id]
                            let statusColor: Color = {
                                if isActive { return CodegTheme.phaseColor(model.phase) }
                                if probe?.ok == true { return palette.success }
                                if probe?.ok == false { return palette.destructive }
                                return palette.textTertiary.opacity(0.4)
                            }()
                            Button {
                                showServerMenu = false
                                if !isActive {
                                    model.select(server.id)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(statusColor)
                                        .frame(width: 8, height: 8)
                                        .shadow(color: statusColor.opacity(0.5), radius: 3)

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 5) {
                                            Text(server.name)
                                                .font(.system(size: 13.5, weight: isActive ? .semibold : .medium))
                                                .foregroundStyle(palette.text)
                                                .lineLimit(1)
                                            if server.pinned {
                                                Image(systemName: "pin.fill")
                                                    .font(.system(size: 9))
                                                    .foregroundStyle(palette.accent)
                                            }
                                        }
                                        Text(compactHost(server.baseURL))
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(palette.textTertiary)
                                            .lineLimit(1)
                                    }

                                    Spacer(minLength: 4)

                                    if probe?.ok != false, let ms = probe?.latencyMs ?? server.latencyMs {
                                        Text("\(ms) ms")
                                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                            .foregroundStyle(ms < 150 ? palette.success : (ms < 400 ? palette.warning : palette.destructive))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(palette.surface, in: Capsule())
                                    }

                                    if isActive {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 14))
                                            .foregroundStyle(palette.accent)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    isActive ? palette.accentSoft : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(CodegButtonStyle())
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 220)
            }

            Divider().overlay(palette.border)

            Button {
                showServerMenu = false
                onOpenServers()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Text("管理与配置服务器")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.text)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())
        }
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(palette.borderStrong, lineWidth: 0.7)
        )
        .shadow(color: .black.opacity(0.32), radius: 18, y: 6)
    }

    private func compactHost(_ raw: String) -> String {
        raw.replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                if showServerMenu {
                    showServerMenu = false
                    onOpenServers()
                } else {
                    withAnimation(.interactiveSpring(response: 0.26, dampingFraction: 0.86)) {
                        showServerMenu = true
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(CodegTheme.phaseColor(model.phase))
                        .frame(width: 8, height: 8)
                        .shadow(color: CodegTheme.phaseColor(model.phase).opacity(0.55), radius: 3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.activeServer?.name ?? "未选择服务器")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                        Text(showServerMenu ? "再次点击进入配置菜单" : serverSubtitle)
                            .font(CodegTheme.micro)
                            .foregroundStyle(showServerMenu ? palette.accent : palette.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(showServerMenu ? palette.accent : palette.textTertiary)
                        .rotationEffect(.degrees(showServerMenu ? 180 : 0))
                }
                .padding(.horizontal, 10)
                .frame(height: 44)
                .background(
                    showServerMenu ? palette.accentSoft : palette.surface,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(showServerMenu ? palette.accent.opacity(0.45) : palette.border, lineWidth: 0.6)
                )
            }
            .buttonStyle(CodegButtonStyle())

            Button {
                showServerMenu = false
                onOpenLiveOverview()
            } label: {
                let liveCount = model.overviewBadge.count
                let hasWaiting = model.overviewBadge.waiting
                ZStack(alignment: .topTrailing) {
                    Image(systemName: liveCount > 0 ? "rectangle.stack.fill" : "rectangle.stack")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(hasWaiting ? palette.warning : (liveCount > 0 ? palette.accent : palette.text))
                        .frame(width: 40, height: 44)
                        .background(
                            hasWaiting ? palette.warning.opacity(0.14) : (liveCount > 0 ? palette.accentSoft : palette.surface),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(hasWaiting ? palette.warning.opacity(0.45) : (liveCount > 0 ? palette.accent.opacity(0.35) : palette.border), lineWidth: 0.55)
                        )
                    if liveCount > 0 {
                        Text(liveCount > 9 ? "9+" : "\(liveCount)")
                            .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(hasWaiting ? palette.warning : palette.accent, in: Capsule())
                            .offset(x: 3, y: -3)
                    }
                }
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("会话全览")

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(palette.text)
                    .frame(width: 40, height: 44)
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
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(palette.accentForeground)
                    .frame(width: 40, height: 44)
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
}
