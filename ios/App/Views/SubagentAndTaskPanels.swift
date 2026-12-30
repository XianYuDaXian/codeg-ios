import SwiftUI
import UIKit

// MARK: - ProMotion 120Hz Animated Voice Waveform Button

struct VoiceWaveformButton: View {
    @Environment(\.codegPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let isRecording: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if isRecording {
                    if reduceMotion {
                        staticBars
                    } else {
                        TimelineView(.animation(minimumInterval: 1.0 / 120.0)) { context in
                            animatedBars(at: context.date.timeIntervalSinceReferenceDate)
                        }
                    }
                } else {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(palette.text)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
            }
            .frame(width: isRecording ? 56 : 36, height: 36)
            .background(
                Capsule()
                    .fill(isRecording ? palette.destructive.opacity(0.18) : palette.elevated)
            )
            .overlay(
                Capsule()
                    .stroke(isRecording ? palette.destructive.opacity(0.6) : Color.clear, lineWidth: 1)
            )
            .animation(.interactiveSpring(response: 0.28, dampingFraction: 0.82), value: isRecording)
        }
        .buttonStyle(CodegButtonStyle())
        .accessibilityLabel(isRecording ? "停止语音输入" : "语音输入")
    }

    private func animatedBars(at time: TimeInterval) -> some View {
        let phases: [Double] = [0.0, 1.1, 2.2, 3.3, 4.4]
        let speeds: [Double] = [7.5, 9.2, 6.8, 10.1, 8.3]
        return HStack(spacing: 3) {
            ForEach(0..<5, id: \.self) { idx in
                let wave = (sin(time * speeds[idx] + phases[idx]) + 1.0) * 0.5
                let centerWeight: Double = (idx == 2 ? 1.0 : (idx == 1 || idx == 3 ? 0.85 : 0.62))
                let barHeight = 5.0 + wave * 15.0 * centerWeight
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(palette.destructive)
                    .frame(width: 3, height: barHeight)
            }
        }
        .transition(.scale(scale: 0.7).combined(with: .opacity))
    }

    private var staticBars: some View {
        HStack(spacing: 3) {
            ForEach([8.0, 14.0, 18.0, 12.0, 7.0], id: \.self) { h in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(palette.destructive)
                    .frame(width: 3, height: h)
            }
        }
    }
}

// MARK: - Background Async Task Strip & Output Sheet

struct AsyncTaskBannerStrip: View {
    @Environment(\.codegPalette) private var palette
    let tasks: [AsyncTaskRecord]
    var onTap: () -> Void

    private var runningCount: Int {
        tasks.filter(\.isRunning).count
    }

    private var headlineTask: AsyncTaskRecord? {
        tasks.last(where: \.isRunning) ?? tasks.last
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                if runningCount > 0 {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(palette.accent)
                        .frame(width: 16, height: 16)
                } else {
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.success)
                        .frame(width: 16, height: 16)
                }

                Text(runningCount > 0 ? "后台任务 \(runningCount) 运行中" : "后台任务 (\(tasks.count))")
                    .font(CodegTheme.caption.weight(.semibold))
                    .foregroundStyle(runningCount > 0 ? palette.accent : palette.text)
                    .lineLimit(1)

                if let task = headlineTask {
                    Text("· " + CodegPlainText.cleanSummary(task.summary ?? task.description, maxChars: 42))
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.textTertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(runningCount > 0 ? palette.accent.opacity(0.35) : palette.border, lineWidth: 0.7)
            )
        }
        .buttonStyle(CodegButtonStyle())
    }
}

struct TaskLogSnapshot {
    let text: String
    let lineCount: Int
    let byteCount: Int

    init(_ text: String) {
        self.text = text
        byteCount = text.utf8.count
        let finalLine = text.isEmpty || text.last?.isNewline == true ? 0 : 1
        lineCount = text.reduce(into: finalLine) { count, character in
            if character.isNewline { count += 1 }
        }
    }
}

