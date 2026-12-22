import Foundation

enum IslandDebugQuickPreset: String, CaseIterable, Identifiable, Sendable {
    case runningThink
    case runningCommand
    case permission
    case recording
    case completed
    case failed
    case cancelled

    var id: String { rawValue }

    var title: String {
        switch self {
        case .runningThink: return "运行 · 思考"
        case .runningCommand: return "运行 · 命令"
        case .permission: return "授权确认"
        case .recording: return "录音模拟"
        case .completed: return "已完成"
        case .failed: return "执行失败"
        case .cancelled: return "已终止"
        }
    }

    var symbol: String {
        switch self {
        case .runningThink: return "brain.head.profile"
        case .runningCommand: return "terminal.fill"
        case .permission: return "exclamationmark.shield.fill"
        case .recording: return "waveform.circle.fill"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .cancelled: return "stop.circle.fill"
        }
    }
}

struct IslandDebugScenario: Identifiable, Hashable, Sendable {
    struct Step: Hashable, Sendable {
        enum Kind: String, Hashable, Sendable {
            case think
            case command
            case permission
            case reply
            case recording
            case complete
            case failed
            case cancelled
        }

        let kind: Kind
        let phaseLabel: String
        let commandDescription: String?
        let pendingActionTitle: String?
        let summaryChunks: [String]
        let suggestion: String?
        let alertTitle: String?

        var activityState: String {
            switch kind {
            case .think, .command, .reply, .recording:
                return IslandDebugState.running
            case .permission:
                return IslandDebugState.waiting
            case .complete:
                return IslandDebugState.completed
            case .failed:
                return IslandDebugState.failed
            case .cancelled:
                return IslandDebugState.cancelled
            }
        }

        var isRecordingVoice: Bool {
            kind == .recording
        }
    }

    let id: String
    let name: String
    let detail: String
    let sessionTitle: String
    let steps: [Step]

    static let fullFlow = IslandDebugScenario(
        id: "full-flow",
        name: "完整流程模拟",
        detail: "思考 → 命令 → 授权确认 → 流式回复 → 录音模拟 → 完成建议",
        sessionTitle: "[模拟] Codeg 灵动岛样式联调",
        steps: [
            Step(
                kind: .think,
                phaseLabel: "正在思考",
                commandDescription: nil,
                pendingActionTitle: nil,
                summaryChunks: [
                    "正在分析本地模拟任务结构…",
                    "正在分析本地模拟任务结构，核对紧凑与展开区字号与边距…",
                    "已规划 6 个本地模拟阶段，准备进入命令预览阶段"
                ],
                suggestion: nil,
                alertTitle: nil
            ),
            Step(
                kind: .command,
                phaseLabel: "执行命令",
                commandDescription: "检查样式参数与流式淡出边界（模拟）",
                pendingActionTitle: nil,
                summaryChunks: [
                    "正在对比锁屏与灵动岛展开高度…",
                    "校验通过：compact / minimal / expanded 三态齐备"
                ],
                suggestion: nil,
                alertTitle: "进入命令模拟阶段"
            ),
            Step(
                kind: .permission,
                phaseLabel: "等待确认",
                commandDescription: nil,
                pendingActionTitle: "允许应用模拟样式补丁？（点击允许或拒绝测试按钮）",
                summaryChunks: [
                    "等待你在灵动岛或锁屏点击「允许」/「拒绝」"
                ],
                suggestion: nil,
                alertTitle: "需要模拟授权确认"
            ),
            Step(
                kind: .reply,
                phaseLabel: "流式回复",
                commandDescription: nil,
                pendingActionTitle: nil,
                summaryChunks: [
                    "正在流式输出模拟结果：",
                    "正在流式输出模拟结果：步骤进度条与右侧计时器同步刷新，",
                    "正在流式输出模拟结果：步骤进度条与右侧计时器同步刷新，尾部淡出遮罩保持单行整齐展示。"
                ],
                suggestion: nil,
                alertTitle: nil
            ),
            Step(
                kind: .recording,
                phaseLabel: "录音模拟",
                commandDescription: nil,
                pendingActionTitle: nil,
                summaryChunks: [
                    "[纯UI模拟·未开麦克风] 正在模拟语音转写：请把字号调到 13pt…",
                    "[纯UI模拟·未开麦克风] 语音转写完成：确认保留紧凑态计时器与红点标识"
                ],
                suggestion: nil,
                alertTitle: nil
            ),
            Step(
                kind: .complete,
                phaseLabel: "已完成",
                commandDescription: nil,
                pendingActionTitle: nil,
                summaryChunks: [
                    "全部 6 步本地模拟已完成，可点「执行建议」或「重播」再次验证"
                ],
                suggestion: "再次运行流式检查",
                alertTitle: "模拟流程已完成"
            )
        ]
    )

