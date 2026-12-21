import AVKit
import PDFKit
import QuickLook
import SwiftUI
import UIKit

enum AuxiliaryPanelTab: String, CaseIterable, Identifiable {
    case overview = "详情"
    case nav = "导航"
    case subagents = "子代理"
    case tasks = "任务"
    case files = "文件"
    case changes = "变更"
    case commits = "提交"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .overview: return "info.circle"
        case .nav: return "list.bullet.indent"
        case .subagents: return "square.stack.3d.up"
        case .tasks: return "checklist"
        case .files: return "folder"
        case .changes: return "plusminus.circle"
        case .commits: return "clock.arrow.circlepath"
        }
    }
}

/// Non-publishing bridge so `InteractiveDrawerHost` can check aux-panel state
/// inside drag gestures without triggering RootView or ChatView re-renders.
final class AuxPanelBridge {
    var isOpen: Bool = false
}

/// Isolated controller for the right-edge Auxiliary Panel so opening, closing,
/// tab switching, and opening file previews never re-render ChatView or RootView.
@MainActor
final class AuxPanelController: ObservableObject {
    @Published var isOpen = false
    @Published var activeTab: AuxiliaryPanelTab = .overview
    @Published var pendingFileTarget: FileLinkTarget? = nil

    weak var bridge: AuxPanelBridge?

    func open(tab: AuxiliaryPanelTab) {
        activeTab = tab
        bridge?.isOpen = true
        isOpen = true
    }

    func openFile(_ target: FileLinkTarget) {
        pendingFileTarget = target
        activeTab = .files
        bridge?.isOpen = true
        isOpen = true
    }

    func close() {
        bridge?.isOpen = false
        isOpen = false
    }
}

/// GPU-composited slide-over host that observes `AuxPanelController` in complete
/// isolation from `ChatView` and `ChatContent`, guaranteeing locked 120fps open/close.
/// Pure height budget for the Auxiliary Panel's Subagents tab so the subagent list and preview
/// scroll independently while keeping the bottom "进入子会话" action pinned above the safe area.
struct SubagentPaneLayout: Equatable {
    static let footerBarHeight: CGFloat = 62
    static let minListHeight: CGFloat = 104
    static let maxListCap: CGFloat = 224
    static let minPreviewHeight: CGFloat = 132

    let listMaxHeight: CGFloat
    let previewMinHeight: CGFloat

    static func compute(
        panelHeight: CGFloat,
        listContentHeight: CGFloat?,
        hasFooterAction: Bool
    ) -> SubagentPaneLayout {
        let usablePanel = panelHeight > 220 ? panelHeight : 560
        let footerReserve: CGFloat = hasFooterAction ? footerBarHeight : 0
        let available = max(minListHeight + minPreviewHeight, usablePanel - footerReserve)
        let dynamicCap = min(maxListCap, max(minListHeight, min(available * 0.38, available - minPreviewHeight)))
        let listHeight: CGFloat
        if let content = listContentHeight, content > 0 {
            listHeight = min(content, dynamicCap)
        } else {
            listHeight = dynamicCap
        }
        let previewMin = max(minPreviewHeight, available - listHeight - 1)
        return SubagentPaneLayout(listMaxHeight: listHeight, previewMinHeight: previewMin)
    }
}

struct AuxiliaryPanelOverlay: View {
    @ObservedObject var controller: AuxPanelController
    let session: ChatSession?
    var onJumpToTurn: (String) -> Void
    var onOpenConversation: ((Int) -> Void)? = nil

    @State private var isMounted = false
    @State private var isPresented = false
    @State private var unmountTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geo in
            let panelWidth = min(geo.size.width * 0.94, 440)
            if isMounted, let session {
                AuxiliaryPanelView(
                    session: session,
                    controller: controller,
                    panelWidth: panelWidth,
                    isPresented: isPresented,
                    onJumpToTurn: onJumpToTurn,
                    onOpenConversation: onOpenConversation,
                    onClose: { controller.close() }
                )
            }
        }
        .allowsHitTesting(isMounted)
        .onChange(of: controller.isOpen) { _, open in
            syncPresentation(open)
        }
        .onAppear {
            if controller.isOpen {
                syncPresentation(true)
            }
        }
    }

    private func syncPresentation(_ open: Bool) {
        unmountTask?.cancel()
        unmountTask = nil
        if open {
            isMounted = true
            // Start offscreen, then slide in on the next frame for a true GPU spring
            DispatchQueue.main.async {
                withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.88)) {
                    isPresented = true
                }
            }
        } else {
            withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.92)) {
                isPresented = false
            }
            unmountTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 270_000_000)
                guard !Task.isCancelled, !controller.isOpen else { return }
                isMounted = false
            }
        }
    }
}

/// Right-edge slide-in Auxiliary Panel mirroring Codeg Web/Desktop:
/// Session Overview, Message Nav, Subagents, Tasks, Workspace Files, Git Changes/Diff, and Git Commits.
struct AuxiliaryPanelView: View {
    @ObservedObject var session: ChatSession
    @ObservedObject var controller: AuxPanelController
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette

    let panelWidth: CGFloat
    let isPresented: Bool
    var onJumpToTurn: ((String) -> Void)? = nil
    var onOpenConversation: ((Int) -> Void)? = nil
    var onClose: () -> Void

    @State private var dragOffset: CGFloat = 0
    @State private var isDraggingHandle = false
    @State private var transitionSettled = false
    @State private var codeWrapLines = true

    // Cached Message Navigation state (never recomputed in body / drag)
    @State private var navSearch = ""
    @State private var cachedNavTurns: [NavTurnItem] = []
    @State private var buildingNavTurns = false

    // Subagent tab state
    @State private var selectedSubagentId: String?
    @State private var subagentListHeight: CGFloat?
    @State private var subagentPanelHeight: CGFloat = 640
    @State private var childTurns: [Int: [MessageTurn]] = [:]
    @State private var loadingChildId: Int?
    @State private var showSubagentPrompt = false

    // Cached Workspace File Tree & Preview state (never rebuilt in body / drag)
    @State private var allWorkspaceFiles: [WorkspaceFileEntry] = []
    @State private var dirChildrenCache: [String: [WorkspaceTreeNode]] = [:]
    @State private var cachedFlatRows: [FlatTreeRow] = []
    @State private var expandedDirPaths: Set<String> = []
    @State private var fileSearch = ""
    @State private var loadingFiles = false
    @State private var previewFilePath: String?
    @State private var previewRootPath: String?
    @State private var previewFullPath: String?
    @State private var previewInsideWorkspace = true
    @State private var previewLineStart: Int?
    @State private var previewLineEnd: Int?
    @State private var previewFileContent: String?
    @State private var previewImage: UIImage?
    @State private var previewPDFData: Data?
    @State private var previewBinaryInfo: String?
    @State private var previewKind: WorkspacePreviewKind = .text
    @State private var previewLocalURL: URL?
    @State private var previewPlayer: AVPlayer?
    @State private var previewError: String?
    @State private var markdownShowSource = false
    @State private var showImageFullscreen = false
    @State private var loadingPreview = false
    @State private var downloadingFile = false
    @State private var downloadFailure: String?
    @State private var shareFileItem: ShareURLItem?
    @State private var fileActionFeedback: String?
    @State private var copiedPreviewPath = false

    // Git Changes & Commits state
    @State private var gitBranch: String?
    @State private var gitChanges: [GitStatusEntry] = []
    @State private var loadingChanges = false
    @State private var selectedDiffFile: String?
    @State private var selectedDiffText: String?
    @State private var loadingDiff = false
    @State private var gitLogs: [GitLogEntry] = []
    @State private var loadingLogs = false
    @State private var commitMessage = ""
    @State private var committing = false
    @State private var gitFeedback: String?

    private var activeTab: AuxiliaryPanelTab { controller.activeTab }

