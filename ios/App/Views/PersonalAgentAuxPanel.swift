import SwiftUI
import UIKit

enum PAAuxTab: String, CaseIterable, Identifiable {
    case activity = "动态"
    case outputs = "产出"
    case workspace = "工作区"
    case stats = "统计"

    var id: String { rawValue }
}

@MainActor
final class PAAuxController: ObservableObject {
    @Published var isOpen = false
    @Published var activeTab: PAAuxTab = .stats

    weak var bridge: AuxPanelBridge?

    func open(tab: PAAuxTab) {
        activeTab = tab
        bridge?.isOpen = true
        isOpen = true
    }

    func close() {
        bridge?.isOpen = false
        isOpen = false
    }
}

struct PersonalAgentAuxOverlay: View {
    @ObservedObject var controller: PAAuxController
    @ObservedObject var session: PersonalAgentSession
    let botEntry: PersonalAgentRosterEntry?
    var onOpenUnderlyingConversation: (Int) -> Void
    var onDeletedBot: () -> Void

    @State private var isMounted = false
    @State private var isPresented = false
    @State private var unmountTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geo in
            let panelWidth = min(geo.size.width * 0.94, 440)
            if isMounted {
                PersonalAgentAuxPanelView(
                    controller: controller,
                    session: session,
                    botEntry: botEntry,
                    panelWidth: panelWidth,
                    isPresented: isPresented,
                    onOpenUnderlyingConversation: onOpenUnderlyingConversation,
                    onDeletedBot: onDeletedBot,
                    onClose: { controller.close() }
                )
            }
        }
        .allowsHitTesting(isMounted)
        .onChange(of: controller.isOpen) { _, open in
            syncPresentation(open)
        }
        .onAppear {
            if controller.isOpen { syncPresentation(true) }
        }
    }

    private func syncPresentation(_ open: Bool) {
        unmountTask?.cancel()
        unmountTask = nil
        if open {
            isMounted = true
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

private struct PersonalAgentAuxPanelView: View {
    @ObservedObject var controller: PAAuxController
    @ObservedObject var session: PersonalAgentSession
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette

    let botEntry: PersonalAgentRosterEntry?
    let panelWidth: CGFloat
    let isPresented: Bool
    var onOpenUnderlyingConversation: (Int) -> Void
    var onDeletedBot: () -> Void
    var onClose: () -> Void

    @State private var dragOffset: CGFloat = 0
    @State private var isDraggingHandle = false
    @State private var transitionSettled = false

    // Tab data
    @State private var activity: PAActivityResponse?
    @State private var routines: [PARoutine] = []
    @State private var outputs: [PAOutputDoc] = []
    @State private var selectedOutput: PAOutputDoc?
    @State private var selectedOutputContent: String?
    @State private var loadingOutputContent = false
    @State private var files: [PAWorkspaceFile] = []
    @State private var editingFile: PAWorkspaceFile?
    @State private var editingFileDraft = ""
    @State private var savingFile = false
    @State private var statsDays = 14
    @State private var stats: PAStatsResponse?
    @State private var loadingTab = false

    // Sheets & Alerts
    @State private var showDetailSheet = false
    @State private var showRoutineSheet = false
    @State private var editingRoutine: PARoutine?
    @State private var showRenameAlert = false
    @State private var renameDraft = ""
    @State private var confirmNewSession = false
    @State private var confirmStopAll = false
    @State private var feedbackText: String?

    private var notifyEnabled: Bool {
        botEntry?.roster.notify ?? true
    }

    private var underlyingConversationId: Int? {
        session.snapshot?.status.segment?.conversationId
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
                    panelChromeHeader
                    segmentedTabs
                    if let feedbackText {
                        Text(feedbackText)
                            .font(CodegTheme.micro.weight(.medium))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 6)
                    }
                    Divider().overlay(palette.border)
                    tabBody
                }
                .padding(.leading, 14)

                // Dedicated thick left-edge vertical drag handle
                ZStack {
                    Rectangle().fill(palette.surface.opacity(0.92))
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
                            if !isDraggingHandle { isDraggingHandle = true }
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
        }
        .task {
            try? await Task.sleep(nanoseconds: 170_000_000)
            transitionSettled = true
            await loadActiveTab()
        }
        .onChange(of: controller.activeTab) { _, _ in
            guard transitionSettled else { return }
            Task { await loadActiveTab() }
        }
        .onChange(of: statsDays) { _, _ in
            guard transitionSettled, controller.activeTab == .stats else { return }
            Task { await loadStats() }
        }
        .alert("重命名个人助手", isPresented: $showRenameAlert) {
            TextField("新名称", text: $renameDraft)
            Button("保存") {
                let next = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !next.isEmpty else { return }
                Task {
                    try? await model.apiClient?.savePersonalAgent(botId: session.botId, name: next)
                    await session.refreshSnapshotOnly()
                    await model.refreshPersonalBots()
                    showToast("已更新名称")
                }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("开启新会话？", isPresented: $confirmNewSession, titleVisibility: .visible) {
            Button("开启新会话") {
                Task {
                    await session.startNewSession()
                    showToast("已开启新会话段")
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("历史消息会保留在时间线中，下一条消息将使用全新的上下文段。")
        }
        .confirmationDialog("全部停下？", isPresented: $confirmStopAll, titleVisibility: .visible) {
            Button("停止当前回复与全部派出任务", role: .destructive) {
                Task {
                    await session.stopAll()
                    showToast("已发出全部停止指令")
                }
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showDetailSheet) {
            PersonalAgentDetailSheet(
                session: session,
                onSaved: {
                    Task {
                        await session.refreshSnapshotOnly()
                        await model.refreshPersonalBots()
                    }
                },
                onDeleted: onDeletedBot
            )
        }
        .sheet(isPresented: $showRoutineSheet) {
            PersonalAgentRoutineEditorSheet(
                botId: session.botId,
                existing: editingRoutine
            ) {
                editingRoutine = nil
                Task { await loadActivity() }
            }
        }
        .sheet(item: $editingFile) { file in
            NavigationStack {
                VStack(spacing: 0) {
                    TextEditor(text: $editingFileDraft)
                        .font(.system(size: 13.5, design: .monospaced))
                        .foregroundStyle(palette.text)
                        .scrollContentBackground(.hidden)
                        .padding(12)
                        .background(palette.background)
                }
                .navigationTitle(file.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { editingFile = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(savingFile ? "保存中…" : "保存") {
                            Task { await saveEditedFile(file) }
                        }
                        .disabled(savingFile)
                    }
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Header (Matches Screenshots 3 & 4)

    private var panelChromeHeader: some View {
        VStack(spacing: 10) {
            HStack {
                Button {
                    guard let id = session.resolvedBotId else { return }
                    Task {
                        await model.actPersonalBotRoster(botId: id, act: notifyEnabled ? "mute" : "notify")
                        showToast(notifyEnabled ? "已静音提醒" : "已开启提醒")
                    }
                } label: {
                    Image(systemName: notifyEnabled ? "bell" : "bell.slash")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(notifyEnabled ? palette.text : palette.textTertiary)
                        .frame(width: 34, height: 34)
                        .background(palette.elevated, in: Circle())
                }
                .buttonStyle(CodegButtonStyle())
                .accessibilityLabel("切换通知提醒")

                Spacer()

                HStack(spacing: 6) {
                    Menu {
                        Button { showDetailSheet = true } label: {
                            Label("查看详情", systemImage: "person.text.rectangle")
                        }
                        Button {
                            editingRoutine = nil
                            showRoutineSheet = true
                        } label: {
                            Label("新建例程", systemImage: "plus")
                        }
                        Divider()
                        if let cid = underlyingConversationId {
                            Button { onOpenUnderlyingConversation(cid) } label: {
                                Label("查看底层会话", systemImage: "eye")
                            }
                        }
                        if session.isTurnActive {
                            Button {
                                Task {
                                    await session.cancelReply()
                                    showToast("已停止当前回复")
                                }
                            } label: {
                                Label("停止当前回复", systemImage: "stop.circle")
                            }
                        } else {
                            Button {
                                Task {
                                    await session.compact()
                                    showToast("已请求压缩上下文")
                                }
                            } label: {
                                Label("压缩上下文", systemImage: "arrow.down.right.and.arrow.up.left")
                            }
                        }
                        Button { confirmNewSession = true } label: {
                            Label("开启新会话…", systemImage: "arrow.counterclockwise")
                        }
                        Divider()
                        Button(role: .destructive) { confirmStopAll = true } label: {
                            Label("全部停下", systemImage: "xmark.octagon")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.text)
                            .frame(width: 34, height: 34)
                            .background(palette.elevated, in: Circle())
                    }

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                            .frame(width: 34, height: 34)
                            .background(palette.elevated, in: Circle())
                    }
                    .buttonStyle(CodegButtonStyle())
                    .accessibilityLabel("关闭面板")
                }
            }

            VStack(spacing: 8) {
                PersonalAgentAvatarView(
                    avatar: session.snapshot?.agent?.avatar ?? botEntry?.avatar ?? PABotAvatar(),
                    name: session.displayName,
                    isPrimary: session.isPrimary,
                    size: 56,
                    isWorking: session.isTurnActive
                )
                Button {
                    renameDraft = session.displayName
                    showRenameAlert = true
                } label: {
                    HStack(spacing: 4) {
                        Text(session.displayName)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(palette.text)
                        Image(systemName: "pencil")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textTertiary)
                    }
                }
                .buttonStyle(CodegButtonStyle())
            }
            .padding(.bottom, 4)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(palette.surface)
    }

    // MARK: - 4 Segmented Pill Tabs (动态 / 产出 / 工作区 / 统计)

    private var segmentedTabs: some View {
        HStack(spacing: 4) {
            ForEach(PAAuxTab.allCases) { tab in
                let selected = controller.activeTab == tab
                Button {
                    controller.activeTab = tab
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? palette.text : palette.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(
                            selected ? palette.elevated : Color.clear,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(selected ? palette.borderStrong : Color.clear, lineWidth: 0.6)
                        )
                }
                .buttonStyle(CodegButtonStyle())
            }
        }
        .padding(4)
        .background(palette.background.opacity(0.6), in: Capsule())
        .overlay(Capsule().stroke(palette.border.opacity(0.6), lineWidth: 0.5))
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
        .background(palette.surface)
    }

    @ViewBuilder
    private var tabBody: some View {
        switch controller.activeTab {
        case .activity:
            activityTab
        case .outputs:
            outputsTab
        case .workspace:
            workspaceTab
        case .stats:
            statsTab
        }
    }

    // MARK: - Tab 1: 动态 (Activity & Routines)

    private var activityTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("例程与近期动态")
                        .font(CodegTheme.caption.weight(.semibold))
                        .foregroundStyle(palette.textTertiary)
                    Spacer()
                    Button {
                        editingRoutine = nil
                        showRoutineSheet = true
                    } label: {
                        Label("新建例程", systemImage: "plus")
                            .font(CodegTheme.micro.weight(.semibold))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(palette.accentSoft, in: Capsule())
                    }
                    .buttonStyle(CodegButtonStyle())
                }

                if loadingTab && activity == nil && routines.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(palette.accent)
                        Text("正在加载动态…").font(CodegTheme.caption).foregroundStyle(palette.textSecondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 80)
                } else {
                    if let act = activity {
                        if !act.needs.isEmpty {
                            activityGroupCard(title: "待你处理", rows: act.needs, tint: palette.warning)
                        }
                        if !act.watching.isEmpty {
                            activityGroupCard(title: "进行中", rows: act.watching, tint: palette.accent)
                        }
                        if !act.done.isEmpty {
                            activityGroupCard(title: "今日完成", rows: act.done, tint: palette.success)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("定时例程 (\(routines.count))")
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.textTertiary)

                        if routines.isEmpty {
                            Text("还没有定时例程，点上方「新建例程」让助手按计划自动巡检或汇报。")
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textTertiary)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        } else {
                            ForEach(routines) { routine in
                                routineCard(routine)
                            }
                        }
                    }
                }
            }
            .padding(14)
        }
        .refreshable { await loadActivity() }
    }

    private func activityGroupCard(title: String, rows: [PAActivityRow], tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 6, height: 6)
                Text(title)
                    .font(CodegTheme.caption.weight(.semibold))
                    .foregroundStyle(palette.textTertiary)
            }
            VStack(spacing: 8) {
                ForEach(rows) { item in
                    if let today = item.today {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(today.title)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.text)
                            if let txt = today.text, !txt.isEmpty {
                                Text(txt)
                                    .font(CodegTheme.caption)
                                    .foregroundStyle(palette.textSecondary)
                                    .lineLimit(2)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
            .padding(10)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(palette.border, lineWidth: 0.5))
        }
    }

    private func routineCard(_ routine: PARoutine) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle()
                    .fill(routine.enabled ? palette.success : palette.textTertiary)
                    .frame(width: 7, height: 7)
                Text(routine.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                Spacer()
                if let cron = routine.cron, !cron.isEmpty {
                    Text(cron)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.textTertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(palette.surface, in: Capsule())
                }
            }
            if !routine.what.isEmpty {
                Text(routine.what)
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                Button {
                    Task {
                        _ = try? await model.apiClient?.actPersonalAgentRoutine(botId: session.botId, routineId: routine.id, action: "run")
                        showToast("已触发运行：\(routine.title)")
                        await loadActivity()
                    }
                } label: {
                    Label("立即运行", systemImage: "play.fill")
                        .font(CodegTheme.micro.weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(palette.accentSoft, in: Capsule())
                }
                .buttonStyle(CodegButtonStyle())

                Button {
                    Task {
                        let act = routine.enabled ? "pause" : "resume"
                        _ = try? await model.apiClient?.actPersonalAgentRoutine(botId: session.botId, routineId: routine.id, action: act)
                        await loadActivity()
                    }
                } label: {
                    Text(routine.enabled ? "暂停" : "恢复")
                        .font(CodegTheme.micro.weight(.medium))
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(palette.surface, in: Capsule())
                }
                .buttonStyle(CodegButtonStyle())

                Spacer()

                Button {
                    Task {
                        _ = try? await model.apiClient?.actPersonalAgentRoutine(botId: session.botId, routineId: routine.id, action: "delete")
                        await loadActivity()
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.destructive)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(CodegButtonStyle())
            }
        }
        .padding(12)
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(palette.border, lineWidth: 0.5))
    }

    // MARK: - Tab 2: 产出 (Outputs)

    private var outputsTab: some View {
        Group {
            if let doc = selectedOutput {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Button {
                            selectedOutput = nil
                            selectedOutputContent = nil
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("产出列表")
                                    .font(CodegTheme.caption.weight(.semibold))
                            }
                            .foregroundStyle(palette.accent)
                        }
                        .buttonStyle(CodegButtonStyle())
                        Text((doc.path as NSString).lastPathComponent)
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                        Spacer()
                        if let content = selectedOutputContent {
                            Button {
                                UIPasteboard.general.string = content
                                showToast("已复制产出全文")
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.textSecondary)
                            }
                            .buttonStyle(CodegButtonStyle())
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(palette.surface)

                    Divider().overlay(palette.border)

                    if loadingOutputContent {
                        ProgressView().tint(palette.accent).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let content = selectedOutputContent {
                        ScrollView {
                            MarkdownText(content)
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if loadingTab && outputs.isEmpty {
                            ProgressView().tint(palette.accent).padding(.vertical, 40)
                        } else if outputs.isEmpty {
                            Text("助手还没有生成文档产出")
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textTertiary)
                                .padding(.vertical, 40)
                        } else {
                            ForEach(outputs) { doc in
                                Button {
                                    Task { await openOutput(doc) }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "doc.richtext")
                                            .font(.system(size: 15))
                                            .foregroundStyle(palette.accent)
                                            .frame(width: 30, height: 30)
                                            .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(doc.path)
                                                .font(.system(size: 13.5, weight: .medium))
                                                .foregroundStyle(palette.text)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Text("\(ByteCountFormatter.string(fromByteCount: Int64(doc.size), countStyle: .file)) · \(doc.modifiedAt.prefix(16).replacingOccurrences(of: "T", with: " "))")
                                                .font(CodegTheme.micro)
                                                .foregroundStyle(palette.textTertiary)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(palette.textTertiary)
                                    }
                                    .padding(11)
                                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                                }
                                .buttonStyle(CodegButtonStyle())
                            }
                        }
                    }
                    .padding(14)
                }
                .refreshable { await loadOutputs() }
            }
        }
    }

    // MARK: - Tab 3: 工作区 (Dispatches + Persona/Memory Files)

    private var workspaceTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                let dispatches = activity?.dispatches ?? []
                if !dispatches.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("派出任务 (\(dispatches.count))")
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.textTertiary)
                        ForEach(dispatches) { item in
                            Button {
                                if let cid = item.conversationId {
                                    onOpenUnderlyingConversation(cid)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(item.state == "running" ? palette.accent : (item.state == "failed" ? palette.destructive : palette.success))
                                        .frame(width: 7, height: 7)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(palette.text)
                                            .lineLimit(1)
                                        Text("\(model.agentDisplayName(item.agentType)) · \(item.state)")
                                            .font(CodegTheme.micro)
                                            .foregroundStyle(palette.textTertiary)
                                    }
                                    Spacer()
                                    if item.conversationId != nil {
                                        Image(systemName: "arrow.up.right.square")
                                            .font(.system(size: 13))
                                            .foregroundStyle(palette.accent)
                                    }
                                }
                                .padding(11)
                                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                            }
                            .buttonStyle(CodegButtonStyle())
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("记忆与人设文件")
                        .font(CodegTheme.caption.weight(.semibold))
                        .foregroundStyle(palette.textTertiary)
                    if loadingTab && files.isEmpty {
                        ProgressView().tint(palette.accent).padding(.vertical, 24)
                    } else if files.isEmpty {
                        Text("暂无工作区文件")
                            .font(CodegTheme.caption)
                            .foregroundStyle(palette.textTertiary)
                    } else {
                        ForEach(files) { file in
                            Button {
                                editingFileDraft = file.content
                                editingFile = file
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "doc.text.fill")
                                        .font(.system(size: 14))
                                        .foregroundStyle(file.exists ? palette.accent : palette.textTertiary)
                                        .frame(width: 28, height: 28)
                                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(file.name)
                                            .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(palette.text)
                                        Text(file.exists ? (CodegPlainText.cleanSummary(file.content, maxChars: 60)) : "尚未创建，点此编辑")
                                            .font(CodegTheme.micro)
                                            .foregroundStyle(palette.textTertiary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "pencil")
                                        .font(.system(size: 12))
                                        .foregroundStyle(palette.textTertiary)
                                }
                                .padding(11)
                                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                            }
                            .buttonStyle(CodegButtonStyle())
                        }
                    }
                }
            }
            .padding(14)
        }
        .refreshable { await loadWorkspace() }
    }

    // MARK: - Tab 4: 统计 (Matches Screenshot 4!)

    private var statsTab: some View {
        let status = session.snapshot?.status
        let agent = session.snapshot?.agent
        let seg = status?.segment
        let usedPct = max(0, min(100, Int((status?.usage?.percent ?? 0).rounded())))
        let autoPct = status?.autoCompactPercent ?? 50
        let agentName = model.agentDisplayName(seg?.agentType ?? agent?.agentType ?? "grok")
        let modelName = seg?.labelSnapshot?.modelLabel ?? agent?.labelSnapshot?.modelLabel ?? ""

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Engine + Segment Card
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "circle.slash")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.text)
                            .frame(width: 36, height: 36)
                            .background(palette.surface, in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(agentName)
                                    .font(.system(size: 14.5, weight: .bold))
                                    .foregroundStyle(palette.text)
                                if !modelName.isEmpty {
                                    Text("· \(modelName)")
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(palette.textSecondary)
                                        .lineLimit(1)
                                }
                            }
                            if let seg {
                                Text("第 \(seg.seq) 段 · \(segmentReasonLabel(seg.startReason)) · 开始于 \(shortDate(seg.startedAt))")
                                    .font(CodegTheme.micro)
                                    .foregroundStyle(palette.textTertiary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        if let cid = seg?.conversationId {
                            Button { onOpenUnderlyingConversation(cid) } label: {
                                Image(systemName: "arrow.up.right.square")
                                    .font(.system(size: 15))
                                    .foregroundStyle(palette.textSecondary)
                                    .frame(width: 30, height: 30)
                            }
                            .buttonStyle(CodegButtonStyle())
                        }
                        Button { showDetailSheet = true } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 15))
                                .foregroundStyle(palette.textSecondary)
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(CodegButtonStyle())
                    }

                    if let pending = seg?.pendingReason, !pending.isEmpty {
                        Text("下一条消息起新会话：\(pending)")
                            .font(CodegTheme.caption.weight(.medium))
                            .foregroundStyle(Color(red: 0.96, green: 0.80, blue: 0.30))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(red: 0.96, green: 0.80, blue: 0.30).opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    if let workdir = status?.workdir ?? agent?.workdir, !workdir.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "folder")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.textTertiary)
                            Text(workdir)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    if let cid = seg?.conversationId {
                        Divider().overlay(palette.border.opacity(0.7))
                        Button { onOpenUnderlyingConversation(cid) } label: {
                            HStack {
                                Text("查看底层会话 #\(cid)")
                                    .font(CodegTheme.caption.weight(.medium))
                                    .foregroundStyle(palette.text)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.textTertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(CodegButtonStyle())
                    }
                }
                .padding(14)
                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.6))

                // Context Usage Card (Matches Screenshot 4)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("上下文")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.text)
                        Spacer()
                        Text("\(usedPct)%")
                            .font(.system(size: 14, weight: .bold).monospacedDigit())
                            .foregroundStyle(palette.text)
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(palette.surface)
                                .frame(height: 6)
                            Capsule()
                                .fill(usedPct >= autoPct ? palette.warning : palette.text)
                                .frame(width: max(4, geo.size.width * CGFloat(usedPct) / 100.0), height: 6)
                            Rectangle()
                                .fill(palette.textTertiary)
                                .frame(width: 1.5, height: 12)
                                .offset(x: geo.size.width * CGFloat(autoPct) / 100.0)
                        }
                    }
                    .frame(height: 12)

                    HStack {
                        Text("0").font(CodegTheme.micro).foregroundStyle(palette.textTertiary)
                        Spacer()
                        Text("\(autoPct)% 自动压缩").font(CodegTheme.micro).foregroundStyle(palette.textTertiary)
                        Spacer()
                        Text("100%").font(CodegTheme.micro).foregroundStyle(palette.textTertiary)
                    }

                    Text("已用 \(usedPct)%（实时）")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                .padding(14)
                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.6))

                // Period Picker
                HStack {
                    Spacer()
                    Menu {
                        Button("近 7 天") { statsDays = 7 }
                        Button("近 14 天") { statsDays = 14 }
                        Button("近 30 天") { statsDays = 30 }
                    } label: {
                        HStack(spacing: 5) {
                            Text("近 \(statsDays) 天")
                                .font(CodegTheme.caption.weight(.semibold))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(palette.text)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(palette.elevated, in: Capsule())
                        .overlay(Capsule().stroke(palette.border, lineWidth: 0.6))
                    }
                    Spacer()
                }

                // KPI Grid
                let ownerCount = stats?.totalOwnerMessages ?? 0
                let replyCount = stats?.totalReplies ?? 0
                let totalTokens = stats?.totalTokens ?? 0
                let totalDispatches = stats?.totalDispatches ?? 0
                let doneDispatches = stats?.totalCompletedDispatches ?? 0

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    kpiCard(
                        title: "对话",
                        value: "\(ownerCount + replyCount)",
                        subtitle: "你 \(ownerCount) · 回复 \(replyCount)"
                    )
                    kpiCard(
                        title: "Token",
                        value: totalTokens > 0 ? formatCompactTokens(totalTokens) : "—",
                        subtitle: totalTokens > 0 ? "近 \(statsDays) 天消耗" : "用量同步后显示"
                    )
                    kpiCard(
                        title: "派出任务",
                        value: "\(totalDispatches)",
                        subtitle: "已完成 \(doneDispatches)"
                    )
                    kpiCard(
                        title: "上下文压缩",
                        value: "\((seg?.compactionsAuto ?? 0) + (seg?.compactionsManual ?? 0))",
                        subtitle: "自动 \(seg?.compactionsAuto ?? 0) · 手动 \(seg?.compactionsManual ?? 0)"
                    )
                }
            }
            .padding(14)
        }
        .refreshable {
            await session.refreshSnapshotOnly()
            await loadStats()
        }
    }

    private func kpiCard(title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(CodegTheme.caption)
                .foregroundStyle(palette.textSecondary)
            Text(value)
                .font(.system(size: 24, weight: .bold).monospacedDigit())
                .foregroundStyle(palette.text)
            Text(subtitle)
                .font(CodegTheme.micro)
                .foregroundStyle(palette.textTertiary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.6))
    }

    // MARK: - Data Loaders

    private func loadActiveTab() async {
        switch controller.activeTab {
        case .activity: await loadActivity()
        case .outputs: await loadOutputs()
        case .workspace: await loadWorkspace()
        case .stats: await loadStats()
        }
    }

    private func loadActivity() async {
        guard let client = model.apiClient else { return }
        loadingTab = true
        defer { loadingTab = false }
        async let actReq = try? client.getPersonalAgentActivity(botId: session.botId)
        async let routReq = try? client.listPersonalAgentRoutines(botId: session.botId)
        let (act, rout) = await (actReq, routReq)
        if let act { activity = act }
        if let rout { routines = rout }
    }

    private func loadOutputs() async {
        guard let client = model.apiClient else { return }
        loadingTab = true
        defer { loadingTab = false }
        if let list = try? await client.getPersonalAgentOutputs(botId: session.botId) {
            outputs = list
        }
    }

    private func openOutput(_ doc: PAOutputDoc) async {
        guard let client = model.apiClient else { return }
        selectedOutput = doc
        selectedOutputContent = nil
        loadingOutputContent = true
        defer { loadingOutputContent = false }
        if let text = try? await client.readPersonalAgentOutput(botId: session.botId, path: doc.path) {
            selectedOutputContent = text
        } else {
            selectedOutputContent = "无法读取文件内容"
        }
    }

    private func loadWorkspace() async {
        guard let client = model.apiClient else { return }
        loadingTab = true
        defer { loadingTab = false }
        async let fileReq = try? client.getPersonalAgentFiles(botId: session.botId)
        async let actReq = try? client.getPersonalAgentActivity(botId: session.botId)
        let (f, a) = await (fileReq, actReq)
        if let f { files = f }
        if let a { activity = a }
    }

    private func saveEditedFile(_ file: PAWorkspaceFile) async {
        guard let client = model.apiClient else { return }
        savingFile = true
        defer { savingFile = false }
        do {
            try await client.savePersonalAgentFile(botId: session.botId, name: file.name, content: editingFileDraft)
            editingFile = nil
            await loadWorkspace()
            showToast("已保存 \(file.name)")
        } catch {
            showToast("保存失败")
        }
    }

    private func loadStats() async {
        guard let client = model.apiClient else { return }
        loadingTab = true
        defer { loadingTab = false }
        if let res = try? await client.getPersonalAgentStats(botId: session.botId, days: statsDays) {
            stats = res
        }
    }

    private func segmentReasonLabel(_ raw: String) -> String {
        switch raw {
        case "first": return "首次启动"
        case "manual": return "手动新开"
        case "config_change": return "配置变更"
        case "compaction": return "压缩续段"
        default: return raw
        }
    }

    private func shortDate(_ iso: String) -> String {
        guard let d = ChineseTime.parseDate(iso) else { return String(iso.prefix(16)) }
        let df = DateFormatter()
        df.dateFormat = "MM/dd HH:mm"
        return df.string(from: d)
    }

    private func formatCompactTokens(_ count: Int) -> String {
        if count >= 1_000_000 { return String(format: "%.1fM", Double(count) / 1_000_000) }
        if count >= 1_000 { return String(format: "%.1fK", Double(count) / 1_000) }
        return "\(count)"
    }

    private func showToast(_ msg: String) {
        feedbackText = msg
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if feedbackText == msg { feedbackText = nil }
        }
    }
}

