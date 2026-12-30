import ActivityKit
import Foundation
import SwiftUI
import UIKit

@MainActor
final class IslandDebugController: ObservableObject {
    static let shared = IslandDebugController()

    @Published var selectedScenario: IslandDebugScenario = .fullFlow
    @Published var selectedAgent: IslandDebugAgent = .agy
    @Published var style: IslandDebugStyle = .standard
    @Published var stepIntervalSeconds: Double = 1.0
    @Published var showComposer = false
    private var playbackLease: UIBackgroundTaskIdentifier = .invalid
    private var updateTask: Task<Void, Never>?

    @Published private(set) var currentState: IslandDebugAttributes.ContentState
    @Published private(set) var isActivityActive: Bool = false
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var statusSummary: String = "未启动（仅应用内预览）"
    @Published private(set) var lastReadback: String = "暂无回读"
    @Published private(set) var lastErrorSummary: String?
    @Published private(set) var lastIntentNotice: String?
    @Published private(set) var diagnostics: IslandDebugDiagnosticSnapshot
    @Published private(set) var logs: [IslandDebugLogEntry] = []

    private var activity: Activity<IslandDebugAttributes>?
    private var playbackTask: Task<Void, Never>?
    private var contentObserverTask: Task<Void, Never>?
    private var stateObserverTask: Task<Void, Never>?
    private var authObserverTask: Task<Void, Never>?
    private var heartbeatCheckTask: Task<Void, Never>?

    private var revision: Int = 1
    private var stepIndex: Int = 0
    private var chunkIndex: Int = 0
    private var startedAtMs: Double = Date().timeIntervalSince1970 * 1000.0
    private var widgetCenterStatus: String = "尚未探测"

    private init() {
        let nowMs = Date().timeIntervalSince1970 * 1000.0
        self.startedAtMs = nowMs
        self.currentState = IslandDebugScenario.fullFlow.makeState(
            stepIndex: 0,
            chunkIndex: 0,
            revision: 1,
            startedAtMs: nowMs,
            agent: .agy,
            style: .standard,
            nowMs: nowMs
        )
        self.diagnostics = IslandDebugDiagnosticsCollector.collect(
            activeActivityId: nil,
            activeActivityState: "none",
            lastErrorSummary: nil,
            widgetCenterStatus: "尚未探测"
        )
        IslandDebugIntentBridge.onAction = { [weak self] action, payload in
            await self?.handleIntent(action, payload: payload)
        }
        reattachExistingIfNeeded()
        startAuthObserver()
        Task { await refreshDiagnostics(probeWidgetCenter: true) }
    }

    func log(_ level: String, _ message: String) {
        logs.insert(IslandDebugLogEntry(level: level, message: message), at: 0)
        if logs.count > 100 {
            logs.removeLast(logs.count - 100)
        }
    }

    func clearLogs() {
        logs.removeAll()
        log("INFO", "已清空事件日志")
    }

    func startLiveActivity() {
        startScenarioPlayback(selectedScenario, recreate: true)
    }

