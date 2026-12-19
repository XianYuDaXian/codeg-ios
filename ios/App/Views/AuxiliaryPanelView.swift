import SwiftUI
import UIKit

enum AuxiliaryPanelTab: String, CaseIterable, Identifiable {
    case overview = "详情"
    case subagents = "子代理"
    case files = "文件"
    case changes = "变更"
    case commits = "提交"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .overview: return "info.circle"
        case .subagents: return "square.stack.3d.up"
        case .files: return "folder"
        case .changes: return "plusminus.circle"
        case .commits: return "clock.arrow.circlepath"
        }
    }
}

/// Right-edge slide-in Auxiliary Panel mirroring Codeg Web/Desktop:
/// Session Overview, Subagents, Workspace Files, Git Changes/Diff, and Git Commits.
struct AuxiliaryPanelView: View {
    @ObservedObject var session: ChatSession
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette

    @Binding var activeTab: AuxiliaryPanelTab
    var onClose: () -> Void

    @State private var dragOffset: CGFloat = 0

    // Subagent tab state
    @State private var selectedSubagentId: String?
    @State private var childTurns: [Int: [MessageTurn]] = [:]
    @State private var loadingChildId: Int?
    @State private var showSubagentPrompt = false

    // Workspace Files tab state
    @State private var currentDirPath: String = ""
    @State private var dirEntries: [WorkspaceFileEntry] = []
    @State private var loadingFiles = false
    @State private var previewFilePath: String?
    @State private var previewFileContent: String?
    @State private var loadingPreview = false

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