struct AsyncTaskOutputSheet: View {
    @ObservedObject var session: ChatSession
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    @Environment(\.scenePhase) private var scenePhase
    @State private var fullOutputByTask: [String: TaskLogSnapshot] = [:]
    @State private var logErrors: [String: String] = [:]
    @State private var loadingFileTaskIds: Set<String> = []

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    if session.backgroundTasks.isEmpty {
                        ContentUnavailableView(
                            "暂无后台任务",
                            systemImage: "terminal",
                            description: Text("当智能体启动长时间运行的后台命令或异步作业时，会在此实时展示输出。")
                        )
                        .padding(.top, 48)
                    } else {
                        ForEach(session.backgroundTasks) { task in
                            taskCard(task)
                                .task(id: "\(scenePhase)-\(task.state)-\(task.outputFilePath ?? "")") {
                                    guard scenePhase == .active, fullOutputByTask[task.taskId] != nil else { return }
                                    await reloadLog(task)
                                }
                        }
                    }
                }
                .padding(16)
            }
            .background(palette.groupedBackground.ignoresSafeArea())
            .navigationTitle("后台任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .foregroundStyle(palette.textSecondary)
                }
                if session.backgroundTasks.contains(where: { !$0.isRunning }) {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("清除已结束") {
                            session.clearSettledAsyncTasks()
                        }
                        .font(CodegTheme.secondary)
                        .foregroundStyle(palette.accent)
                    }
                }
            }
        }
    }

    private func reloadLog(_ task: AsyncTaskRecord) async {
        guard let path = task.outputFilePath, loadingFileTaskIds.insert(task.taskId).inserted else { return }
        defer { loadingFileTaskIds.remove(task.taskId) }
        do {
            let content = try await session.loadTaskOutputFile(path: path)
            guard !Task.isCancelled else { return }
            fullOutputByTask[task.taskId] = await Task.detached { TaskLogSnapshot(content) }.value
            logErrors[task.taskId] = nil
        } catch {
            guard !Task.isCancelled else { return }
            logErrors[task.taskId] = "读取日志失败（单文件上限 16 MB）：\(error.localizedDescription)"
        }
    }

    private func taskCard(_ task: AsyncTaskRecord) -> some View {
        let displayedOutput = fullOutputByTask[task.taskId]?.text ?? task.outputTail ?? ""
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                statusIcon(task)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 3) {
                    Text(task.description.isEmpty ? task.name : task.description)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.text)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Text(statusLabel(task.state))
                            .font(CodegTheme.micro.weight(.semibold))
                            .foregroundStyle(statusColor(task))
                        Text(task.typeBadge)
                            .font(CodegTheme.micro)
                            .foregroundStyle(palette.textTertiary)
                        if let phase = task.phase, !phase.isEmpty {
                            Text(phase)
                                .font(CodegTheme.micro)
                                .foregroundStyle(palette.textTertiary)
                                .lineLimit(1)
                        }
                        if let code = task.exitCode {
                            Text("exit \(code)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(code == 0 ? palette.textTertiary : palette.destructive)
                        }
                    }
                }

                Spacer(minLength: 4)

                if task.isRunning && task.canStop {
                    Button {
                        Task { await session.stopAsyncTask(task.taskId) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 10, weight: .bold))
                            Text("停止")
                                .font(CodegTheme.caption.weight(.semibold))
                        }
                        .foregroundStyle(palette.destructive)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(palette.destructive.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            }

            if let summary = task.summary, !summary.isEmpty, summary != task.description {
                Text(CodegPlainText.cleanSummary(summary, maxChars: 220))
                    .font(CodegTheme.secondary)
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let error = logErrors[task.taskId] {
                Text(error).font(CodegTheme.caption).foregroundStyle(palette.destructive)
            }
            if let full = fullOutputByTask[task.taskId] {
                Text("\(task.taskType == "monitor" ? "监控脚本输出" : "任务日志") · \(full.lineCount) 行 · \(full.byteCount) 字节")
                    .font(CodegTheme.micro).foregroundStyle(palette.textTertiary)
                if task.taskType == "monitor" && full.lineCount <= 1 {
                    Text("此文件只记录监控脚本打印的内容。详细执行日志请查看被监控的任务。")
                        .font(CodegTheme.caption).foregroundStyle(palette.textSecondary)
                }
            }
            if !displayedOutput.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(fullOutputByTask[task.taskId] != nil ? (task.isRunning ? "已加载的日志" : "完整输出") : "实时输出")
                            .font(CodegTheme.micro.weight(.semibold))
                            .foregroundStyle(palette.textTertiary)
                        Spacer()
                        Button {
                            UIPasteboard.general.string = displayedOutput
                        } label: {
                            Label("复制", systemImage: "doc.on.doc")
                                .font(CodegTheme.micro)
                                .foregroundStyle(palette.textSecondary)
                        }
                        .buttonStyle(CodegButtonStyle())
                    }

                    ScrollView {
                        Text(displayedOutput)
                            .font(CodegTheme.code)
                            .foregroundStyle(palette.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 220)
                    .padding(10)
                    .background(palette.codeBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

            if let path = task.outputFilePath, !path.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textTertiary)
                    Text(path)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button {
                        Task { await reloadLog(task) }
                    } label: {
                        if loadingFileTaskIds.contains(task.taskId) {
                            ProgressView().controlSize(.mini).tint(palette.accent)
                        } else {
                            Text(fullOutputByTask[task.taskId] != nil ? "刷新日志" : "加载完整日志")
                                .font(CodegTheme.caption.weight(.semibold))
                                .foregroundStyle(palette.accent)
                        }
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            }
        }
        .padding(14)
        .background(palette.groupedCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(palette.border, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private func statusIcon(_ task: AsyncTaskRecord) -> some View {
        if task.isRunning {
            ProgressView().controlSize(.small).tint(palette.accent)
        } else if task.state == "failed" {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.destructive)
        } else if task.state == "stopped" || task.state == "cancelled" {
            Image(systemName: "stop.circle.fill")
                .foregroundStyle(palette.textTertiary)
        } else {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(palette.success)
        }
    }

    private func statusLabel(_ status: String) -> String {
        switch status.lowercased() {
        case "running", "in_progress": return "运行中"
        case "completed": return "已完成"
        case "failed": return "失败"
        case "stopped", "cancelled": return "已停止"
        default: return status
        }
    }

    private func statusColor(_ task: AsyncTaskRecord) -> Color {
        if task.isRunning { return palette.accent }
        if task.state == "failed" { return palette.destructive }
        if task.state == "stopped" || task.state == "cancelled" { return palette.textTertiary }
        return palette.success
    }
}