    private var workspaceRoot: String? {
        let p = session.folderPath ?? model.draftFolder?.path
        let trimmed = p?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    var body: some View {
        let baseProgress: CGFloat = isPresented ? 1.0 : 0.0
        let dragProgress = max(0.0, min(1.0, baseProgress - (dragOffset / max(panelWidth, 1))))
        ZStack(alignment: .trailing) {
            Color.black
                .opacity(0.48 * Double(dragProgress))
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)

            ZStack(alignment: .leading) {
                VStack(spacing: 0) {
                    panelHeader
                    tabStrip
                    Divider().overlay(palette.border)
                    tabContent
                }
                .padding(.leading, 14)

                // Dedicated thick left-edge vertical drag handle for smooth swipe-to-dismiss
                ZStack {
                    Rectangle()
                        .fill(palette.surface.opacity(0.92))
                    Capsule()
                        .fill(isDraggingHandle ? palette.accent : palette.textTertiary.opacity(0.65))
                        .frame(width: isDraggingHandle ? 6 : 5, height: isDraggingHandle ? 60 : 50)
                        .animation(.easeOut(duration: 0.14), value: isDraggingHandle)
                }
                .frame(width: 14)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .leading) {
                    Rectangle().fill(palette.borderStrong).frame(width: 0.6).ignoresSafeArea()
                }
                .overlay(alignment: .trailing) {
                    Rectangle().fill(palette.border.opacity(0.6)).frame(width: 0.5).ignoresSafeArea()
                }
                .contentShape(Rectangle().inset(by: -8))
                .highPriorityGesture(
                    DragGesture(minimumDistance: 6, coordinateSpace: .global)
                        .onChanged { value in
                            if !isDraggingHandle {
                                isDraggingHandle = true
                            }
                            dragOffset = max(0, value.translation.width)
                        }
                        .onEnded { value in
                            isDraggingHandle = false
                            if dragOffset > panelWidth * 0.24 || value.predictedEndTranslation.width > panelWidth * 0.40 {
                                onClose()
                            } else {
                                withAnimation(.interactiveSpring(response: 0.26, dampingFraction: 0.86)) {
                                    dragOffset = 0
                                }
                            }
                        }
                )
            }
            .frame(width: panelWidth)
            .frame(maxHeight: .infinity)
            .background(palette.background.ignoresSafeArea())
            .offset(x: isPresented ? max(0, dragOffset) : panelWidth)
            .simultaneousGesture(
                DragGesture(minimumDistance: 22, coordinateSpace: .local)
                    .onChanged { value in
                        // Avoid conflicting with horizontal tab strip scrolling near the top
                        guard value.startLocation.y > 110 else { return }
                        guard abs(value.translation.width) > abs(value.translation.height) * 1.6 else { return }
                        if value.translation.width > 14 {
                            dragOffset = value.translation.width - 14
                        }
                    }
                    .onEnded { value in
                        guard dragOffset > 0 else { return }
                        if dragOffset > panelWidth * 0.28 || value.predictedEndTranslation.width > panelWidth * 0.45 {
                            onClose()
                        } else {
                            withAnimation(.interactiveSpring(response: 0.26, dampingFraction: 0.86)) {
                                dragOffset = 0
                            }
                        }
                    }
            )
        }
        .task {
            // Let the slide-in spring animation run at locked 120fps before kicking off heavy work
            try? await Task.sleep(nanoseconds: 180_000_000)
            transitionSettled = true
            await rebuildNavCache()
            if let pending = controller.pendingFileTarget {
                controller.pendingFileTarget = nil
                await openFileLinkTarget(pending)
            } else {
                await refreshActiveTab()
            }
            await loadBranch()
        }
        .onChange(of: controller.activeTab) { _, _ in
            guard transitionSettled else { return }
            Task { await refreshActiveTab() }
        }
        .onChange(of: controller.pendingFileTarget) { _, target in
            guard let target, transitionSettled else { return }
            controller.pendingFileTarget = nil
            Task { await openFileLinkTarget(target) }
        }
        .onChange(of: session.historyRevision) { _, _ in
            guard transitionSettled else { return }
            Task { await rebuildNavCache() }
        }
        .onChange(of: session.liveNavMessages) { _, _ in
            guard transitionSettled else { return }
            Task { await rebuildNavCache() }
        }
        .onChange(of: expandedDirPaths) { _, _ in
            rebuildFlatRows()
        }
        .onChange(of: fileSearch) { _, _ in
            rebuildFlatRows()
        }
        .alert("下载失败", isPresented: Binding(get: { downloadFailure != nil }, set: { if !$0 { downloadFailure = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(downloadFailure ?? "") }
        .sheet(item: $shareFileItem) { item in
            ShareFileActivitySheet(url: item.url)
                .onAppear { ClientLog.shared.record("download", "share sheet opened") }
        }
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme?.lowercased() == "codeg" {
                model.handleOpenURL(url)
                onClose()
                return .handled
            }
            if let path = AssistantPaths.parse(url) {
                controller.openFile(path)
                return .handled
            }
            return .systemAction
        })
    }

    // MARK: - Header & Tabs