    static let rapidStream = IslandDebugScenario(
        id: "rapid-stream",
        name: "流式分片预览",
        detail: "连续多片高频文本推进，观察 liveactivitiesd 刷新节奏与回读计数",
        sessionTitle: "[模拟] 流式分片刷新压测",
        steps: [
            Step(
                kind: .think,
                phaseLabel: "正在思考",
                commandDescription: nil,
                pendingActionTitle: nil,
                summaryChunks: [
                    "分片 1/4：初始化本地模拟流…",
                    "分片 2/4：检查 ActivityKit 刷新通道…",
                    "分片 3/4：准备连续推送文本分片…",
                    "分片 4/4：切换至流式回复输出"
                ],
                suggestion: nil,
                alertTitle: nil
            ),
            Step(
                kind: .reply,
                phaseLabel: "流式回复",
                commandDescription: "流式预览输出中（模拟）",
                pendingActionTitle: nil,
                summaryChunks: [
                    "Chunk #1: Checking Dynamic Island compact leading & trailing layout...",
                    "Chunk #2: Streaming preview line advancing cleanly with gradient mask...",
                    "Chunk #3: Verifying lock screen card height & button hit target 36pt...",
                    "Chunk #4: Confirming contentUpdates readback counter increments...",
                    "Chunk #5: Checking AppIntent button dispatch without opening app...",
                    "Chunk #6: Finalizing local simulation stream summary."
                ],
                suggestion: nil,
                alertTitle: nil
            ),
            Step(
                kind: .complete,
                phaseLabel: "已完成",
                commandDescription: nil,
                pendingActionTitle: nil,
                summaryChunks: [
                    "流式分片测试完成，请在诊断页核对 contentUpdates 回读与扩展心跳"
                ],
                suggestion: "再来一轮流式压测",
                alertTitle: "流式分片压测完成"
            )
        ]
    )

    static let longTextFade = IslandDebugScenario(
        id: "long-text-fade",
        name: "长文本与淡出边界",
        detail: "中英文混排长路径与长标题，验证单行裁切与右侧渐变淡出效果",
        sessionTitle: "[模拟] 超长标题测试：iPhone 15 Pro Max iOS 17.3 RootHide Dynamic Island Layout",
        steps: [
            Step(
                kind: .command,
                phaseLabel: "执行命令",
                commandDescription: "Applications/CodegIslandDebug.app/PlugIns/CodegIslandDebugWidget.appex/CodegIslandDebugWidget",
                pendingActionTitle: nil,
                summaryChunks: [
                    "这是一段故意构造的超长单行流式文本，用于检查 fadeStart 渐变淡出参数在 11pt 到 15pt 字号下的视觉截断边界是否柔和自然。"
                ],
                suggestion: nil,
                alertTitle: nil
            ),
            Step(
                kind: .permission,
                phaseLabel: "等待确认",
                commandDescription: nil,
                pendingActionTitle: "是否允许执行超长名称的模拟操作：verify-dynamic-island-expanded-bottom-region-layout-constraints？",
                summaryChunks: [
                    "请检查按钮高度、标题省略号以及状态胶囊在窄空间内是否发生挤压换行。"
                ],
                suggestion: nil,
                alertTitle: nil
            ),
            Step(
                kind: .complete,
                phaseLabel: "已完成",
                commandDescription: nil,
                pendingActionTitle: nil,
                summaryChunks: [
                    "边界检查完成：可在「样式与预览」页实时拖动字号、图标与淡出滑块观察真机变化。"
                ],
                suggestion: "测试超长快捷建议文案是否单行正常省略显示",
                alertTitle: nil
            )
        ]
    )

    static let all: [IslandDebugScenario] = [.fullFlow, .rapidStream, .longTextFade]

    func makeState(
        stepIndex: Int,
        chunkIndex: Int,
        revision: Int,
        startedAtMs: Double,
        agent: IslandDebugAgent,
        style: IslandDebugStyle,
        nowMs: Double = Date().timeIntervalSince1970 * 1000.0
    ) -> IslandDebugAttributes.ContentState {
        let safeStepIndex = min(max(stepIndex, 0), max(0, steps.count - 1))
        let step = steps[safeStepIndex]
        let safeChunkIndex = min(max(chunkIndex, 0), max(0, step.summaryChunks.count - 1))
        let summary = step.summaryChunks.isEmpty ? "" : step.summaryChunks[safeChunkIndex]
        return IslandDebugAttributes.ContentState(
            revision: revision,
            stepIndex: safeStepIndex,
            totalSteps: steps.count,
            streamChunk: safeChunkIndex + 1,
            activityState: step.activityState,
            startedAt: startedAtMs,
            updatedAt: nowMs,
            sessionTitle: sessionTitle,
            agent: agent,
            phaseLabel: step.phaseLabel,
            commandDescription: step.commandDescription,
            pendingActionTitle: step.pendingActionTitle,
            summaryText: summary,
            promptSuggestion: step.suggestion,
            isRecordingVoice: step.isRecordingVoice,
            style: style
        )
    }