// MARK: - Detail & Routine Editor Sub-Sheets

private struct PersonalAgentDetailSheet: View {
    @ObservedObject var session: PersonalAgentSession
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    var onSaved: () -> Void
    var onDeleted: () -> Void

    @State private var name = ""
    @State private var instructions = ""
    @State private var saving = false
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("助手名称")
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.textSecondary)
                        TextField("名称", text: $name)
                            .font(.system(size: 15))
                            .foregroundStyle(palette.text)
                            .padding(.horizontal, 12)
                            .frame(height: 44)
                            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("工作说明 / 偏好指令")
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.textSecondary)
                        TextEditor(text: $instructions)
                            .font(.system(size: 14))
                            .foregroundStyle(palette.text)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 140)
                            .padding(10)
                            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))
                    }

                    Button {
                        Task { await save() }
                    } label: {
                        Text(saving ? "保存中…" : "保存修改")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.accentForeground)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(palette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(CodegButtonStyle())
                    .disabled(saving)

                    if !session.isPrimary, let id = session.resolvedBotId {
                        Divider().overlay(palette.border)
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Label("删除此个人助手", systemImage: "trash")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(palette.destructive)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(palette.destructive.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(CodegButtonStyle())
                        .confirmationDialog("删除此个人助手？", isPresented: $confirmDelete, titleVisibility: .visible) {
                            Button("删除助手", role: .destructive) {
                                Task {
                                    await model.deletePersonalBot(botId: id, deleteWorkdir: false)
                                    dismiss()
                                    onDeleted()
                                }
                            }
                            Button("取消", role: .cancel) {}
                        }
                    }
                }
                .padding(16)
            }
            .background(palette.sheetBackground.ignoresSafeArea())
            .navigationTitle("助手详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                name = session.snapshot?.agent?.displayName ?? session.displayName
                instructions = session.snapshot?.agent?.workInstructions ?? ""
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func save() async {
        guard let client = model.apiClient else { return }
        saving = true
        defer { saving = false }
        try? await client.savePersonalAgent(botId: session.botId, name: name, workInstructions: instructions)
        onSaved()
        dismiss()
    }
}

private struct PersonalAgentRoutineEditorSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    let botId: Int?
    let existing: PARoutine?
    var onSaved: () -> Void

    @State private var title = ""
    @State private var what = ""
    @State private var cron = "0 9 * * *"
    @State private var saving = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("例程名称")
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.textSecondary)
                        TextField("例如：早间代码库巡检", text: $title)
                            .font(.system(size: 15))
                            .foregroundStyle(palette.text)
                            .padding(.horizontal, 12)
                            .frame(height: 44)
                            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("执行内容")
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.textSecondary)
                        TextEditor(text: $what)
                            .font(.system(size: 14))
                            .foregroundStyle(palette.text)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 110)
                            .padding(10)
                            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("定时规则（Cron）")
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.textSecondary)
                        TextField("0 9 * * *", text: $cron)
                            .font(.system(size: 14, design: .monospaced))
                            .foregroundStyle(palette.text)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 12)
                            .frame(height: 42)
                            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                cronChip("每早 9 点", "0 9 * * *")
                                cronChip("每小时", "0 * * * *")
                                cronChip("工作日 18 点", "0 18 * * 1-5")
                                cronChip("每周一 10 点", "0 10 * * 1")
                            }
                        }
                    }

                    Button {
                        Task { await save() }
                    } label: {
                        Text(saving ? "保存中…" : "保存例程")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.accentForeground)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(palette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(CodegButtonStyle())
                    .disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || what.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(16)
            }
            .background(palette.sheetBackground.ignoresSafeArea())
            .navigationTitle(existing == nil ? "新建例程" : "编辑例程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                if let existing {
                    title = existing.title
                    what = existing.what
                    cron = existing.cron ?? ""
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func cronChip(_ label: String, _ expr: String) -> some View {
        Button { cron = expr } label: {
            Text(label)
                .font(CodegTheme.micro.weight(.medium))
                .foregroundStyle(cron == expr ? palette.accent : palette.textSecondary)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(cron == expr ? palette.accentSoft : palette.elevated, in: Capsule())
        }
        .buttonStyle(CodegButtonStyle())
    }

    private func save() async {
        guard let client = model.apiClient else { return }
        saving = true
        defer { saving = false }
        _ = try? await client.savePersonalAgentRoutine(
            botId: botId,
            routineId: existing?.id,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            what: what.trimmingCharacters(in: .whitespacesAndNewlines),
            cron: cron
        )
        onSaved()
        dismiss()
    }
}