    func submitPreview(_ draft: String) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        stopPlaybackOnly()
        var next = currentState
        next.summaryText = String(text.prefix(120))
        next.commandDescription = nil
        next.pendingActionTitle = nil
        next.isRecordingVoice = false
        next.activityState = IslandDebugState.running
        next.phaseLabel = "输入预览"
        next.streamChunk += 1
        next.updatedAt = Date().timeIntervalSince1970 * 1000
        currentState = next
        if isActivityActive { pushUpdate(next, alert: nil) }
        else { requestOrReplaceActivity(with: next, scenarioId: selectedScenario.id) }
        showComposer = false
    }

    func sceneChanged(_ phase: ScenePhase) {
        log("SCENE", "\(phase) playing=\(isPlaying) frame=\(currentState.frameTag)")
        if phase == .background && isPlaying { acquirePlaybackLease() }
        if phase == .active { releasePlaybackLease() }
    }

    // Finish the current finite demo if iOS grants time after leaving the app.
    private func acquirePlaybackLease() {
        guard playbackLease == .invalid else { return }
        playbackLease = UIApplication.shared.beginBackgroundTask(withName: "Finish Island demo") { [weak self] in
            Task { @MainActor in
                self?.stopPlaybackOnly()
                self?.statusSummary = "后台演示时间已用完，可继续播放"
                self?.log("PLAY", "后台时间到期，已暂停")
            }
        }
        log("PLAY", playbackLease == .invalid ? "系统未授予后台时间" : "申请短时后台播放成功")
    }

    private func releasePlaybackLease() {
        guard playbackLease != .invalid else { return }
        UIApplication.shared.endBackgroundTask(playbackLease)
        playbackLease = .invalid
    }

    func applyQuickPreset(_ preset: IslandDebugQuickPreset) {
        stopPlaybackOnly()
        lastErrorSummary = nil
        if !isActivityActive {
            startedAtMs = Date().timeIntervalSince1970 * 1000.0
        }
        revision += 1
        let state = IslandDebugScenario.quickState(
            preset: preset,
            revision: revision,
            startedAtMs: startedAtMs,
            agent: selectedAgent,
            style: style
        )
        currentState = state
        if let active = activity, active.activityState == .active || active.activityState == .stale {
            log("STEP", "切换快速状态：\(preset.title) (\(state.frameTag))")
            pushUpdate(state, alert: nil)
        } else {
            log("START", "以快速状态启动灵动岛：\(preset.title)")
            requestOrReplaceActivity(with: state, scenarioId: "quick-\(preset.rawValue)")
        }
    }

    func startScenarioPlayback(_ scenario: IslandDebugScenario? = nil, recreate: Bool = false) {
        if let scenario {
            selectedScenario = scenario
        }
        stopPlaybackOnly()
        lastErrorSummary = nil
        startedAtMs = Date().timeIntervalSince1970 * 1000.0
        revision += 1
        stepIndex = 0
        chunkIndex = 0

        let first = selectedScenario.makeState(
            stepIndex: 0,
            chunkIndex: 0,
            revision: revision,
            startedAtMs: startedAtMs,
            agent: selectedAgent,
            style: style
        )
        currentState = first

        if recreate || activity == nil || activity?.activityState != .active {
            guard requestOrReplaceActivity(with: first, scenarioId: selectedScenario.id) else {
                return
            }
        } else {
            pushUpdate(first, alert: nil)
        }

        isPlaying = true
        statusSummary = "自动流式播放：\(selectedScenario.name)"
        log("PLAY", "开始流式播放「\(selectedScenario.name)」，间隔 \(String(format: "%.1f", stepIntervalSeconds))s")
        runPlaybackLoop(skipCurrentFrame: true)
    }

    func togglePlayback() {
        if isPlaying {
            stopPlaybackOnly()
            statusSummary = "已暂停流式播放（当前 \(currentState.frameTag)）"
            log("PLAY", "已暂停自动播放")
        } else {
            if !isActivityActive {
                startScenarioPlayback(selectedScenario)
            } else {
                isPlaying = true
                statusSummary = "继续流式播放：\(selectedScenario.name)"
                log("PLAY", "继续自动播放")
                runPlaybackLoop(skipCurrentFrame: false)
            }
        }
    }

    func advanceSingleStep() {
        stopPlaybackOnly()
        let steps = selectedScenario.steps
        guard !steps.isEmpty else { return }

        let currentStep = steps[min(stepIndex, steps.count - 1)]
        if chunkIndex + 1 < currentStep.summaryChunks.count {
            chunkIndex += 1
        } else if stepIndex + 1 < steps.count {
            stepIndex += 1
            chunkIndex = 0
        } else {
            stepIndex = 0
            chunkIndex = 0
            revision += 1
            startedAtMs = Date().timeIntervalSince1970 * 1000.0
        }

        let nextStep = steps[stepIndex]
        let state = selectedScenario.makeState(
            stepIndex: stepIndex,
            chunkIndex: chunkIndex,
            revision: revision,
            startedAtMs: startedAtMs,
            agent: selectedAgent,
            style: style
        )
        currentState = state
        if isActivityActive {
            let alert = makeAlert(title: nextStep.alertTitle, body: state.summaryText)
            log("STEP", "单步推进至 \(state.frameTag) [\(state.compactPhase)]")
            pushUpdate(state, alert: alert)
        } else {
            statusSummary = "本地预览 \(state.frameTag)（未启动系统灵动岛）"
            log("PREVIEW", "本地预览单步推进：\(state.frameTag)")
        }
    }

    func triggerAlertPing() {
        guard isActivityActive else {
            log("WARN", "触发提示失败：请先启动系统灵动岛")
            return
        }
        var updated = currentState
        updated.updatedAt = Date().timeIntervalSince1970 * 1000.0
        updated.streamChunk += 1
        currentState = updated
        let alert = AlertConfiguration(
            title: "Codeg Island Debug（模拟）",
            body: LocalizedStringResource(stringLiteral: "测试系统提示弹出：\(updated.frameTag)"),
            sound: .default
        )
        log("ALERT", "发送系统 AlertConfiguration 刷新：\(updated.frameTag)")
        pushUpdate(updated, alert: alert)
    }

    func applyStyleChange(_ newStyle: IslandDebugStyle) {
        style = newStyle
        var updated = currentState
        updated.style = newStyle
        updated.updatedAt = Date().timeIntervalSince1970 * 1000.0
        currentState = updated
        if isActivityActive {
            pushUpdate(updated, alert: nil)
        }
    }

    func applyAgentChange(_ agent: IslandDebugAgent) {
        selectedAgent = agent
        var updated = currentState
        updated.agent = agent
        updated.updatedAt = Date().timeIntervalSince1970 * 1000.0
        currentState = updated
        if isActivityActive {
            log("STYLE", "切换模拟智能体：\(agent.displayName)")
            pushUpdate(updated, alert: nil)
        }
    }

    func endCurrentActivity() {
        stopPlaybackOnly()
        heartbeatCheckTask?.cancel()
        heartbeatCheckTask = nil
        contentObserverTask?.cancel()
        contentObserverTask = nil
        stateObserverTask?.cancel()
        stateObserverTask = nil

        guard let active = activity else {
            isActivityActive = false
            statusSummary = "当前无活跃灵动岛"
            return
        }
        let id = active.id
        activity = nil
        isActivityActive = false
        statusSummary = "已结束灵动岛"
        log("END", "结束实时活动 id=\(id)")
        Task {
            await active.end(nil, dismissalPolicy: .immediate)
            await refreshDiagnostics(probeWidgetCenter: false)
        }
    }

    func endAllActivities() {
        stopPlaybackOnly()
        heartbeatCheckTask?.cancel()
        contentObserverTask?.cancel()
        stateObserverTask?.cancel()
        activity = nil
        isActivityActive = false

        let all = Activity<IslandDebugAttributes>.activities
        log("END", "清理全部残留实时活动，共 \(all.count) 个")
        statusSummary = "已清理 \(all.count) 个残留活动"
        Task {
            for item in all {
                await item.end(nil, dismissalPolicy: .immediate)
            }
            await refreshDiagnostics(probeWidgetCenter: false)
        }
    }

    func handleIntent(_ action: IslandDebugIntentAction, payload: String) async {
        lastIntentNotice = "收到灵动岛按钮：\(action.label)"
        log("INTENT", "收到 AppIntent 动作=\(action.rawValue) payload=\(payload)")

        switch action {
        case .allow:
            var next = currentState
            next.activityState = IslandDebugState.running
            next.phaseLabel = "已授权继续"
            next.pendingActionTitle = nil
            next.commandDescription = "已收到「允许」（本地模拟）"
            next.summaryText = "模拟授权已通过，继续流式输出验证…"
            next.streamChunk += 1
            next.updatedAt = Date().timeIntervalSince1970 * 1000.0
            currentState = next
            statusSummary = "已响应灵动岛「允许」"
            pushUpdate(next, alert: nil)

        case .deny:
            stopPlaybackOnly()
            var next = currentState
            next.activityState = IslandDebugState.cancelled
            next.phaseLabel = "已拒绝"
            next.pendingActionTitle = nil
            next.summaryText = "已收到「拒绝」（本地模拟），模拟任务已停止"
            next.streamChunk += 1
            next.updatedAt = Date().timeIntervalSince1970 * 1000.0
            currentState = next
            statusSummary = "已响应灵动岛「拒绝」"
            pushUpdate(next, alert: nil)

        case .nextStep:
            advanceSingleStep()

        case .cancel:
            applyQuickPreset(.cancelled)

        case .toggleVoice:
            stopPlaybackOnly()
            var next = currentState
            next.toggleRecordingSimulation()
            currentState = next
            statusSummary = next.isRecordingVoice ? "已开启录音模拟" : "已停止录音模拟"
            pushUpdate(next, alert: nil)

        case .applySuggestion:
            startScenarioPlayback(selectedScenario)

        case .replay:
            startScenarioPlayback(selectedScenario)

        case .end:
            endCurrentActivity()
        }
        await updateTask?.value
        await refreshDiagnostics(probeWidgetCenter: false)
    }

    func handleOpenURL(_ url: URL) {
        guard let target = IslandDebugLink.parse(url) else {
            log("URL", "收到未识别链接：\(url.absoluteString)")
            return
        }
        lastIntentNotice = "通过灵动岛链接打开：action=\(target.action)"
        log("URL", "onOpenURL action=\(target.action) scenario=\(target.scenarioId ?? "nil")")
        if target.action == "voice" {
            lastIntentNotice = "检测到旧版录音链接。请结束旧活动，重建后确认岛面显示 D223。"
            log("LEGACY", "收到 action=voice；D223 麦克风应回传 toggle_voice。")
            return
        }
        if target.action == "compose" {
            stopPlaybackOnly()
            showComposer = true
        }
        Task { await refreshDiagnostics(probeWidgetCenter: false) }
    }

    func refreshDiagnostics(probeWidgetCenter: Bool = true) async {
        if probeWidgetCenter {
            widgetCenterStatus = await IslandDebugDiagnosticsCollector.probeWidgetCenter()
        }
        let stateText: String = {
            guard let active = activity else { return "none" }
            switch active.activityState {
            case .active: return "active"
            case .ended: return "ended"
            case .dismissed: return "dismissed"
            case .stale: return "stale"
            @unknown default: return "unknown"
            }
        }()
        diagnostics = IslandDebugDiagnosticsCollector.collect(
            activeActivityId: activity?.id,
            activeActivityState: stateText,
            lastErrorSummary: lastErrorSummary,
            widgetCenterStatus: widgetCenterStatus
        )
    }

    func copyDiagnosticReport() -> String {
        let report = IslandDebugDiagnosticsCollector.formatReport(snapshot: diagnostics, logs: logs)
        UIPasteboard.general.string = report
        log("INFO", "已复制诊断报告到剪贴板（\(report.count) 字符）")
        return report
    }

    func resetHeartbeat() {
        IslandDebugHeartbeat.reset()
        log("INFO", "已重置扩展心跳计数")
        Task { await refreshDiagnostics(probeWidgetCenter: false) }
    }

    // MARK: - Private helpers

    @discardableResult
    private func requestOrReplaceActivity(
        with state: IslandDebugAttributes.ContentState,
        scenarioId: String
    ) -> Bool {
        let auth = ActivityAuthorizationInfo()
        guard auth.areActivitiesEnabled else {
            let msg = "ActivityAuthorizationInfo.areActivitiesEnabled == false（系统未允许此 App 的实时活动）"
            lastErrorSummary = msg
            statusSummary = "启动失败：系统未允许实时活动"
            log("ERROR", msg)
            Task { await refreshDiagnostics(probeWidgetCenter: true) }
            return false
        }

        // End any previous activities from this debug app first so we stay well below system limits.
        let existing = Activity<IslandDebugAttributes>.activities
        if !existing.isEmpty {
            log("INFO", "先清理 \(existing.count) 个旧的调试实时活动")
            Task {
                for old in existing {
                    await old.end(nil, dismissalPolicy: .immediate)
                }
            }
        }

        let attributes = IslandDebugAttributes(
            debugSessionId: "sim-\(UUID().uuidString.prefix(8))",
            scenarioId: scenarioId
        )
        let content = ActivityContent(state: state, staleDate: nil, relevanceScore: 1.0)
        do {
            let created = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            activity = created
            isActivityActive = true
            lastErrorSummary = nil
            statusSummary = "已启动原生灵动岛（\(state.frameTag)）"
            log("OK", "Activity.request 成功 id=\(created.id) frame=\(state.frameTag)")
            observeActivity(created)
            scheduleHeartbeatVerification(activityId: created.id)
            Task { await refreshDiagnostics(probeWidgetCenter: false) }
            return true
        } catch {
            let desc = IslandDebugDiagnosticsCollector.describeError(error)
            lastErrorSummary = desc
            isActivityActive = false
            statusSummary = "Activity.request 失败，请查看诊断"
            log("ERROR", "Activity.request 抛错：\(desc)")
            Task { await refreshDiagnostics(probeWidgetCenter: true) }
            return false
        }
    }

    private func pushUpdate(
        _ state: IslandDebugAttributes.ContentState,
        alert: AlertConfiguration?
    ) {
        guard let active = activity else { return }
        let content = ActivityContent(state: state, staleDate: nil, relevanceScore: 1.0)
        let previous = updateTask
        previous?.cancel()
        updateTask = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled, let self, self.activity?.id == active.id else { return }
            self.log("SEND", "提交 frame=\(state.frameTag) alert=\(alert != nil)")
            await active.update(content, alertConfiguration: alert)
            guard self.activity?.id == active.id else { return }
            self.log("UPDATE", "系统更新已返回 frame=\(state.frameTag)，以 READBACK 确认数据；显示时机由系统决定")
        }
    }

    private func runPlaybackLoop(skipCurrentFrame: Bool) {
        playbackTask?.cancel()
        if UIApplication.shared.applicationState == .background { acquirePlaybackLease() }
        let scenario = selectedScenario
        let version = revision

        playbackTask = Task { [weak self] in
            guard let self else { return }
            var firstIteration = true
            while !Task.isCancelled && self.revision == version {
                let steps = scenario.steps
                guard self.stepIndex < steps.count else { break }
                let step = steps[self.stepIndex]

                if !(skipCurrentFrame && firstIteration) {
                    let state = scenario.makeState(
                        stepIndex: self.stepIndex,
                        chunkIndex: self.chunkIndex,
                        revision: version,
                        startedAtMs: self.startedAtMs,
                        agent: self.selectedAgent,
                        style: self.style
                    )
                    self.currentState = state
                    self.statusSummary = "播放中 \(state.frameTag) · \(state.compactPhase)"
                    let shouldAlert = (self.chunkIndex == 0 && step.alertTitle != nil)
                    let alert = shouldAlert ? self.makeAlert(title: step.alertTitle, body: state.summaryText) : nil
                    self.pushUpdate(state, alert: alert)
                }
                firstIteration = false

                // Pause automatically on permission step? Keep moving only after a longer pause so user can tap Allow/Deny.
                let delaySeconds = step.kind == .permission
                    ? max(self.stepIntervalSeconds * 2.5, 6.0)
                    : self.stepIntervalSeconds
                try? await Task.sleep(for: .seconds(delaySeconds))
                guard !Task.isCancelled && self.revision == version else { return }

                if self.chunkIndex + 1 < step.summaryChunks.count {
                    self.chunkIndex += 1
                } else if self.stepIndex + 1 < steps.count {
                    self.stepIndex += 1
                    self.chunkIndex = 0
                } else {
                    break
                }
            }
            guard !Task.isCancelled else { return }
            self.releasePlaybackLease()
            self.isPlaying = false
            self.statusSummary = "本轮流式播放完成（活动保持可见）"
            self.log("PLAY", "本轮流式播放结束")
        }
    }

    private func stopPlaybackOnly() {
        playbackTask?.cancel()
        playbackTask = nil
        releasePlaybackLease()
        isPlaying = false
    }

    private func observeActivity(_ active: Activity<IslandDebugAttributes>) {
        contentObserverTask?.cancel()
        stateObserverTask?.cancel()

        contentObserverTask = Task { [weak self] in
            for await content in active.contentUpdates {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.activity?.id == active.id else { return }
                    self.lastReadback = "\(content.state.frameTag) · \(content.state.compactPhase) @ \(content.state.updatedClockString)"
                    self.log("READBACK", "contentUpdates \(self.lastReadback)")
                }
            }
        }

        stateObserverTask = Task { [weak self] in
            for await newState in active.activityStateUpdates {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.activity?.id == active.id else { return }
                    self.log("STATE", "activityStateUpdates -> \(String(describing: newState))")
                    if newState == .ended || newState == .dismissed {
                        self.stopPlaybackOnly()
                        self.isActivityActive = false
                        self.activity = nil
                        self.statusSummary = "系统已结束或移除了该实时活动（\(String(describing: newState))）"
                    }
                    Task { await self.refreshDiagnostics(probeWidgetCenter: false) }
                }
            }
        }
    }

    private func scheduleHeartbeatVerification(activityId: String) {
        heartbeatCheckTask?.cancel()
        heartbeatCheckTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, self.activity?.id == activityId else { return }
            await self.refreshDiagnostics(probeWidgetCenter: false)
            if self.diagnostics.heartbeat.renderCount == 0 {
                self.log("INFO", "未采集到心跳，请以实际岛面显示为准")
            } else {
                self.log("OK", "已收到扩展渲染心跳：surface=\(self.diagnostics.heartbeat.lastRenderSurface ?? "?") count=\(self.diagnostics.heartbeat.renderCount)")
            }
        }
    }

    private func reattachExistingIfNeeded() {
        guard let existing = Activity<IslandDebugAttributes>.activities.first(where: {
            $0.activityState == .active || $0.activityState == .stale
        }) else {
            return
        }
        activity = existing
        isActivityActive = true
        currentState = existing.content.state
        statusSummary = "已重新接管已有调试灵动岛（\(currentState.frameTag)）"
        log("INFO", "接管现有活跃实时活动 id=\(existing.id)")
        observeActivity(existing)
    }

    private func startAuthObserver() {
        authObserverTask?.cancel()
        authObserverTask = Task { [weak self] in
            for await enabled in ActivityAuthorizationInfo().activityEnablementUpdates {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.log("AUTH", "系统实时活动开关变更：areActivitiesEnabled=\(enabled)")
                    Task { await self.refreshDiagnostics(probeWidgetCenter: false) }
                }
            }
        }
    }

    private func makeAlert(title: String?, body: String) -> AlertConfiguration? {
        guard let title, !title.isEmpty else { return nil }
        return AlertConfiguration(
            title: LocalizedStringResource(stringLiteral: title),
            body: LocalizedStringResource(stringLiteral: body),
            sound: .default
        )
    }
}