// MARK: - Top-Right Subagent Dropdown Pill

struct SubagentNavMenuButton: View {
    @ObservedObject var session: ChatSession
    @Environment(\.codegPalette) private var palette
    var onSelect: (String) -> Void

    private var hasRunning: Bool {
        session.visibleSubagents.contains(where: \.isRunning)
    }

    var body: some View {
        if !session.visibleSubagents.isEmpty {
            Menu {
                ForEach(session.visibleSubagents) { sub in
                    Button {
                        onSelect(sub.id)
                    } label: {
                        Label {
                            Text(sub.title)
                        } icon: {
                            Image(systemName: menuIcon(sub))
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    if hasRunning {
                        Circle()
                            .fill(palette.accent)
                            .frame(width: 6.5, height: 6.5)
                    } else {
                        Image(systemName: "square.stack.3d.up")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                    }
                    Text("\(session.visibleSubagents.count)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(hasRunning ? palette.accent : palette.text)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                }
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(hasRunning ? palette.accentSoft : palette.elevated, in: Capsule())
                .overlay(Capsule().stroke(hasRunning ? palette.accent.opacity(0.4) : palette.border, lineWidth: 0.5))
            }
            .accessibilityLabel("子代理列表")
            .transition(.scale(scale: 0.85).combined(with: .opacity))
        }
    }

    private func menuIcon(_ sub: SubagentItem) -> String {
        if sub.isRunning { return "bolt.circle.fill" }
        switch sub.status.lowercased() {
        case "failed", "error": return "exclamationmark.triangle"
        case "cancelled", "stopped": return "stop.circle"
        default: return "checkmark.circle"
        }
    }
}

// MARK: - Right-Edge Slide-In Subagent Inspector Panel

struct SubagentDrawerPanel: View {
    @ObservedObject var session: ChatSession
    @Binding var selectedSubagentId: String?
    var onClose: () -> Void

    @Environment(\.codegPalette) private var palette
    @State private var childTurns: [Int: [MessageTurn]] = [:]
    @State private var loadingChildId: Int?
    @State private var showPrompt = false
    @State private var dragOffset: CGFloat = 0

    private var current: SubagentItem? {
        if let id = selectedSubagentId, let found = session.visibleSubagents.first(where: { $0.id == id }) {
            return found
        }
        return session.visibleSubagents.last
    }

    var body: some View {
        GeometryReader { geo in
            let panelWidth = min(geo.size.width * 0.88, 390)
            let dismissProgress = Double(dragOffset / max(panelWidth, 1))
            ZStack(alignment: .trailing) {
                Color.black
                    .opacity(max(0.0, 0.48 * (1.0 - dismissProgress)))
                    .ignoresSafeArea()
                    .onTapGesture(perform: onClose)

                VStack(spacing: 0) {
                    panelHeader
                    if session.visibleSubagents.count > 1 {
                        subagentSwitcherStrip
                    }
                    Divider().overlay(palette.border)
                    panelBody
                }
                .frame(width: panelWidth)
                .frame(maxHeight: .infinity)
                .background(palette.background.ignoresSafeArea())
                .overlay(alignment: .leading) {
                    Rectangle().fill(palette.borderStrong).frame(width: 0.6).ignoresSafeArea()
                }
                .shadow(color: .black.opacity(0.32), radius: 22, x: -8, y: 0)
                .offset(x: max(0, dragOffset))
                .gesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { value in
                            if value.translation.width > 0 {
                                dragOffset = value.translation.width
                            }
                        }
                        .onEnded { value in
                            if value.translation.width > panelWidth * 0.28 || value.predictedEndTranslation.width > panelWidth * 0.45 {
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
        .task(id: current?.childConversationId) {
            await loadChildIfNeeded()
        }
    }

    private var panelHeader: some View {
        HStack(spacing: 10) {
            if let item = current {
                statusBadge(for: item)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                    Text("\(item.agentName) · \(statusText(item.status))")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
            } else {
                Text("子代理")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.text)
            }
            Spacer(minLength: 4)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 32, height: 32)
                    .background(palette.elevated, in: Circle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("关闭子代理面板")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(palette.surface)
    }

    private var subagentSwitcherStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(session.visibleSubagents) { item in
                    let active = item.id == current?.id
                    Button {
                        withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.86)) {
                            selectedSubagentId = item.id
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if item.isRunning {
                                ProgressView().controlSize(.mini).tint(palette.accent)
                            } else {
                                Circle()
                                    .fill(dotColor(item))
                                    .frame(width: 7, height: 7)
                            }
                            Text(item.title)
                                .font(CodegTheme.caption.weight(active ? .semibold : .medium))
                                .lineLimit(1)
                                .frame(maxWidth: 130, alignment: .leading)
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
        .background(palette.surface)
    }

    @ViewBuilder
    private var panelBody: some View {
        if let item = current {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let prompt = item.prompt, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Button {
                                withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.86)) {
                                    showPrompt.toggle()
                                }
                            } label: {
                                HStack {
                                    Label("分配任务", systemImage: "text.quote")
                                        .font(CodegTheme.caption.weight(.semibold))
                                        .foregroundStyle(palette.textSecondary)
                                    Spacer()
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(palette.textTertiary)
                                        .rotationEffect(.degrees(showPrompt ? 180 : 0))
                                }
                            }
                            .buttonStyle(CodegButtonStyle())

                            if showPrompt {
                                Text(prompt)
                                    .font(CodegTheme.secondary)
                                    .foregroundStyle(palette.text)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text(CodegPlainText.cleanSummary(prompt, maxChars: 110))
                                    .font(CodegTheme.secondary)
                                    .foregroundStyle(palette.textSecondary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(12)
                        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(palette.border, lineWidth: 0.5)
                        )
                    }

                    if let id = item.childSessionId, session.supportsNativeChildren {
                        GrokChildPanelLink(session: session, childId: id)
                    } else if let childId = item.childConversationId {
                        if loadingChildId == childId && (childTurns[childId]?.isEmpty ?? true) {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small).tint(palette.accent)
                                Text("正在加载子会话记录…")
                                    .font(CodegTheme.secondary)
                                    .foregroundStyle(palette.textSecondary)
                            }
                            .padding(.top, 20)
                        } else if let turns = childTurns[childId], !turns.isEmpty {
                            ForEach(turns) { turn in
                                TurnView(turn: turn)
                            }
                        } else {
                            Text("子会话暂无更多消息输出")
                                .font(CodegTheme.secondary)
                                .foregroundStyle(palette.textSecondary)
                                .padding(.top, 12)
                        }
                    } else {
                        if !item.thinkingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            ThinkingBlock(text: item.thinkingText, isStreaming: item.isRunning)
                        }

                        if !item.outputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("子代理输出")
                                        .font(CodegTheme.caption.weight(.semibold))
                                        .foregroundStyle(palette.textTertiary)
                                    Spacer()
                                    Button {
                                        UIPasteboard.general.string = item.outputText
                                    } label: {
                                        Label("复制", systemImage: "doc.on.doc")
                                            .font(CodegTheme.micro)
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                    .buttonStyle(CodegButtonStyle())
                                }
                                MarkdownText(item.outputText)
                            }
                        } else if !item.isRunning {
                            Text(item.status == "cancelled" ? "该子代理在完成前已被停止。" : "子代理暂未返回文本输出。")
                                .font(CodegTheme.secondary)
                                .foregroundStyle(palette.textSecondary)
                                .padding(.top, 8)
                        }

                        if item.isRunning {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small).tint(palette.accent)
                                Text("子代理正在执行…")
                                    .font(CodegTheme.caption)
                                    .foregroundStyle(palette.textSecondary)
                            }
                            .padding(.top, 4)
                        }
                    }
                }
                .padding(16)
            }
        }
    }

    private func loadChildIfNeeded() async {
        guard let childId = current?.childConversationId else { return }
        loadingChildId = childId
        let loaded = await session.loadChildConversationTurns(conversationId: childId)
        childTurns[childId] = loaded
        if loadingChildId == childId { loadingChildId = nil }
    }

    @ViewBuilder
    private func statusBadge(for item: SubagentItem) -> some View {
        if item.isRunning {
            ProgressView()
                .controlSize(.small)
                .tint(palette.accent)
                .frame(width: 24, height: 24)
        } else {
            Image(systemName: iconName(item.status))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(dotColor(item))
                .frame(width: 24, height: 24)
                .background(dotColor(item).opacity(0.14), in: Circle())
        }
    }

    private func iconName(_ status: String) -> String {
        switch status.lowercased() {
        case "failed", "error": return "exclamationmark.triangle.fill"
        case "cancelled", "stopped": return "stop.circle.fill"
        default: return "checkmark"
        }
    }

    private func dotColor(_ item: SubagentItem) -> Color {
        if item.isRunning { return palette.accent }
        switch item.status.lowercased() {
        case "failed", "error": return palette.destructive
        case "cancelled", "stopped": return palette.textTertiary
        default: return palette.success
        }
    }

    private func statusText(_ status: String) -> String {
        switch status.lowercased() {
        case "running", "in_progress", "pending": return "运行中"
        case "completed": return "已完成"
        case "failed", "error": return "失败"
        case "cancelled", "stopped": return "已停止"
        default: return status
        }
    }
}