    private var workspaceRoot: String? {
        let p = session.folderPath ?? model.draftFolder?.path
        let trimmed = p?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    var body: some View {
        GeometryReader { geo in
            let panelWidth = min(geo.size.width * 0.90, 410)
            let dismissProgress = Double(dragOffset / max(panelWidth, 1))
            ZStack(alignment: .trailing) {
                Color.black
                    .opacity(max(0.0, 0.48 * (1.0 - dismissProgress)))
                    .ignoresSafeArea()
                    .onTapGesture(perform: onClose)

                VStack(spacing: 0) {
                    panelHeader
                    tabStrip
                    Divider().overlay(palette.border)
                    tabContent
                }
                .frame(width: panelWidth)
                .frame(maxHeight: .infinity)
                .background(palette.background.ignoresSafeArea())
                .overlay(alignment: .leading) {
                    Rectangle().fill(palette.borderStrong).frame(width: 0.6).ignoresSafeArea()
                }
                .offset(x: max(0, dragOffset))
                .gesture(
                    DragGesture(minimumDistance: 16)
                        .onChanged { value in
                            // Avoid conflicting with horizontal tab strip scrolling near the top
                            guard value.startLocation.y > 105 else { return }
                            guard abs(value.translation.width) > abs(value.translation.height) * 1.4 else { return }
                            if value.translation.width > 0 {
                                dragOffset = value.translation.width
                            }
                        }
                        .onEnded { value in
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
        }
        .task {
            await loadBranch()
            await refreshActiveTab()
        }
        .onChange(of: activeTab) { _, _ in
            Task { await refreshActiveTab() }
        }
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
                        withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.86)) {
                            activeTab = tab
                        }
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
        case .subagents: return session.subagents.isEmpty ? nil : session.subagents.count
        case .changes: return gitChanges.isEmpty ? nil : gitChanges.count
        default: return nil
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch activeTab {
        case .overview:
            overviewTab
        case .subagents:
            subagentsTab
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

                infoCard(title: "工作区") {
                    infoRow("目录名", value: session.folderName ?? "聊天模式")
                    if let path = workspaceRoot {
                        infoRow("路径", value: path, mono: true)
                    }
                    if let branch = gitBranch, !branch.isEmpty {
                        infoRow("Git 分支", value: branch, mono: true)
                    }
                    infoRow("子代理数", value: "\(session.subagents.count)")
                    infoRow("后台任务数", value: "\(session.asyncTasks.count)")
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

    // MARK: - 2. 子代理 (Subagents)

    private var activeSubagent: SubagentItem? {
        if let id = selectedSubagentId, let found = session.subagents.first(where: { $0.id == id }) {
            return found
        }
        return session.subagents.last
    }

    private var subagentsTab: some View {
        Group {
            if session.subagents.isEmpty {
                ContentUnavailableView(
                    "暂无子代理",
                    systemImage: "square.stack.3d.up",
                    description: Text("当主智能体拉起子代理或委托任务时，会在此收纳展示。")
                )
            } else {
                VStack(spacing: 0) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(session.subagents) { sub in
                                let active = sub.id == activeSubagent?.id
                                Button {
                                    selectedSubagentId = sub.id
                                    if let cid = sub.childConversationId {
                                        Task { await loadChildTurns(cid) }
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        if sub.isRunning {
                                            ProgressView().controlSize(.mini).tint(palette.accent)
                                        } else {
                                            Circle()
                                                .fill(subagentDotColor(sub))
                                                .frame(width: 6.5, height: 6.5)
                                        }
                                        Text(sub.title)
                                            .font(CodegTheme.caption.weight(active ? .semibold : .medium))
                                            .lineLimit(1)
                                            .frame(maxWidth: 140, alignment: .leading)
                                    }
                                    .foregroundStyle(active ? palette.accent : palette.textSecondary)
                                    .padding(.horizontal, 10)
                                    .frame(height: 30)
                                    .background(active ? palette.accentSoft : palette.elevated, in: Capsule())
                                    .overlay(Capsule().stroke(active ? palette.accent.opacity(0.4) : palette.border, lineWidth: 0.5))
                                }
                                .buttonStyle(CodegButtonStyle())
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                    Divider().overlay(palette.border)

                    if let item = activeSubagent {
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
                        .task(id: item.childConversationId) {
                            if let cid = item.childConversationId {
                                await loadChildTurns(cid)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 3. 文件浏览器 (Files)

    private var filesTab: some View {
        Group {
            if workspaceRoot == nil {
                ContentUnavailableView(
                    "当前为聊天模式",
                    systemImage: "folder",
                    description: Text("绑定工作区目录后，可在此浏览项目文件与源码。")
                )
            } else if let previewPath = previewFilePath {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Button {
                            previewFilePath = nil
                            previewFileContent = nil
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                Text("返回")
                            }
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.accent)
                        }
                        Text((previewPath as NSString).lastPathComponent)
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                        Spacer()
                        if let text = previewFileContent {
                            Button {
                                UIPasteboard.general.string = text
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(palette.elevated)
                    Divider().overlay(palette.border)

                    if loadingPreview {
                        ProgressView("读取文件…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView([.vertical, .horizontal]) {
                            Text(previewFileContent ?? "无法读取文件内容")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .background(palette.codeBackground)
                    }
                }
            } else {
                VStack(spacing: 0) {
                    if let root = workspaceRoot, !currentDirPath.isEmpty, currentDirPath != root {
                        HStack {
                            Button {
                                let parent = (currentDirPath as NSString).deletingLastPathComponent
                                currentDirPath = parent.hasPrefix(root) ? parent : root
                                Task { await loadFiles() }
                            } label: {
                                Label("上一级", systemImage: "arrow.up.left")
                                    .font(CodegTheme.caption.weight(.semibold))
                                    .foregroundStyle(palette.accent)
                            }
                            Spacer()
                            Text(relativePath(currentDirPath, root: root))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.textTertiary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(palette.elevated)
                        Divider().overlay(palette.border)
                    }

                    if loadingFiles && dirEntries.isEmpty {
                        ProgressView("加载文件列表…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if dirEntries.isEmpty {
                        ContentUnavailableView("空目录", systemImage: "folder")
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(dirEntries) { entry in
                                    Button {
                                        if entry.kind == "dir" || entry.kind == "directory" {
                                            currentDirPath = entry.path
                                            Task { await loadFiles() }
                                        } else {
                                            Task { await openFilePreview(entry.path) }
                                        }
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: (entry.kind == "dir" || entry.kind == "directory") ? "folder.fill" : "doc.text")
                                                .font(.system(size: 14))
                                                .foregroundStyle((entry.kind == "dir" || entry.kind == "directory") ? palette.accent : palette.textSecondary)
                                                .frame(width: 22)
                                            Text(entry.name)
                                                .font(.system(size: 13.5, design: .monospaced))
                                                .foregroundStyle(palette.text)
                                                .lineLimit(1)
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
                    }
                }
            }
        }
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
                    if loadingChanges && gitChanges.isEmpty {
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
        return ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 1) {
                if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("（无文本差异或为新增未跟踪文件）")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                        .padding(14)
                } else {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(line.isEmpty ? " " : line)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(diffLineColor(line))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(diffLineBg(line))
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .background(palette.codeBackground)
    }

    // MARK: - 5. 提交记录 (Commits)

    private var commitsTab: some View {
        Group {
            if workspaceRoot == nil {
                ContentUnavailableView("无 Git 工作区", systemImage: "clock.arrow.circlepath")
            } else if loadingLogs && gitLogs.isEmpty {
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
        switch activeTab {
        case .overview:
            await loadBranch()
            if force { await session.loadHistory() }
        case .subagents:
            await session.refreshChildConversations()
            if let cid = activeSubagent?.childConversationId {
                await loadChildTurns(cid)
            }
        case .files:
            if currentDirPath.isEmpty, let root = workspaceRoot {
                currentDirPath = root
            }
            if force || dirEntries.isEmpty {
                await loadFiles()
            }
        case .changes:
            await loadChanges()
        case .commits:
            if force || gitLogs.isEmpty {
                await loadCommits()
            }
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

    private func loadFiles() async {
        guard let client = model.apiClient, !currentDirPath.isEmpty else { return }
        loadingFiles = true
        defer { loadingFiles = false }
        if let list = try? await client.listDirectoryWithFiles(path: currentDirPath) {
            dirEntries = list.sorted { lhs, rhs in
                let lDir = lhs.kind == "dir" || lhs.kind == "directory"
                let rDir = rhs.kind == "dir" || rhs.kind == "directory"
                if lDir != rDir { return lDir }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }

    private func openFilePreview(_ path: String) async {
        guard let client = model.apiClient else { return }
        previewFilePath = path
        loadingPreview = true
        defer { loadingPreview = false }
        previewFileContent = try? await client.readFilePreview(path: path).content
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
