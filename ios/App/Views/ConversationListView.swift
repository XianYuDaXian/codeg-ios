import SwiftUI

struct ConversationListView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var path: [ChatRoute]
    var openSheet: (RootSheet) -> Void
    @State private var query = ""
    @State private var showAgents = false
    @State private var expanded = Set<Int>()

    var body: some View {
        let names = Dictionary(model.folders.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let listing = model.listing(query: query, folders: names)
        let pinned = listing.pinned
        let others = listing.recent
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
            } else if listing.roots.isEmpty {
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
                            ConversationBranch(
                                root: conversation,
                                listing: listing,
                                expanded: $expanded,
                                hasFolderRootGuide: false,
                                metrics: .list,
                                content: link
                            )
                        }
                    }
                }
                if !others.isEmpty {
                    Section("全部") {
                        ForEach(others) { conversation in
                            ConversationBranch(
                                root: conversation,
                                listing: listing,
                                expanded: $expanded,
                                hasFolderRootGuide: false,
                                metrics: .list,
                                content: link
                            )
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

    private func link(_ conversation: DbConversationSummary) -> some View {
        NavigationLink(value: ChatRoute(conversationId: conversation.id, agentType: conversation.agentType)) {
            ConversationRow(conversation: conversation, folder: folderName(conversation))
        }
    }

    private func folderName(_ conversation: DbConversationSummary) -> String {
        model.folders.first { $0.id == conversation.folderId }?.name ?? ""
    }
}

struct ConversationTreeMetrics: Equatable {
    let baseLeading: CGFloat
    let folderIndent: CGFloat
    let folderGuideX: CGFloat
    let depthStep: CGFloat
    let maxVisualDepth: Int
    let chevronSlotWidth: CGFloat
    let guideLineWidth: CGFloat

    static let sidebar = ConversationTreeMetrics(
        baseLeading: 8,
        folderIndent: 18,
        folderGuideX: 20,
        depthStep: 18,
        maxVisualDepth: 6,
        chevronSlotWidth: 22,
        guideLineWidth: 1.5
    )

    static let list = ConversationTreeMetrics(
        baseLeading: 0,
        folderIndent: 16,
        folderGuideX: 8,
        depthStep: 18,
        maxVisualDepth: 6,
        chevronSlotWidth: 24,
        guideLineWidth: 1.5
    )

    func contentOriginX(hasFolderRootGuide: Bool) -> CGFloat {
        baseLeading + (hasFolderRootGuide ? folderIndent : 0)
    }

    func chevronSlotLeadingX(visualDepth: Int, hasFolderRootGuide: Bool) -> CGFloat {
        contentOriginX(hasFolderRootGuide: hasFolderRootGuide) + CGFloat(visualDepth) * depthStep
    }

    func guideX(forDepth level: Int, hasFolderRootGuide: Bool) -> CGFloat {
        chevronSlotLeadingX(visualDepth: level, hasFolderRootGuide: hasFolderRootGuide) + chevronSlotWidth / 2
    }
}

struct ConversationTreeRow: Identifiable, Equatable {
    let item: DbConversationSummary
    let depth: Int
    let visualDepth: Int
    let hasChildren: Bool
    let isExpanded: Bool
    let showsChevron: Bool
    let hasFolderRootGuide: Bool
    let folderGuideX: CGFloat?
    let ancestorGuideXs: [CGFloat]
    let ownGuideX: CGFloat
    let showsOwnSubtreeStem: Bool
    let chevronSlotLeadingX: CGFloat
    let chevronSlotWidth: CGFloat
    let contentLeadingX: CGFloat

    var id: Int { item.id }
}

enum ConversationTreeLayout {
    static func rows(
        root: DbConversationSummary,
        listing: ConversationListing,
        expanded: Set<Int>,
        hasFolderRootGuide: Bool = false,
        metrics: ConversationTreeMetrics = .sidebar
    ) -> [ConversationTreeRow] {
        var result: [ConversationTreeRow] = []
        var visited = Set<Int>()
        var stack: [(item: DbConversationSummary, depth: Int)] = [(root, 0)]
        while let current = stack.popLast() {
            guard visited.insert(current.item.id).inserted else { continue }
            let childList = listing.children[current.item.id] ?? []
            let hasChildren = !childList.isEmpty
            let isExpanded = hasChildren && (listing.searching || expanded.contains(current.item.id))
            let showsChevron = hasChildren && !listing.searching
            let visualDepth = min(current.depth, metrics.maxVisualDepth)
            let slotLeadingX = metrics.chevronSlotLeadingX(
                visualDepth: visualDepth,
                hasFolderRootGuide: hasFolderRootGuide
            )
            let ownGuideX = metrics.guideX(
                forDepth: visualDepth,
                hasFolderRootGuide: hasFolderRootGuide
            )
            let ancestorGuideXs = (0..<visualDepth).map { level in
                metrics.guideX(forDepth: level, hasFolderRootGuide: hasFolderRootGuide)
            }
            let row = ConversationTreeRow(
                item: current.item,
                depth: current.depth,
                visualDepth: visualDepth,
                hasChildren: hasChildren,
                isExpanded: isExpanded,
                showsChevron: showsChevron,
                hasFolderRootGuide: hasFolderRootGuide,
                folderGuideX: hasFolderRootGuide ? metrics.folderGuideX : nil,
                ancestorGuideXs: ancestorGuideXs,
                ownGuideX: ownGuideX,
                showsOwnSubtreeStem: isExpanded && visualDepth < metrics.maxVisualDepth,
                chevronSlotLeadingX: slotLeadingX,
                chevronSlotWidth: metrics.chevronSlotWidth,
                contentLeadingX: slotLeadingX + metrics.chevronSlotWidth
            )
            result.append(row)
            if isExpanded {
                for child in childList.reversed() {
                    stack.append((child, current.depth + 1))
                }
            }
        }
        return result
    }
}

private struct ConversationTreeGuideOverlay: View {
    let row: ConversationTreeRow
    let lineWidth: CGFloat
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let height = max(geo.size.height, 1)
            ZStack(alignment: .topLeading) {
                if let fx = row.folderGuideX {
                    Rectangle()
                        .fill(color)
                        .frame(width: lineWidth, height: height)
                        .offset(x: fx - lineWidth / 2, y: 0)
                }
                ForEach(Array(row.ancestorGuideXs.enumerated()), id: \.offset) { _, x in
                    Rectangle()
                        .fill(color)
                        .frame(width: lineWidth, height: height)
                        .offset(x: x - lineWidth / 2, y: 0)
                }
                if row.showsOwnSubtreeStem {
                    let stemTop = height * 0.5 + 8
                    let stemHeight = max(0, height - stemTop)
                    if stemHeight > 0 {
                        Rectangle()
                            .fill(color)
                            .frame(width: lineWidth, height: stemHeight)
                            .offset(x: row.ownGuideX - lineWidth / 2, y: stemTop)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}

struct ConversationTreeRowView<Content: View>: View {
    @Environment(\.codegPalette) private var palette
    let row: ConversationTreeRow
    @Binding var expanded: Set<Int>
    var metrics: ConversationTreeMetrics = .list
    let content: (DbConversationSummary) -> Content

    var body: some View {
        HStack(spacing: 0) {
            if row.chevronSlotLeadingX > 0 {
                Color.clear
                    .frame(width: row.chevronSlotLeadingX, height: 1)
                    .allowsHitTesting(false)
            }

            if row.showsChevron {
                Button {
                    if row.isExpanded {
                        expanded.remove(row.id)
                    } else {
                        expanded.insert(row.id)
                    }
                } label: {
                    Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                        .frame(width: row.chevronSlotWidth, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(row.isExpanded ? "收起子会话" : "展开子会话")
            } else {
                Color.clear
                    .frame(width: row.chevronSlotWidth, height: 1)
                    .allowsHitTesting(false)
            }

            content(row.item)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(alignment: .leading) {
            ConversationTreeGuideOverlay(
                row: row,
                lineWidth: metrics.guideLineWidth,
                color: palette.borderStrong.opacity(0.65)
            )
        }
    }
}

struct ConversationBranch<Content: View>: View {
    let root: DbConversationSummary
    let listing: ConversationListing
    @Binding var expanded: Set<Int>
    var hasFolderRootGuide: Bool = false
    var metrics: ConversationTreeMetrics = .list
    let content: (DbConversationSummary) -> Content

    private var rows: [ConversationTreeRow] {
        ConversationTreeLayout.rows(
            root: root,
            listing: listing,
            expanded: expanded,
            hasFolderRootGuide: hasFolderRootGuide,
            metrics: metrics
        )
    }

    var body: some View {
        ForEach(rows) { row in
            ConversationTreeRowView(
                row: row,
                expanded: $expanded,
                metrics: metrics,
                content: content
            )
        }
    }
}

enum SidebarRecentRow: Identifiable, Equatable {
    case header(groupId: String, title: String, icon: String)
    case conversation(groupId: String, row: ConversationTreeRow)

    var id: String {
        switch self {
        case .header(let groupId, _, _):
            return "hdr-\(groupId)"
        case .conversation(let groupId, let row):
            return "row-\(groupId)-\(row.id)"
        }
    }
}

struct SidebarRecentLayout: Equatable {
    let rows: [SidebarRecentRow]
    let hiddenCount: Int

    static let empty = SidebarRecentLayout(rows: [], hiddenCount: 0)

    /// Builds a single flat list for SwiftUI `LazyVStack`, extracting all active
    /// `in_progress` sessions before applying the initial recent cap so older
    /// running sessions always surface under "进行中".
    static func build(
        pool: [DbConversationSummary],
        listing: ConversationListing,
        expanded: Set<Int>,
        initialLimit: Int,
        showAll: Bool,
        isSearching: Bool,
        metrics: ConversationTreeMetrics = .sidebar,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> SidebarRecentLayout {
        var running: [DbConversationSummary] = []
        var nonRunning: [DbConversationSummary] = []
        running.reserveCapacity(4)
        nonRunning.reserveCapacity(pool.count)
        for conv in pool {
            if conv.status == "in_progress" {
                running.append(conv)
            } else {
                nonRunning.append(conv)
            }
        }

        let limitedNonRunning: [DbConversationSummary]
        if showAll || isSearching || nonRunning.count <= initialLimit {
            limitedNonRunning = nonRunning
        } else {
            limitedNonRunning = Array(nonRunning.prefix(initialLimit))
        }
        let hiddenCount = max(0, nonRunning.count - limitedNonRunning.count)

        var today: [DbConversationSummary] = []
        var yesterday: [DbConversationSummary] = []
        var week: [DbConversationSummary] = []
        var month: [DbConversationSummary] = []
        var earlier: [DbConversationSummary] = []

        let todayStart = calendar.startOfDay(for: now)
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart
        let weekStart = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? yesterdayStart
        let monthStart = calendar.date(byAdding: .day, value: -29, to: todayStart) ?? weekStart

        for conv in limitedNonRunning {
            if let date = ChineseTime.parseDate(conv.updatedAt ?? conv.createdAt) {
                if date >= todayStart {
                    today.append(conv)
                } else if date >= yesterdayStart {
                    yesterday.append(conv)
                } else if date >= weekStart {
                    week.append(conv)
                } else if date >= monthStart {
                    month.append(conv)
                } else {
                    earlier.append(conv)
                }
            } else {
                earlier.append(conv)
            }
        }

        let buckets: [(id: String, title: String, icon: String, items: [DbConversationSummary])] = [
            ("running", "进行中", "waveform.path.ecg", running),
            ("today", "今天", "calendar", today),
            ("yesterday", "昨天", "calendar", yesterday),
            ("week", "近 7 天", "clock", week),
            ("month", "近 30 天", "calendar", month),
            ("earlier", "更早", "archivebox", earlier),
        ]

        var rows: [SidebarRecentRow] = []
        rows.reserveCapacity((running.count + limitedNonRunning.count) + buckets.count)
        for bucket in buckets where !bucket.items.isEmpty {
            rows.append(.header(groupId: bucket.id, title: bucket.title, icon: bucket.icon))
            for root in bucket.items {
                let treeRows = ConversationTreeLayout.rows(
                    root: root,
                    listing: listing,
                    expanded: expanded,
                    hasFolderRootGuide: false,
                    metrics: metrics
                )
                for treeRow in treeRows {
                    rows.append(.conversation(groupId: bucket.id, row: treeRow))
                }
            }
        }
        return SidebarRecentLayout(rows: rows, hiddenCount: hiddenCount)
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
                    .truncationMode(.tail)
                    .frame(minWidth: 0, alignment: .leading)
                if conversation.pinnedAt != nil {
                    Image(systemName: "pin.fill")
                        .font(CodegTheme.caption)
                        .foregroundStyle(CodegTheme.accent)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 8)
                Text(ChineseTime.relative(conversation.parentId == nil ? conversation.updatedAt ?? conversation.createdAt : conversation.createdAt))
                    .font(CodegTheme.caption)
                    .foregroundStyle(CodegTheme.textSecondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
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
                        .truncationMode(.tail)
                        .frame(minWidth: 0, alignment: .leading)
                }
                Spacer(minLength: 8)
                if let status = statusLabel {
                    Text(status)
                        .font(CodegTheme.caption)
                        .foregroundStyle(CodegTheme.text)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(CodegTheme.muted, in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                }
            }
        }
        .padding(.vertical, CodegTheme.s4)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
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

    static func formatISO8601(_ date: Date = Date()) -> String {
        internet.string(from: date)
    }

    private static func parse(_ raw: String?) -> Date? {
        parseDate(raw)
    }
}