    private var panelHeader: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("辅助面板")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.text)
                if let branch = gitBranch, !branch.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 10))
                        Text(branch)
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                    }
                    .foregroundStyle(palette.accent)
                } else if let name = session.folderName, !name.isEmpty {
                    Text(name)
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Button {
                Task { await refreshActiveTab(force: true) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 32, height: 32)
                    .background(palette.elevated, in: Circle())
            }
            .buttonStyle(CodegButtonStyle())

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 32, height: 32)
                    .background(palette.elevated, in: Circle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("关闭辅助面板")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(palette.surface)
    }

    private var tabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(AuxiliaryPanelTab.allCases) { tab in
                    let selected = activeTab == tab
                    let badge = tabBadge(tab)
                    Button {
                        ClientLog.shared.record("panel", "select \(tab.rawValue)")
                        controller.activeTab = tab
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 11.5, weight: .medium))
                            Text(tab.rawValue)
                                .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                            if let badge, badge > 0 {
                                Text("\(badge)")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(selected ? palette.accentForeground : palette.accent)
                                    .padding(.horizontal, 5)
                                    .frame(minWidth: 16, minHeight: 16)
                                    .background(selected ? palette.accent : palette.accentSoft, in: Capsule())
                            }
                        }
                        .foregroundStyle(selected ? palette.accent : palette.textSecondary)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(selected ? palette.accentSoft : palette.elevated, in: Capsule())
                        .overlay(Capsule().stroke(selected ? palette.accent.opacity(0.4) : palette.border, lineWidth: 0.5))
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(palette.surface)
    }

    private func tabBadge(_ tab: AuxiliaryPanelTab) -> Int? {
        switch tab {
        case .nav:
            let count = cachedNavTurns.count
            return count == 0 ? nil : count
        case .subagents:
            return session.visibleSubagents.isEmpty ? nil : session.visibleSubagents.count
        case .tasks:
            let total = session.backgroundTasks.count + (session.latestPlanEntries.isEmpty ? 0 : session.latestPlanEntries.count)
            return total == 0 ? nil : total
        case .changes:
            return gitChanges.isEmpty ? nil : gitChanges.count
        default:
            return nil
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch activeTab {
        case .overview:
            overviewTab
        case .nav:
            navTab
        case .subagents:
            subagentsTab
        case .tasks:
            tasksTab
        case .files:
            filesTab
        case .changes:
            changesTab
        case .commits:
            commitsTab
        }
    }

    // MARK: - 1. 会话详情 (Overview)

    private var overviewTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                infoCard(title: "会话信息") {
                    infoRow("标题", value: session.title ?? "未命名会话")
                    infoRow("智能体", value: session.agentDisplayName)
                    if let m = session.currentModelLabel, !m.isEmpty {
                        infoRow("当前模型", value: m)
                    }
                    if let t = session.currentThinkingLabel, !t.isEmpty {
                        infoRow("思考强度", value: t)
                    }
                    if let mode = session.currentModeLabel, !mode.isEmpty {
                        infoRow("权限模式", value: mode)
                    }
                    if let cid = session.conversationId {
                        infoRow("会话 ID", value: "#\(cid)", mono: true)
                    }
                    infoRow("连接状态", value: session.isConnected ? (session.isPrompting ? "运行中" : "已连接") : "未连接")
                }

                if !session.latestPlanEntries.isEmpty {
                    planChecklistCard(entries: session.latestPlanEntries)
                }

                infoCard(title: "工作区") {
                    infoRow("目录名", value: session.folderName ?? "聊天模式")
                    if let path = workspaceRoot {
                        infoRow("路径", value: path, mono: true)
                    }
                    if let branch = gitBranch, !branch.isEmpty {
                        infoRow("Git 分支", value: branch, mono: true)
                    }
                    infoRow("子代理数", value: "\(session.visibleSubagents.count)")
                    infoRow("后台任务数", value: "\(session.backgroundTasks.count)")
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await session.loadHistory() }
                    } label: {
                        Label("刷新消息", systemImage: "arrow.clockwise")
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.text)
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                    }
                    .buttonStyle(CodegButtonStyle())

                    Button {
                        Task { await session.reconnect() }
                    } label: {
                        Label("重新连接", systemImage: "bolt.horizontal")
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.accent)
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            }
            .padding(14)
        }
    }

    private func infoCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(CodegTheme.caption.weight(.semibold))
                .foregroundStyle(palette.textTertiary)
            VStack(spacing: 8) {
                content()
            }
            .padding(12)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
        }
    }

    private func infoRow(_ label: String, value: String, mono: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(CodegTheme.caption)
                .foregroundStyle(palette.textSecondary)
                .frame(width: 68, alignment: .leading)
            Text(value)
                .font(mono ? .system(size: 11.5, design: .monospaced) : CodegTheme.caption.weight(.medium))
                .foregroundStyle(palette.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 1b. 计划任务卡片 & 消息导航 (Plan & Message Nav)

    private func planChecklistCard(entries: [PlanEntry]) -> some View {
        let completedCount = entries.filter {
            let st = ($0.status ?? "").lowercased()
            return st == "completed" || st == "done"
        }.count
        let ratio = entries.isEmpty ? 0 : Double(completedCount) / Double(entries.count)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("计划任务")
                    .font(CodegTheme.caption.weight(.semibold))
                    .foregroundStyle(palette.textTertiary)
                Spacer()
                Text("\(completedCount) / \(entries.count)")
                    .font(CodegTheme.micro.weight(.semibold))
                    .foregroundStyle(completedCount == entries.count ? palette.success : palette.accent)
            }
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(palette.border).frame(height: 4)
                        Capsule()
                            .fill(completedCount == entries.count ? palette.success : palette.accent)
                            .frame(width: max(0, geo.size.width * ratio), height: 4)
                    }
                }
                .frame(height: 4)

                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                    let st = (entry.status ?? "").lowercased()
                    HStack(alignment: .top, spacing: 8) {
                        if st == "completed" || st == "done" {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(palette.success)
                        } else if st == "in_progress" || st == "running" {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(palette.accent)
                                .frame(width: 13, height: 13)
                        } else if st == "failed" || st == "cancelled" {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(palette.destructive)
                        } else {
                            Image(systemName: "circle")
                                .font(.system(size: 13))
                                .foregroundStyle(palette.textTertiary)
                        }
                        Text(entry.content)
                            .font(CodegTheme.caption)
                            .foregroundStyle((st == "completed" || st == "done") ? palette.textSecondary : palette.text)
                            .strikethrough(st == "completed" || st == "done")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(12)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
        }
    }

    @State private var navGeneration = 0

    private func rebuildNavCache() async {
        navGeneration += 1
        let generation = navGeneration
        let loaded = session.turns
        let earlier = session.navOutlineTurns
        let live = session.liveNavMessages
        let inFlight = session.inFlightUserTurnId
        buildingNavTurns = cachedNavTurns.isEmpty
        let items = await Task.detached(priority: .userInitiated) {
            NavTurnItem.build(earlier: earlier, loaded: loaded, live: live, inFlight: inFlight)
        }.value
        guard generation == navGeneration else { return }
        cachedNavTurns = items
        buildingNavTurns = false
    }

    private var navTab: some View {
        let needle = navSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let items = needle.isEmpty
            ? cachedNavTurns
            : cachedNavTurns.filter { $0.preview.lowercased().contains(needle) || "#\($0.index)".contains(needle) }
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textTertiary)
                TextField("搜索对话消息快速跳转", text: $navSearch)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !navSearch.isEmpty {
                    Button { navSearch = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.textTertiary)
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.5))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Divider().overlay(palette.border)

            if (buildingNavTurns || !transitionSettled) && cachedNavTurns.isEmpty && !session.turns.isEmpty {
                VStack(spacing: 10) {
                    ProgressView().tint(palette.accent)
                    Text("正在整理消息目录…")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                ContentUnavailableView(
                    cachedNavTurns.isEmpty ? "暂无对话消息" : "没有匹配的消息",
                    systemImage: "list.bullet.indent",
                    description: Text("发送消息后，可在此目录一键定位到任意回合。")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            Button {
                                onJumpToTurn?(item.id)
                                onClose()
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Text("#\(item.index)")
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(palette.accent)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(palette.accentSoft, in: Capsule())
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.preview)
                                            .font(CodegTheme.caption)
                                            .foregroundStyle(palette.text)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                        if item.hasImage {
                                            Label("含图片", systemImage: "photo")
                                                .font(CodegTheme.micro)
                                                .foregroundStyle(palette.textTertiary)
                                        }
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: "arrow.turn.down.right")
                                        .font(.system(size: 11))
                                        .foregroundStyle(palette.textTertiary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(CodegButtonStyle())
                            Divider().overlay(palette.border)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 2. 子代理 (Subagents)

    private var activeSubagent: SubagentItem? {
        if let id = selectedSubagentId, let found = session.visibleSubagents.first(where: { $0.id == id }) {
            return found
        }
        return session.visibleSubagents.last
    }

    private var subagentsTab: some View {
        Group {
            if session.visibleSubagents.isEmpty {
                ContentUnavailableView(
                    "暂无子代理",
                    systemImage: "square.stack.3d.up",
                    description: Text("当主智能体拉起子代理或委托任务时，会在此收纳展示。")
                )
            } else {
                let current = activeSubagent
                let hasEnterConversation = current?.childConversationId != nil && onOpenConversation != nil
                let hasGrokChild = current?.childSessionId != nil && session.agentType == "grok"
                let hasFooter = hasEnterConversation || hasGrokChild
                let layout = SubagentPaneLayout.compute(
                    panelHeight: subagentPanelHeight,
                    listContentHeight: subagentListHeight,
                    hasFooterAction: hasFooter
                )

                VStack(spacing: 0) {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(session.visibleSubagents) { sub in
                                let active = sub.id == current?.id
                                Button {
                                    selectedSubagentId = sub.id
                                    if let cid = sub.childConversationId {
                                        Task { await loadChildTurns(cid) }
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        if sub.isRunning {
                                            ProgressView().controlSize(.mini).tint(palette.accent)
                                        } else {
                                            Circle()
                                                .fill(subagentDotColor(sub))
                                                .frame(width: 7, height: 7)
                                        }
                                        Text(sub.title)
                                            .font(CodegTheme.caption.weight(active ? .semibold : .medium))
                                            .foregroundStyle(active ? palette.accent : palette.text)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Text(subagentStatusLabel(sub.status))
                                            .font(CodegTheme.micro)
                                            .foregroundStyle(subagentDotColor(sub))
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 40)
                                    .background(active ? palette.accentSoft : palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(CodegButtonStyle())
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            subagentListHeight = height
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: layout.listMaxHeight)

                    Divider().overlay(palette.border)

                    if let item = current {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                HStack {
                                    Text(item.title)
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(palette.text)
                                    Spacer()
                                    Text("\(item.agentName) · \(subagentStatusLabel(item.status))")
                                        .font(CodegTheme.micro)
                                        .foregroundStyle(subagentDotColor(item))
                                }

                                if let prompt = item.prompt, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Button {
                                            withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.86)) {
                                                showSubagentPrompt.toggle()
                                            }
                                        } label: {
                                            HStack {
                                                Label("分配任务", systemImage: "text.quote")
                                                    .font(CodegTheme.caption.weight(.semibold))
                                                    .foregroundStyle(palette.textSecondary)
                                                Spacer()
                                                Image(systemName: "chevron.down")
                                                    .font(.system(size: 10))
                                                    .foregroundStyle(palette.textTertiary)
                                                    .rotationEffect(.degrees(showSubagentPrompt ? 180 : 0))
                                            }
                                        }
                                        .buttonStyle(CodegButtonStyle())
                                        Text(showSubagentPrompt ? prompt : CodegPlainText.cleanSummary(prompt, maxChars: 110))
                                            .font(CodegTheme.secondary)
                                            .foregroundStyle(showSubagentPrompt ? palette.text : palette.textSecondary)
                                            .lineLimit(showSubagentPrompt ? nil : 2)
                                            .textSelection(.enabled)
                                    }
                                    .padding(10)
                                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }

                                if let cid = item.childConversationId {
                                    if loadingChildId == cid && (childTurns[cid]?.isEmpty ?? true) {
                                        ProgressView("加载子会话记录…")
                                            .padding(.top, 16)
                                    } else if let turns = childTurns[cid], !turns.isEmpty {
                                        ForEach(turns) { turn in
                                            TurnView(turn: turn)
                                        }
                                    } else {
                                        Text("子会话暂无输出")
                                            .font(CodegTheme.secondary)
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                } else {
                                    if !item.thinkingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        ThinkingBlock(text: item.thinkingText, isStreaming: item.isRunning)
                                    }
                                    if !item.outputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        MarkdownText(item.outputText)
                                    } else if !item.isRunning {
                                        Text(item.status == "cancelled" ? "该子代理已被停止。" : "子代理暂未返回输出。")
                                            .font(CodegTheme.secondary)
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                    if item.isRunning {
                                        HStack(spacing: 6) {
                                            ProgressView().controlSize(.mini).tint(palette.accent)
                                            Text("子代理正在执行…")
                                                .font(CodegTheme.caption)
                                                .foregroundStyle(palette.textSecondary)
                                        }
                                    }
                                }
                            }
                            .padding(14)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .layoutPriority(1)
                        .task(id: item.childConversationId) {
                            if let cid = item.childConversationId {
                                await loadChildTurns(cid)
                            }
                        }

                        if hasFooter {
                            VStack(spacing: 0) {
                                Divider().overlay(palette.border)
                                Group {
                                    if let cid = item.childConversationId, let onOpenConversation {
                                        Button {
                                            onOpenConversation(cid)
                                            onClose()
                                        } label: {
                                            HStack(spacing: 6) {
                                                Image(systemName: "arrow.up.right.square")
                                                    .font(.system(size: 13.5, weight: .semibold))
                                                Text("进入子会话")
                                                    .font(.system(size: 14, weight: .semibold))
                                            }
                                            .foregroundStyle(palette.accentForeground)
                                            .frame(maxWidth: .infinity, minHeight: 42)
                                            .background(palette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        }
                                        .buttonStyle(CodegButtonStyle())
                                    } else if let id = item.childSessionId, session.agentType == "grok" {
                                        GrokChildPanelLink(session: session, childId: id, label: "进入子会话")
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            }
                            .background(palette.surface)
                        }
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    subagentPanelHeight = height
                }
            }
        }
    }

    // MARK: - 2b. 计划与后台任务 (Tasks & Plan)

    private var tasksTab: some View {
        Group {
            if session.backgroundTasks.isEmpty && session.latestPlanEntries.isEmpty {
                ContentUnavailableView(
                    "暂无计划或后台任务",
                    systemImage: "checklist",
                    description: Text("智能体的计划步骤清单与后台命令任务会在此处清晰展示。")
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !session.latestPlanEntries.isEmpty {
                            planChecklistCard(entries: session.latestPlanEntries)
                        }
                        if !session.backgroundTasks.isEmpty {
                            HStack {
                                Text("后台任务（\(session.backgroundTasks.count)）")
                                    .font(CodegTheme.caption.weight(.semibold))
                                    .foregroundStyle(palette.textTertiary)
                                Spacer()
                                if session.backgroundTasks.contains(where: { !$0.isRunning }) {
                                    Button("清理已结束") {
                                        session.clearSettledAsyncTasks()
                                    }
                                    .font(CodegTheme.caption.weight(.semibold))
                                    .foregroundStyle(palette.accent)
                                }
                            }
                            .padding(.horizontal, 2)

                            ForEach(session.backgroundTasks) { task in
                                asyncTaskCard(task)
                            }
                        }
                    }
                    .padding(14)
                }
            }
        }
    }

    private func asyncTaskCard(_ task: AsyncTaskRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(task.isRunning ? palette.accent : (task.state == "failed" ? palette.destructive : palette.success))
                    .frame(width: 7, height: 7)
                Text(task.name.isEmpty ? task.taskId : task.name)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .lineLimit(2)
                Spacer(minLength: 6)
                Text(task.isRunning ? "运行中" : (task.state == "failed" ? "失败" : (task.state == "stopped" ? "已停止" : "已完成")))
                    .font(CodegTheme.micro.weight(.semibold))
                    .foregroundStyle(task.isRunning ? palette.accent : (task.state == "failed" ? palette.destructive : palette.textSecondary))
                if task.isRunning {
                    Button {
                        Task { await session.stopAsyncTask(task.taskId) }
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(palette.destructive)
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            }
            if !task.description.isEmpty {
                Text(task.description)
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(3)
            }
            if let tail = task.outputTail, !tail.isEmpty {
                Text(tail)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.text)
                    .lineLimit(6)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.codeBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(12)
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
    }

    // MARK: - 3. 文件树浏览与常见文件查看 (File Tree & Preview)

    private struct WorkspaceTreeNode: Sendable {
        let name: String
        let relPath: String
        let isDir: Bool
    }

    private struct FlatTreeRow: Identifiable, Sendable {
        let id: String
        let name: String
        let relPath: String
        let isDir: Bool
        let depth: Int
        let childCount: Int
    }

    private func rebuildFileTreeCache(from files: [WorkspaceFileEntry]) async {
        let built: [String: [WorkspaceTreeNode]] = await Task.detached(priority: .userInitiated) {
            var childrenByParent: [String: [WorkspaceTreeNode]] = [:]
            var knownDirs: Set<String> = [""]

            func registerNode(relPath: String, isDir: Bool) {
                let norm = relPath
                    .replacingOccurrences(of: "\\", with: "/")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                guard !norm.isEmpty else { return }
                let comps = norm.split(separator: "/").map(String.init)
                var cur = ""
                for i in 0..<(comps.count - 1) {
                    let parent = cur
                    cur = cur.isEmpty ? comps[i] : "\(cur)/\(comps[i])"
                    if !knownDirs.contains(cur) {
                        knownDirs.insert(cur)
                        childrenByParent[parent, default: []].append(WorkspaceTreeNode(name: comps[i], relPath: cur, isDir: true))
                    }
                }
                let parent = comps.count > 1 ? comps.dropLast().joined(separator: "/") : ""
                let leaf = comps.last ?? norm
                if isDir {
                    if !knownDirs.contains(norm) {
                        knownDirs.insert(norm)
                        childrenByParent[parent, default: []].append(WorkspaceTreeNode(name: leaf, relPath: norm, isDir: true))
                    }
                } else {
                    childrenByParent[parent, default: []].append(WorkspaceTreeNode(name: leaf, relPath: norm, isDir: false))
                }
            }

            for entry in files {
                let isDir = entry.kind == "dir" || entry.kind == "directory"
                registerNode(relPath: entry.path, isDir: isDir)
            }
            for (k, list) in childrenByParent {
                childrenByParent[k] = list.sorted { a, b in
                    if a.isDir != b.isDir { return a.isDir }
                    return a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
            }
            return childrenByParent
        }.value

        dirChildrenCache = built
        rebuildFlatRows()
    }

    private func rebuildFlatRows() {
        let needle = fileSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !needle.isEmpty {
            cachedFlatRows = allWorkspaceFiles
                .filter { $0.path.lowercased().contains(needle) || $0.name.lowercased().contains(needle) }
                .prefix(200)
                .map { entry in
                    FlatTreeRow(
                        id: entry.path,
                        name: entry.path,
                        relPath: entry.path,
                        isDir: entry.kind == "dir" || entry.kind == "directory",
                        depth: 0,
                        childCount: 0
                    )
                }
            return
        }

        var rows: [FlatTreeRow] = []
        func walk(parent: String, depth: Int) {
            guard let kids = dirChildrenCache[parent] else { return }
            for item in kids {
                let subCount = item.isDir ? (dirChildrenCache[item.relPath]?.count ?? 0) : 0
                rows.append(FlatTreeRow(
                    id: item.relPath,
                    name: item.name,
                    relPath: item.relPath,
                    isDir: item.isDir,
                    depth: depth,
                    childCount: subCount
                ))
                if item.isDir && expandedDirPaths.contains(item.relPath) {
                    walk(parent: item.relPath, depth: depth + 1)
                }
            }
        }
        walk(parent: "", depth: 0)
        cachedFlatRows = rows
    }

    private var filesTab: some View {
        Group {
            if let previewPath = previewFilePath {
                filePreviewPane(relPath: previewPath)
            } else if controller.pendingFileTarget != nil {
                VStack(spacing: 10) {
                    ProgressView().tint(palette.accent)
                    Text("正在读取文件…")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if workspaceRoot == nil {
                ContentUnavailableView(
                    "当前为聊天模式",
                    systemImage: "folder",
                    description: Text("绑定工作区目录后，可在此以树状结构浏览项目文件；也可直接点击对话里的文件超链接打开预览。")
                )
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.textTertiary)
                        TextField("搜索文件树…", text: $fileSearch)
                            .font(.system(size: 13))
                            .foregroundStyle(palette.text)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !fileSearch.isEmpty {
                            Button { fileSearch = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.textTertiary)
                            }
                        } else if !expandedDirPaths.isEmpty {
                            Button {
                                expandedDirPaths.removeAll()
                            } label: {
                                Image(systemName: "rectangle.compress.vertical")
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.textSecondary)
                            }
                            .accessibilityLabel("全部折叠")
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)

                    Divider().overlay(palette.border)

                    if downloadingFile || fileActionFeedback != nil {
                        HStack(spacing: 6) {
                            if downloadingFile {
                                ProgressView().controlSize(.mini).tint(palette.accent)
                                Text("正在从服务器下载文件…")
                                    .font(CodegTheme.micro.weight(.medium))
                                    .foregroundStyle(palette.accent)
                            } else if let fb = fileActionFeedback {
                                Text(fb)
                                    .font(CodegTheme.micro.weight(.medium))
                                    .foregroundStyle(palette.accent)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(palette.accentSoft)
                        Divider().overlay(palette.border)
                    }

                    if (loadingFiles || !transitionSettled) && allWorkspaceFiles.isEmpty {
                        ProgressView("加载工作区文件树…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if cachedFlatRows.isEmpty {
                        ContentUnavailableView(
                            fileSearch.isEmpty ? "工作区为空" : "没有匹配的文件",
                            systemImage: "folder"
                        )
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(cachedFlatRows) { row in
                                    let isExpanded = expandedDirPaths.contains(row.relPath)
                                    Button {
                                        if row.isDir {
                                            if isExpanded {
                                                expandedDirPaths.remove(row.relPath)
                                            } else {
                                                expandedDirPaths.insert(row.relPath)
                                            }
                                        } else {
                                            Task { await openFilePreview(row.relPath) }
                                        }
                                    } label: {
                                        HStack(spacing: 6) {
                                            // Tree indentation guides
                                            if row.depth > 0 {
                                                HStack(spacing: 0) {
                                                    ForEach(0..<row.depth, id: \.self) { _ in
                                                        Rectangle()
                                                            .fill(palette.border.opacity(0.6))
                                                            .frame(width: 1)
                                                            .padding(.leading, 7)
                                                            .padding(.trailing, 8)
                                                    }
                                                }
                                                .frame(height: 36)
                                            }

                                            if row.isDir {
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 9.5, weight: .semibold))
                                                    .foregroundStyle(palette.textTertiary)
                                                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                                                    .frame(width: 12)
                                            } else {
                                                Color.clear.frame(width: 12, height: 1)
                                            }

                                            Image(systemName: row.isDir ? (isExpanded ? "folder.fill" : "folder") : fileIconName(row.relPath))
                                                .font(.system(size: 13.5))
                                                .foregroundStyle(row.isDir ? palette.accent : fileIconColor(row.relPath))
                                                .frame(width: 18)

                                            Text(row.name)
                                                .font(.system(size: 13, design: .monospaced))
                                                .foregroundStyle(palette.text)
                                                .lineLimit(1)
                                                .truncationMode(.middle)

                                            Spacer(minLength: 4)

                                            if row.isDir && row.childCount > 0 {
                                                Text("\(row.childCount)")
                                                    .font(CodegTheme.micro)
                                                    .foregroundStyle(palette.textTertiary)
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .frame(minHeight: 36)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(CodegButtonStyle())
                                    .contextMenu {
                                        if row.isDir {
                                            Button {
                                                if isExpanded {
                                                    expandedDirPaths.remove(row.relPath)
                                                } else {
                                                    expandedDirPaths.insert(row.relPath)
                                                }
                                            } label: {
                                                Label(isExpanded ? "折叠目录" : "展开目录", systemImage: isExpanded ? "folder" : "folder.fill")
                                            }
                                            if let root = workspaceRoot {
                                                Button {
                                                    Task { await downloadAndShare(rootPath: root, relPath: row.relPath, isDir: true) }
                                                } label: {
                                                    Label("打包下载 (.zip)", systemImage: "arrow.down.circle")
                                                }
                                            }
                                            Divider()
                                            Button {
                                                UIPasteboard.general.string = row.relPath
                                                showFileFeedback("已复制目录路径")
                                            } label: {
                                                Label("复制相对路径", systemImage: "doc.on.doc")
                                            }
                                            Button {
                                                model.queueComposerInsert("@\(row.relPath) ")
                                                onClose()
                                            } label: {
                                                Label("引用到输入框", systemImage: "text.quote")
                                            }
                                        } else {
                                            Button {
                                                Task { await openFilePreview(row.relPath) }
                                            } label: {
                                                Label("预览文件", systemImage: "eye")
                                            }
                                            if let root = workspaceRoot {
                                                Button {
                                                    Task { await downloadAndShare(rootPath: root, relPath: row.relPath, isDir: false) }
                                                } label: {
                                                    Label("下载 / 分享文件", systemImage: "square.and.arrow.up")
                                                }
                                            }
                                            Divider()
                                            Button {
                                                UIPasteboard.general.string = row.relPath
                                                showFileFeedback("已复制相对路径")
                                            } label: {
                                                Label("复制相对路径", systemImage: "doc.on.doc")
                                            }
                                            if let root = workspaceRoot {
                                                Button {
                                                    let abs = root.hasSuffix("/") ? "\(root)\(row.relPath)" : "\(root)/\(row.relPath)"
                                                    UIPasteboard.general.string = abs
                                                    showFileFeedback("已复制绝对路径")
                                                } label: {
                                                    Label("复制绝对路径", systemImage: "link")
                                                }
                                            }
                                            Button {
                                                model.queueComposerInsert("@\(row.relPath) ")
                                                onClose()
                                            } label: {
                                                Label("引用到输入框", systemImage: "text.quote")
                                            }
                                        }
                                    }
                                    Divider().overlay(palette.border.opacity(0.45))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func filePreviewPane(relPath: String) -> some View {
        let isMD = isMarkdownFile(relPath)
        let displayFullPath = previewFullPath ?? relPath
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    clearPreviewState()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("文件树")
                    }
                    .font(CodegTheme.caption.weight(.semibold))
                    .foregroundStyle(palette.accent)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text((relPath as NSString).lastPathComponent)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let start = previewLineStart {
                        let rangeText = (previewLineEnd != nil && previewLineEnd! > start) ? "L\(start)-L\(previewLineEnd!)" : "L\(start)"
                        Text(rangeText)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.accent)
                    }
                }

                Spacer()

                if let feedback = fileActionFeedback {
                    Text(feedback)
                        .font(CodegTheme.micro.weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .lineLimit(1)
                }

                if previewInsideWorkspace && workspaceRoot != nil {
                    Button {
                        revealInFileTree(relPath: relPath)
                    } label: {
                        Image(systemName: "folder.badge.gearshape")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.textSecondary)
                    }
                    .accessibilityLabel("在文件树中定位")
                }

                if let activeRoot = previewRootPath ?? workspaceRoot {
                    Button {
                        Task { await downloadAndShare(rootPath: activeRoot, relPath: relPath, isDir: false) }
                    } label: {
                        if downloadingFile {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(palette.accent)
                                .frame(width: 18, height: 18)
                        } else {
                            Image(systemName: "arrow.down.circle")
                                .font(.system(size: 14.5))
                                .foregroundStyle(palette.accent)
                        }
                    }
                    .disabled(downloadingFile)
                    .accessibilityLabel("下载或分享文件")
                }

                if previewFileContent != nil && (!isMD || markdownShowSource || previewLineStart != nil) {
                    Button(codeWrapLines ? "横滚" : "换行") {
                        codeWrapLines.toggle()
                    }
                    .font(CodegTheme.micro.weight(.semibold))
                    .foregroundStyle(palette.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(palette.surface, in: Capsule())
                    .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))
                }

                if isMD && previewFileContent != nil {
                    Button(markdownShowSource ? "渲染" : "源码") {
                        markdownShowSource.toggle()
                    }
                    .font(CodegTheme.micro.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(palette.accentSoft, in: Capsule())
                }

                Button {
                    UIPasteboard.general.string = previewFileContent ?? displayFullPath
                    copiedPreviewPath = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        copiedPreviewPath = false
                    }
                } label: {
                    Image(systemName: copiedPreviewPath ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 13))
                        .foregroundStyle(copiedPreviewPath ? palette.success : palette.textSecondary)
                }
                .accessibilityLabel(previewFileContent != nil ? "复制内容" : "复制路径")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(palette.elevated)
            Divider().overlay(palette.border)

            if loadingPreview {
                VStack(spacing: 10) {
                    ProgressView().tint(palette.accent)
                    Text("正在读取文件…")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let img = previewImage {
                VStack(spacing: 12) {
                    Spacer()
                    Button {
                        showImageFullscreen = true
                    } label: {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 420)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                    }
                    .buttonStyle(CodegButtonStyle())
                    Text("轻点图片可全屏多指缩放 · \(Int(img.size.width)) × \(Int(img.size.height))")
                        .font(CodegTheme.micro)
                        .foregroundStyle(palette.textTertiary)
                    Spacer()
                }
                .padding(16)
                .fullScreenCover(isPresented: $showImageFullscreen) {
                    ImageAttachmentLightbox(
                        image: img,
                        title: (relPath as NSString).lastPathComponent,
                        onEditImage: nil,
                        onClose: { showImageFullscreen = false }
                    )
                }
            } else if let pdfData = previewPDFData {
                PDFPreviewRepresentable(data: pdfData)
            } else if let mediaURL = previewLocalURL {
                WorkspaceMediaView(url: mediaURL, player: $previewPlayer)
            } else if let binaryMsg = previewBinaryInfo {
                ScrollView {
                    VStack(spacing: 14) {
                        Image(systemName: fileIconName(relPath))
                            .font(.system(size: 36))
                            .foregroundStyle(palette.accent)
                            .frame(width: 68, height: 68)
                            .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .padding(.top, 24)
                        Text((relPath as NSString).lastPathComponent)
                            .font(.system(size: 16, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.text)
                            .multilineTextAlignment(.center)
                        Text(binaryMsg)
                            .font(CodegTheme.caption)
                            .foregroundStyle(palette.textSecondary)
                            .multilineTextAlignment(.center)
                        Text(displayFullPath)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(palette.textTertiary)
                            .textSelection(.enabled)
                            .multilineTextAlignment(.center)
                            .padding(10)
                            .frame(maxWidth: .infinity)
                            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        if let activeRoot = previewRootPath ?? workspaceRoot {
                            Button {
                                Task { await downloadAndShare(rootPath: activeRoot, relPath: relPath, isDir: false) }
                            } label: {
                                HStack(spacing: 6) {
                                    if downloadingFile {
                                        ProgressView().controlSize(.mini).tint(palette.accentForeground)
                                    } else {
                                        Image(systemName: "arrow.down.circle.fill")
                                    }
                                    Text(downloadingFile ? "正在下载…" : "下载 / 分享文件")
                                }
                                .font(CodegTheme.caption.weight(.semibold))
                                .foregroundStyle(palette.accentForeground)
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .background(palette.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(CodegButtonStyle())
                            .disabled(downloadingFile)
                        }

                        HStack(spacing: 10) {
                            Button {
                                UIPasteboard.general.string = displayFullPath
                                copiedPreviewPath = true
                                Task {
                                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                                    copiedPreviewPath = false
                                }
                            } label: {
                                Label(copiedPreviewPath ? "已复制路径" : "复制路径", systemImage: copiedPreviewPath ? "checkmark" : "doc.on.doc")
                                    .font(CodegTheme.caption.weight(.semibold))
                                    .foregroundStyle(palette.text)
                                    .frame(maxWidth: .infinity, minHeight: 38)
                                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                            }
                            .buttonStyle(CodegButtonStyle())

                            if previewInsideWorkspace && workspaceRoot != nil {
                                Button {
                                    revealInFileTree(relPath: relPath)
                                } label: {
                                    Label("在文件树定位", systemImage: "folder")
                                        .font(CodegTheme.caption.weight(.semibold))
                                        .foregroundStyle(palette.accent)
                                        .frame(maxWidth: .infinity, minHeight: 38)
                                        .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(CodegButtonStyle())
                            }
                        }
                    }
                    .padding(18)
                }
            } else if let err = previewError {
                ContentUnavailableView(
                    "无法预览此文件",
                    systemImage: "doc.questionmark",
                    description: Text("\(err)\n\n\(displayFullPath)")
                )
            } else if let content = previewFileContent {
                if isMD && !markdownShowSource && previewLineStart == nil {
                    ScrollView {
                        MarkdownText(content)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    codePreviewWithLines(content: content, highlightStart: previewLineStart, highlightEnd: previewLineEnd)
                }
            } else {
                ContentUnavailableView("文件内容为空", systemImage: "doc")
            }
        }
    }

    private func codePreviewWithLines(content: String, highlightStart: Int?, highlightEnd: Int?) -> some View {
        let lines = content.components(separatedBy: "\n")
        let endLine = highlightEnd ?? highlightStart
        let gutterWidth: CGFloat = lines.count >= 1000 ? 34 : (lines.count >= 100 ? 28 : 22)
        return ScrollViewReader { proxy in
            Group {
                if codeWrapLines {
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                                let lineNo = idx + 1
                                let isHighlighted = isLineHighlighted(lineNo, start: highlightStart, end: endLine)
                                HStack(alignment: .top, spacing: 8) {
                                    Text("\(lineNo)")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(isHighlighted ? palette.accent : palette.textTertiary.opacity(0.75))
                                        .frame(width: gutterWidth, alignment: .trailing)
                                    Text(line.isEmpty ? " " : line)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(palette.text)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 1.5)
                                .background(isHighlighted ? palette.accent.opacity(0.18) : Color.clear)
                                .id("line-\(lineNo)")
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                    }
                } else {
                    ScrollView([.vertical, .horizontal]) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                                let lineNo = idx + 1
                                let isHighlighted = isLineHighlighted(lineNo, start: highlightStart, end: endLine)
                                HStack(alignment: .top, spacing: 8) {
                                    Text("\(lineNo)")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(isHighlighted ? palette.accent : palette.textTertiary.opacity(0.75))
                                        .frame(width: gutterWidth, alignment: .trailing)
                                    Text(line.isEmpty ? " " : line)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(palette.text)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 1.5)
                                .frame(minWidth: max(200, panelWidth - 20), alignment: .leading)
                                .background(isHighlighted ? palette.accent.opacity(0.18) : Color.clear)
                                .id("line-\(lineNo)")
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            }
            .background(palette.codeBackground)
            .onAppear {
                if let target = highlightStart {
                    let anchorLine = max(1, target - 3)
                    DispatchQueue.main.async {
                        proxy.scrollTo("line-\(anchorLine)", anchor: .top)
                    }
                }
            }
        }
    }

    private func isLineHighlighted(_ lineNo: Int, start: Int?, end: Int?) -> Bool {
        guard let s = start, let e = end else { return false }
        return lineNo >= s && lineNo <= e
    }

    private func clearPreviewState() {
        previewFilePath = nil
        previewRootPath = nil
        previewFullPath = nil
        previewInsideWorkspace = true
        previewLineStart = nil
        previewLineEnd = nil
        previewFileContent = nil
        previewImage = nil
        previewPDFData = nil
        previewBinaryInfo = nil
        previewKind = .text
        previewLocalURL = nil
        previewPlayer?.pause()
        previewPlayer = nil
        previewError = nil
    }

    private func releasePreviewMedia() {
        previewPlayer?.pause()
        previewPlayer = nil
        previewLocalURL = nil
    }

    private func showFileFeedback(_ msg: String) {
        fileActionFeedback = msg
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if fileActionFeedback == msg {
                fileActionFeedback = nil
            }
        }
    }

    private func downloadAndShare(rootPath: String, relPath: String, isDir: Bool) async {
        guard let client = model.apiClient, !downloadingFile else { return }
        downloadingFile = true
        let windows = FileLinkTarget.normalizePath(rootPath).dropFirst().hasPrefix(":/")
        ClientLog.shared.record("download", "start dir=\(isDir) windows=\(windows) driveSlash=\(rootPath.hasPrefix("/") && windows) depth=\(relPath.split(separator: "/").count)")
        defer { downloadingFile = false }
        do {
            let data: Data
            let rawName = (relPath.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
            let fileName: String
            if isDir {
                data = try await client.downloadWorkspaceDir(rootPath: rootPath, path: relPath)
                fileName = rawName.isEmpty ? "workspace.zip" : "\(rawName).zip"
            } else {
                data = try await client.downloadWorkspaceFile(rootPath: rootPath, path: relPath)
                fileName = rawName.isEmpty ? "download.bin" : rawName
            }
            ClientLog.shared.record("download", "received bytes=\(data.count)")
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codeg-downloads", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let localURL = dir.appendingPathComponent(fileName)
            try data.write(to: localURL, options: .atomic)
            ClientLog.shared.record("download", "local write complete")
            shareFileItem = ShareURLItem(url: localURL)
        } catch is CancellationError {
            ClientLog.shared.record("download", "cancelled")
        } catch {
            ClientLog.shared.record("download", "failed status=\((error as? CodegAPIError)?.status ?? 0) code=\((error as NSError).code)")
            downloadFailure = error.localizedDescription
        }
    }

    private func revealInFileTree(relPath: String) {
        let norm = relPath
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let comps = norm.split(separator: "/").map(String.init)
        var cur = ""
        for i in 0..<max(0, comps.count - 1) {
            cur = cur.isEmpty ? comps[i] : "\(cur)/\(comps[i])"
            expandedDirPaths.insert(cur)
        }
        let loaded = dirChildrenCache[comps.dropLast().joined(separator: "/")]?.contains { $0.relPath == norm } == true
        if loaded { clearPreviewState() }
        if allWorkspaceFiles.isEmpty || !loaded {
            Task { await loadFiles() }
        } else {
            rebuildFlatRows()
        }
    }

    private func fileExtension(_ path: String) -> String {
        (path as NSString).pathExtension.lowercased()
    }

    private func isImageFile(_ path: String) -> Bool {
        ["png", "jpg", "jpeg", "webp", "gif", "bmp", "heic", "heif", "ico", "tif", "tiff"].contains(fileExtension(path))
    }

    private func isPDFFile(_ path: String) -> Bool {
        fileExtension(path) == "pdf"
    }

    private func isMarkdownFile(_ path: String) -> Bool {
        ["md", "mdx", "markdown"].contains(fileExtension(path))
    }

    private func fileIconName(_ path: String) -> String {
        if isImageFile(path) { return "photo" }
        if isPDFFile(path) { return "doc.richtext" }
        if isMarkdownFile(path) { return "doc.text.fill" }
        switch fileExtension(path) {
        case "swift", "rs", "ts", "tsx", "js", "jsx", "py", "go", "java", "kt", "c", "cpp", "h", "sh":
            return "chevron.left.forwardslash.chevron.right"
        case "json", "yaml", "yml", "toml", "xml", "plist":
            return "curlybraces"
        default:
            return "doc.text"
        }
    }

    private func fileIconColor(_ path: String) -> Color {
        if isImageFile(path) { return palette.success }
        if isPDFFile(path) { return palette.destructive }
        if isMarkdownFile(path) { return palette.accent }
        return palette.textSecondary
    }

    // MARK: - 4. 变更与 Diff (Changes)

    private var changesTab: some View {
        Group {
            if workspaceRoot == nil {
                ContentUnavailableView("无 Git 工作区", systemImage: "plusminus.circle", description: Text("绑定项目目录后可查看 Git 变更与 Diff。"))
            } else if let file = selectedDiffFile {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Button {
                            selectedDiffFile = nil
                            selectedDiffText = nil
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                Text("变更列表")
                            }
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.accent)
                        }
                        Text((file as NSString).lastPathComponent)
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(palette.elevated)
                    Divider().overlay(palette.border)

                    if loadingDiff {
                        ProgressView("加载 Diff…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        diffViewer(selectedDiffText ?? "")
                    }
                }
            } else {
                VStack(spacing: 0) {
                    if (loadingChanges || !transitionSettled) && gitChanges.isEmpty {
                        ProgressView("读取 Git 状态…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if gitChanges.isEmpty {
                        ContentUnavailableView("工作区干净", systemImage: "checkmark.circle", description: Text("当前没有未提交的变更文件。"))
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(gitChanges) { entry in
                                    Button {
                                        Task { await openDiff(for: entry.file) }
                                    } label: {
                                        HStack(spacing: 10) {
                                            Text(entry.shortBadge)
                                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                                .foregroundStyle(diffBadgeColor(entry.shortBadge))
                                                .frame(width: 22, height: 22)
                                                .background(diffBadgeColor(entry.shortBadge).opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                            Text(entry.file)
                                                .font(.system(size: 12.5, design: .monospaced))
                                                .foregroundStyle(palette.text)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(palette.textTertiary)
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(CodegButtonStyle())
                                    Divider().overlay(palette.border)
                                }
                            }
                        }

                        // Quick Commit Box
                        VStack(alignment: .leading, spacing: 8) {
                            if let fb = gitFeedback {
                                Text(fb)
                                    .font(CodegTheme.micro)
                                    .foregroundStyle(palette.accent)
                            }
                            HStack(spacing: 8) {
                                TextField("输入提交信息 (一键提交全部变更)…", text: $commitMessage)
                                    .font(CodegTheme.caption)
                                    .foregroundStyle(palette.text)
                                    .padding(.horizontal, 10)
                                    .frame(height: 36)
                                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.5))

                                Button {
                                    Task { await performCommitAll() }
                                } label: {
                                    if committing {
                                        ProgressView().controlSize(.mini).tint(.white)
                                            .frame(width: 56, height: 36)
                                            .background(palette.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    } else {
                                        Text("提交")
                                            .font(CodegTheme.caption.weight(.semibold))
                                            .foregroundStyle(palette.accentForeground)
                                            .frame(width: 56, height: 36)
                                            .background(palette.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    }
                                }
                                .disabled(committing || commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        .padding(12)
                        .background(palette.elevated)
                        .overlay(alignment: .top) { Divider().overlay(palette.border) }
                    }
                }
            }
        }
    }

    private func diffViewer(_ raw: String) -> some View {
        let lines = raw.components(separatedBy: "\n")
        return ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("（无文本差异或为新增未跟踪文件）")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                        .padding(14)
                } else {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(line.isEmpty ? " " : line)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(diffLineColor(line))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 1.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(diffLineBg(line))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
        }
        .background(palette.codeBackground)
    }

    // MARK: - 5. 提交记录 (Commits)

    private var commitsTab: some View {
        Group {
            if workspaceRoot == nil {
                ContentUnavailableView("无 Git 工作区", systemImage: "clock.arrow.circlepath")
            } else if (loadingLogs || !transitionSettled) && gitLogs.isEmpty {
                ProgressView("加载提交历史…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if gitLogs.isEmpty {
                ContentUnavailableView("暂无提交记录", systemImage: "clock.arrow.circlepath")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(gitLogs) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(entry.hash)
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(palette.accent)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    Spacer()
                                    Text(ChineseTime.relative(entry.date))
                                        .font(CodegTheme.micro)
                                        .foregroundStyle(palette.textTertiary)
                                }
                                Text(entry.message)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(palette.text)
                                    .lineLimit(2)
                                Text(entry.author)
                                    .font(CodegTheme.micro)
                                    .foregroundStyle(palette.textSecondary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            Divider().overlay(palette.border)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Data Loading

    private func refreshActiveTab(force: Bool = false) async {
        await loadBranch()
        await session.refreshChildConversations()
        if let cid = activeSubagent?.childConversationId {
            await loadChildTurns(cid)
        }
        if force || allWorkspaceFiles.isEmpty {
            await loadFiles()
        }
        await loadChanges()
        if force || gitLogs.isEmpty {
            await loadCommits()
        }
    }

    private func loadBranch() async {
        guard let root = workspaceRoot, let client = model.apiClient else { return }
        gitBranch = try? await client.getGitBranch(path: root)
    }

    private func loadChildTurns(_ childId: Int) async {
        loadingChildId = childId
        childTurns[childId] = await session.loadChildConversationTurns(conversationId: childId)
        if loadingChildId == childId { loadingChildId = nil }
    }

    private func isBinaryArchiveFile(_ path: String) -> Bool {
        WorkspacePreviewKind.classify(path) == .archive
    }

    private func loadFiles() async {
        guard let root = workspaceRoot, let client = model.apiClient else { return }
        loadingFiles = true
        defer { loadingFiles = false }
        if let list = try? await client.listWorkspaceFiles(path: root) {
            allWorkspaceFiles = list
            await rebuildFileTreeCache(from: list)
            if let previewFilePath, dirChildrenCache[(previewFilePath as NSString).deletingLastPathComponent]?.contains(where: { $0.relPath == previewFilePath }) == true {
                releasePreviewMedia()
                clearPreviewState()
            }
        }
    }

    private func openFileLinkTarget(_ target: FileLinkTarget) async {
        var target = target
        let rawPath = target.path
        if rawPath == "~" || rawPath.hasPrefix("~/") || rawPath.hasPrefix("~\\") {
            guard let client = model.apiClient else { return }
            do {
                let home = FileLinkTarget.normalizePath(try await client.getHomeDirectory())
                let rest = String(rawPath.dropFirst(2)).replacingOccurrences(of: "\\", with: "/")
                let expanded = home.hasSuffix("/") ? home + rest : home + "/" + rest
                target = FileLinkTarget(rawURL: target.rawURL, path: expanded, lineStart: target.lineStart, lineEnd: target.lineEnd)
            } catch {
                previewFilePath = target.fileName
                previewFullPath = target.path
                previewInsideWorkspace = false
                previewLineStart = target.lineStart
                previewLineEnd = target.lineEnd
                previewBinaryInfo = "无法解析主目录路径：\(error.localizedDescription)"
                return
            }
        }
        guard let resolved = target.resolveForServer(workspaceRoot: workspaceRoot) else {
            previewFilePath = target.fileName
            previewFullPath = target.path
            previewInsideWorkspace = false
            previewLineStart = target.lineStart
            previewLineEnd = target.lineEnd
            previewBinaryInfo = "此路径需要绑定工作区目录或使用完整绝对路径才能预览。"
            return
        }
        await openFilePreview(
            resolved.relPath,
            overrideRoot: resolved.rootPath,
            fullPath: target.path,
            insideWorkspace: resolved.isInsideWorkspace,
            lineStart: target.lineStart,
            lineEnd: target.lineEnd
        )
        // Preload workspace tree in background if we haven't yet so "在文件树定位" is instant
        if resolved.isInsideWorkspace && allWorkspaceFiles.isEmpty {
            Task { await loadFiles() }
        }
    }

    private func openFilePreview(
        _ relPath: String,
        overrideRoot: String? = nil,
        fullPath: String? = nil,
        insideWorkspace: Bool = true,
        lineStart: Int? = nil,
        lineEnd: Int? = nil
    ) async {
        guard let root = overrideRoot ?? workspaceRoot, let client = model.apiClient else { return }
        previewFilePath = relPath
        previewRootPath = root
        previewFullPath = fullPath ?? (root.hasSuffix("/") ? "\(root)\(relPath)" : "\(root)/\(relPath)")
        previewInsideWorkspace = insideWorkspace
        previewLineStart = lineStart
        previewLineEnd = lineEnd
        previewFileContent = nil
        previewImage = nil
        previewPDFData = nil
        previewBinaryInfo = nil
        previewKind = .text
        previewLocalURL = nil
        previewPlayer?.pause()
        previewPlayer = nil
        previewError = nil
        markdownShowSource = lineStart != nil
        let kind = WorkspacePreviewKind.classify(relPath)
        previewKind = kind
        loadingPreview = true
        defer { loadingPreview = false }

        if kind == .archive {
            previewBinaryInfo = "该文件为压缩或二进制格式（.\(fileExtension(relPath))），不支持直接预览。"
            return
        }

        do {
            if kind == .image {
                let b64 = try await client.readWorkspaceFileBase64(rootPath: root, path: relPath, maxBytes: 12_000_000)
                if let data = Data(base64Encoded: b64), let img = UIImage(data: data) {
                    previewImage = img
                } else {
                    previewError = "图片格式不受支持或数据损坏"
                }
            } else if kind == .pdf {
                let b64 = try await client.readWorkspaceFileBase64(rootPath: root, path: relPath, maxBytes: 16_000_000)
                if let data = Data(base64Encoded: b64) {
                    previewPDFData = data
                } else {
                    previewError = "PDF 数据解码失败"
                }
            } else if kind == .media {
                let data = try await client.downloadWorkspaceFile(rootPath: root, path: relPath)
                let destination = FileManager.default.temporaryDirectory.appendingPathComponent("codeg-preview-\(UUID().uuidString)-\((relPath as NSString).lastPathComponent)")
                try data.write(to: destination, options: .atomic)
                previewLocalURL = destination
                previewPlayer = AVPlayer(url: destination)
            } else if kind == .document {
                // Office/iWork files are binary: QuickLook renders them directly instead of a text read.
                let data = try await client.downloadWorkspaceFile(rootPath: root, path: relPath)
                let destination = FileManager.default.temporaryDirectory.appendingPathComponent("codeg-preview-\(UUID().uuidString)-\((relPath as NSString).lastPathComponent)")
                try data.write(to: destination, options: .atomic)
                previewLocalURL = destination
            } else {
                let preview = try await client.readFilePreview(rootPath: root, path: relPath)
                previewFileContent = preview.content
            }
        } catch {
            previewError = error.localizedDescription
        }
    }

    private func loadChanges() async {
        guard let root = workspaceRoot, let client = model.apiClient else { return }
        loadingChanges = true
        defer { loadingChanges = false }
        if let list = try? await client.gitStatus(path: root) {
            gitChanges = list
        }
    }

    private func openDiff(for file: String) async {
        guard let root = workspaceRoot, let client = model.apiClient else { return }
        selectedDiffFile = file
        loadingDiff = true
        defer { loadingDiff = false }
        selectedDiffText = try? await client.gitDiff(path: root, file: file)
    }

    private func loadCommits() async {
        guard let root = workspaceRoot, let client = model.apiClient else { return }
        loadingLogs = true
        defer { loadingLogs = false }
        if let res = try? await client.gitLog(path: root, limit: 30) {
            gitLogs = res.entries
        }
    }

    private func performCommitAll() async {
        guard let root = workspaceRoot, let client = model.apiClient else { return }
        let msg = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty else { return }
        committing = true
        defer { committing = false }
        do {
            let files = gitChanges.map(\.file)
            let result = try await client.gitCommit(folderId: session.folderId, path: root, message: msg, files: files)
            commitMessage = ""
            gitFeedback = "已提交 \(result.committedFiles) 个文件"
            await loadChanges()
            await loadCommits()
        } catch {
            gitFeedback = "提交失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Helpers

    private func relativePath(_ full: String, root: String) -> String {
        if full.hasPrefix(root) {
            let suffix = String(full.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
            return suffix.isEmpty ? "." : suffix
        }
        return full
    }

    private func subagentDotColor(_ item: SubagentItem) -> Color {
        if item.isRunning { return palette.accent }
        switch item.status.lowercased() {
        case "failed", "error": return palette.destructive
        case "cancelled", "stopped": return palette.textTertiary
        default: return palette.success
        }
    }

    private func subagentStatusLabel(_ status: String) -> String {
        switch status.lowercased() {
        case "running", "in_progress", "pending": return "运行中"
        case "completed": return "已完成"
        case "failed", "error": return "失败"
        case "cancelled", "stopped": return "已停止"
        default: return status
        }
    }

    private func diffBadgeColor(_ badge: String) -> Color {
        switch badge {
        case "A", "?": return palette.success
        case "D": return palette.destructive
        default: return palette.warning
        }
    }

    private func diffLineColor(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return palette.success }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return palette.destructive }
        if line.hasPrefix("@@") { return palette.accent }
        return palette.text
    }

    private func diffLineBg(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return palette.success.opacity(0.12) }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return palette.destructive.opacity(0.12) }
        return Color.clear
    }
}

private struct WorkspaceMediaView: View {
    let url: URL
    @Binding var player: AVPlayer?
    var body: some View {
        if WorkspacePreviewKind.classify(url.lastPathComponent) == .media {
            VideoPlayer(player: player)
                .frame(maxWidth: .infinity, minHeight: 260, maxHeight: 460)
                .onAppear { player?.play() }
                .onDisappear { player?.pause() }
            } else {
                QuickLookPreview(url: url)
            }
        }
    }

private struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        context.coordinator.url = url
        controller.reloadData()
    }
    func makeCoordinator() -> Coordinator { Coordinator(url) }
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(_ url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}

private struct PDFPreviewRepresentable: UIViewRepresentable {
    let data: Data
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .clear
        view.document = PDFDocument(data: data)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document == nil {
            uiView.document = PDFDocument(data: data)
        }
    }
}