    static func quickState(
        preset: IslandDebugQuickPreset,
        revision: Int,
        startedAtMs: Double,
        agent: IslandDebugAgent,
        style: IslandDebugStyle,
        nowMs: Double = Date().timeIntervalSince1970 * 1000.0
    ) -> IslandDebugAttributes.ContentState {
        switch preset {
        case .runningThink:
            return IslandDebugAttributes.ContentState(
                revision: revision,
                stepIndex: 0,
                totalSteps: 4,
                streamChunk: 1,
                activityState: IslandDebugState.running,
                startedAt: startedAtMs,
                updatedAt: nowMs,
                sessionTitle: "[模拟] 思考阶段预览",
                agent: agent,
                phaseLabel: "正在思考",
                commandDescription: nil,
                pendingActionTitle: nil,
                summaryText: "正在分析本地模拟步骤与灵动岛紧凑/展开布局…",
                promptSuggestion: nil,
                isRecordingVoice: false,
                style: style
            )
        case .runningCommand:
            return IslandDebugAttributes.ContentState(
                revision: revision,
                stepIndex: 1,
                totalSteps: 4,
                streamChunk: 2,
                activityState: IslandDebugState.running,
                startedAt: startedAtMs,
                updatedAt: nowMs,
                sessionTitle: "[模拟] 命令执行预览",
                agent: agent,
                phaseLabel: "执行命令",
                commandDescription: "构建本地模拟样式快照（无真实命令执行）",
                pendingActionTitle: nil,
                summaryText: "正在刷新步骤进度条与单行流式预览文本…",
                promptSuggestion: nil,
                isRecordingVoice: false,
                style: style
            )
        case .permission:
            return IslandDebugAttributes.ContentState(
                revision: revision,
                stepIndex: 2,
                totalSteps: 4,
                streamChunk: 1,
                activityState: IslandDebugState.waiting,
                startedAt: startedAtMs,
                updatedAt: nowMs,
                sessionTitle: "[模拟] 授权确认弹窗",
                agent: agent,
                phaseLabel: "等待确认",
                commandDescription: nil,
                pendingActionTitle: "允许继续模拟测试步骤？（仅修改本地状态）",
                summaryText: "点击「允许」或「拒绝」验证 AppIntents 回传",
                promptSuggestion: nil,
                isRecordingVoice: false,
                style: style
            )
        case .recording:
            return IslandDebugAttributes.ContentState(
                revision: revision,
                stepIndex: 2,
                totalSteps: 4,
                streamChunk: 3,
                activityState: IslandDebugState.running,
                startedAt: startedAtMs,
                updatedAt: nowMs,
                sessionTitle: "[模拟] 语音输入状态",
                agent: agent,
                phaseLabel: "录音模拟",
                commandDescription: nil,
                pendingActionTitle: nil,
                summaryText: "[纯UI模拟·未启用麦克风] 正在模拟语音转写：检查红点与紧凑态标签",
                promptSuggestion: nil,
                isRecordingVoice: true,
                style: style
            )
        case .completed:
            return IslandDebugAttributes.ContentState(
                revision: revision,
                stepIndex: 3,
                totalSteps: 4,
                streamChunk: 1,
                activityState: IslandDebugState.completed,
                startedAt: startedAtMs,
                updatedAt: nowMs,
                sessionTitle: "[模拟] 任务已完成",
                agent: agent,
                phaseLabel: "已完成",
                commandDescription: nil,
                pendingActionTitle: nil,
                summaryText: "本地模拟已完成，可测试「执行建议」与「重播」按钮",
                promptSuggestion: "重跑本地模拟流程",
                isRecordingVoice: false,
                style: style
            )
        case .failed:
            return IslandDebugAttributes.ContentState(
                revision: revision,
                stepIndex: 2,
                totalSteps: 4,
                streamChunk: 1,
                activityState: IslandDebugState.failed,
                startedAt: startedAtMs,
                updatedAt: nowMs,
                sessionTitle: "[模拟] 异常终止状态",
                agent: agent,
                phaseLabel: "执行失败",
                commandDescription: nil,
                pendingActionTitle: nil,
                summaryText: "模拟错误态展示：验证红色状态胶囊与重试入口",
                promptSuggestion: nil,
                isRecordingVoice: false,
                style: style
            )
        case .cancelled:
            return IslandDebugAttributes.ContentState(
                revision: revision,
                stepIndex: 1,
                totalSteps: 4,
                streamChunk: 1,
                activityState: IslandDebugState.cancelled,
                startedAt: startedAtMs,
                updatedAt: nowMs,
                sessionTitle: "[模拟] 用户手动终止",
                agent: agent,
                phaseLabel: "已取消",
                commandDescription: nil,
                pendingActionTitle: nil,
                summaryText: "已响应终止指令（本地模拟），可点击重播或结束活动",
                promptSuggestion: nil,
                isRecordingVoice: false,
                style: style
            )
        }
    }
}
