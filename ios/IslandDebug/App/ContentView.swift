import SwiftUI

struct ContentView: View {
    @ObservedObject var controller: IslandDebugController
    @State private var selectedTab: DebugTab = .controls
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft = ""
    @FocusState private var editing: Bool
    @State private var copiedBanner: Bool = false

    enum DebugTab: String, CaseIterable, Identifiable {
        case controls = "模拟控制"
        case style = "样式预览"
        case diagnostics = "诊断日志"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                safetyBanner
                Picker("调试分页", selection: $selectedTab) {
                    ForEach(DebugTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                ScrollView {
                    VStack(spacing: 14) {
                        liveStatusHeader
                        switch selectedTab {
                        case .controls:
                            controlsSection
                        case .style:
                            styleSection
                        case .diagnostics:
                            diagnosticsSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 28)
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Codeg Island Debug")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onChange(of: scenePhase) { _, phase in controller.sceneChanged(phase) }
        .sheet(isPresented: $controller.showComposer) {
            NavigationStack {
                Form {
                    TextField("输入要在岛上预览的内容", text: $draft, axis: .vertical)
                        .lineLimit(2...5).focused($editing)
                    Text("仅本地模拟，最多显示 120 字。内容也可能显示在锁屏上。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .navigationTitle("灵动岛输入预览")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { controller.showComposer = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("更新预览") { controller.submitPreview(draft); draft = "" }
                            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .onAppear { editing = true }
        }
    }

    private var safetyBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.shield.fill")
                .foregroundStyle(.blue)
            Text("独立本地模拟调试版 · 公开 API · 无网络/无凭据/无后台常驻")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color.blue.opacity(0.08))
    }

    private var liveStatusHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(controller.isActivityActive ? Color.green : Color.orange)
                    .frame(width: 9, height: 9)
                Text(controller.isActivityActive ? "原生灵动岛已激活" : "原生灵动岛未启动")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(controller.currentState.frameTag)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }

            Text(controller.statusSummary)
                .font(.caption)
                .foregroundStyle(.secondary)

            if let notice = controller.lastIntentNotice {
                Label(notice, systemImage: "hand.tap.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.blue)
            }

            if let err = controller.lastErrorSummary {
                VStack(alignment: .leading, spacing: 4) {
                    Label("实时活动错误", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            }

            HStack(spacing: 10) {
                Button {
                    controller.startLiveActivity()
                } label: {
                    Label(controller.isActivityActive ? "重建并播放" : "启动并播放", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button(role: .destructive) {
                    controller.endCurrentActivity()
                } label: {
                    Label("结束", systemImage: "stop.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .disabled(!controller.isActivityActive)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Tab 1: Controls

    private var controlsSection: some View {
        VStack(spacing: 14) {
            // Quick state presets
            VStack(alignment: .leading, spacing: 10) {
                Text("一键状态模拟（原生灵动岛 + 锁屏）")
                    .font(.subheadline.weight(.semibold))

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(IslandDebugQuickPreset.allCases) { preset in
                        Button {
                            controller.applyQuickPreset(preset)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: preset.symbol)
                                    .font(.caption)
                                Text(preset.title)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .frame(maxWidth: .infinity)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            // Streaming step playback
            VStack(alignment: .leading, spacing: 10) {
                Text("步骤流式预览脚本")
                    .font(.subheadline.weight(.semibold))

                ForEach(IslandDebugScenario.all) { scenario in
                    Button {
                        controller.selectedScenario = scenario
                        controller.startScenarioPlayback(scenario)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: controller.selectedScenario.id == scenario.id ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(controller.selectedScenario.id == scenario.id ? .blue : .secondary)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(scenario.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(scenario.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(10)
                        .background(
                            (controller.selectedScenario.id == scenario.id ? Color.blue.opacity(0.10) : Color(uiColor: .tertiarySystemGroupedBackground)),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 8) {
                    Text("步进间隔")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("间隔", selection: $controller.stepIntervalSeconds) {
                        Text("0.5s").tag(0.5)
                        Text("1s").tag(1.0)
                        Text("2s").tag(2.0)
                        Text("4s").tag(4.0)
                        Text("6s").tag(6.0)
                    }
                    .pickerStyle(.segmented)
                }

                HStack(spacing: 8) {
                    Button {
                        controller.togglePlayback()
                    } label: {
                        Label(controller.isPlaying ? "暂停播放" : "自动流式播放", systemImage: controller.isPlaying ? "pause.fill" : "waveform")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        controller.advanceSingleStep()
                    } label: {
                        Label("单步推进", systemImage: "forward.frame.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                }

                HStack(spacing: 8) {
                    Button {
                        controller.triggerAlertPing()
                    } label: {
                        Label("测试 Alert 弹出", systemImage: "bell.badge.fill")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!controller.isActivityActive)

                    Button(role: .destructive) {
                        controller.endAllActivities()
                    } label: {
                        Label("清理全部活动", systemImage: "trash")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            // Quick readback bar
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("contentUpdates 回读")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(controller.lastReadback)
                        .font(.caption.monospaced())
                }
                HStack {
                    Text("扩展渲染心跳")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    let hb = controller.diagnostics.heartbeat
                    Text(hb.renderCount > 0 ? "已渲染 \(hb.renderCount) 次 (\(hb.lastRenderSurface ?? "?"))" : "尚未收到（回桌面/锁屏后刷新）")
                        .font(.caption.monospaced())
                        .foregroundStyle(hb.renderCount > 0 ? .green : .orange)
                }
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    // MARK: - Tab 2: Style & Local Preview

    private var styleSection: some View {
        VStack(spacing: 14) {
            IslandPreviewCard(state: controller.currentState) { action in
                Task { await controller.handleIntent(action, payload: "") }
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("实时样式调参（即时推送到灵动岛）")
                    .font(.subheadline.weight(.semibold))

                HStack(spacing: 8) {
                    Button("默认") { controller.applyStyleChange(.standard) }.buttonStyle(.bordered)
                    Button("紧凑") { controller.applyStyleChange(.compact) }.buttonStyle(.bordered)
                    Button("醒目") { controller.applyStyleChange(.bold) }.buttonStyle(.bordered)
                }
                .font(.caption)

                VStack(alignment: .leading, spacing: 4) {
                    Text("模拟智能体徽标")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(IslandDebugAgent.allCases) { agent in
                                Button {
                                    controller.applyAgentChange(agent)
                                } label: {
                                    HStack(spacing: 5) {
                                        IslandDebugAgentMark(agent: agent, isRecordingVoice: false, isWaiting: false, size: 16)
                                        Text(agent.displayName)
                                            .font(.caption.weight(.semibold))
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        controller.selectedAgent == agent ? Color.blue.opacity(0.20) : Color(uiColor: .tertiarySystemGroupedBackground),
                                        in: Capsule()
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                sliderRow(
                    title: "正文字号",
                    valueText: "\(Int(controller.style.fontSize)) pt",
                    value: Binding(
                        get: { controller.style.fontSize },
                        set: { var s = controller.style; s.fontSize = $0; controller.applyStyleChange(s) }
                    ),
                    range: 10...16,
                    step: 1
                )

                sliderRow(
                    title: "图标尺寸",
                    valueText: "\(Int(controller.style.iconSize)) pt",
                    value: Binding(
                        get: { controller.style.iconSize },
                        set: { var s = controller.style; s.iconSize = $0; controller.applyStyleChange(s) }
                    ),
                    range: 14...24,
                    step: 1
                )

                sliderRow(
                    title: "尾部淡出起点",
                    valueText: String(format: "%.2f", controller.style.fadeStart),
                    value: Binding(
                        get: { controller.style.fadeStart },
                        set: { var s = controller.style; s.fadeStart = $0; controller.applyStyleChange(s) }
                    ),
                    range: 0.25...1.0,
                    step: 0.05
                )

                Toggle(isOn: Binding(
                    get: { controller.style.showDebugStrip },
                    set: { var s = controller.style; s.showDebugStrip = $0; controller.applyStyleChange(s) }
                )) {
                    Text("锁屏显示调试元数据条（frame / 状态 / 时间）")
                        .font(.caption)
                }
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    // MARK: - Tab 3: Diagnostics & Logs

    private var diagnosticsSection: some View {
        let d = controller.diagnostics
        return VStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("环境与展示失败诊断")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("刷新诊断") {
                        Task { await controller.refreshDiagnostics(probeWidgetCenter: true) }
                    }
                    .font(.caption.weight(.semibold))
                }

                diagRow("设备 / 系统", "\(d.deviceModel) · \(d.osVersion)", ok: true)
                diagRow("安装路径类型", d.installLocationKind, ok: true)
                diagRow("Bundle ID", "\(d.bundleId) (\(d.appVersion)/\(d.buildNumber))", ok: true)
                diagRow("Info.plist 声明", "LA=\(d.supportsLiveActivitiesPlist) Frequent=\(d.supportsFrequentUpdatesPlist)", ok: d.supportsLiveActivitiesPlist)
                diagRow("系统实时活动权限", "enabled=\(d.areActivitiesEnabled) freqPush=\(d.frequentPushesEnabled)", ok: d.areActivitiesEnabled)
                diagRow("活跃活动数 / 状态", "\(d.activeActivityCount) · \(d.activeActivityState)", ok: d.activeActivityCount > 0)
                diagRow(
                    "内嵌 Widget 扩展",
                    d.widgetExtensionFound
                        ? "\(d.widgetBundleId ?? "?") (build \(d.widgetBuildVersion ?? "?"), exec=\(d.widgetExecutableExists))"
                        : "未找到 .appex",
                    ok: d.widgetExtensionFound && d.widgetExecutableExists && d.widgetVersionMatchesHost
                )
                diagRow("独立 App Group", d.appGroupAvailable ? "可用 (\(IslandDebugConstants.appGroupId))" : "容器不可用", ok: d.appGroupAvailable)
                diagRow(
                    "扩展渲染心跳",
                    d.heartbeat.renderCount > 0
                        ? "count=\(d.heartbeat.renderCount) \(d.heartbeat.lastRenderSurface ?? "") \(d.heartbeat.lastRenderFrameTag ?? "")"
                        : "0 次（尚未检测到 .appex 渲染）",
                    ok: d.heartbeat.renderCount > 0
                )
                diagRow("WidgetCenter 探测", d.widgetCenterStatus, ok: d.widgetCenterStatus.hasPrefix("正常"))

                Divider()

                Text("Bundle 路径")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(d.bundlePath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)

                Divider()

                Text("诊断结论与排查建议")
                    .font(.caption.weight(.semibold))
                ForEach(Array(d.hints.enumerated()), id: \.offset) { idx, hint in
                    Text("\(idx + 1). \(hint)")
                        .font(.caption)
                        .foregroundStyle(.primary)
                }

                HStack(spacing: 10) {
                    Button {
                        _ = controller.copyDiagnosticReport()
                        copiedBanner = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            copiedBanner = false
                        }
                    } label: {
                        Label(copiedBanner ? "已复制诊断报告" : "复制完整诊断报告", systemImage: "doc.on.doc")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    Button("重置心跳") {
                        controller.resetHeartbeat()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                }
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            // Event logs
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("实时事件日志（\(controller.logs.count)）")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("清空") { controller.clearLogs() }
                        .font(.caption)
                }

                if controller.logs.isEmpty {
                    Text("暂无日志")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(controller.logs.prefix(40)) { entry in
                            HStack(alignment: .top, spacing: 6) {
                                Text(entry.formattedTime)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                Text(entry.level)
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(logColor(entry.level))
                                    .frame(width: 54, alignment: .leading)
                                Text(entry.message)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(valueText).font(.caption.monospaced())
            }
            Slider(value: value, in: range, step: step)
        }
    }

    private func diagRow(_ key: String, _ value: String, ok: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(ok ? .green : .orange)
                .padding(.top, 2)
            Text(key)
                .font(.caption.weight(.medium))
                .frame(width: 110, alignment: .leading)
            Text(value)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }

    private func logColor(_ level: String) -> Color {
        switch level {
        case "ERROR": return .red
        case "WARN": return .orange
        case "OK": return .green
        case "INTENT", "URL": return .blue
        default: return .secondary
        }
    }
}
