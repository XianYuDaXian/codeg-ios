import SafariServices
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    var onOpenServerSwitcher: () -> Void
    @State private var webSettingsTarget: SafariTarget?

    var body: some View {
        NavigationStack {
            List {
                // 1. Current Server
                Section("当前服务器") {
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            onOpenServerSwitcher()
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Circle()
                                .fill(CodegTheme.phaseColor(model.phase))
                                .frame(width: 9, height: 9)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.activeServer?.name ?? "未连接服务器")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(palette.text)
                                Text(serverMeta)
                                    .font(CodegTheme.caption)
                                    .foregroundStyle(palette.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text("切换")
                                .font(CodegTheme.caption.weight(.semibold))
                                .foregroundStyle(palette.accent)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listRowBackground(palette.groupedCard)

                // 2. Codeg Server Settings
                Section("Codeg 服务端设置") {
                    NavigationLink {
                        ServerAgentsSettingsPage()
                    } label: {
                        settingsRow(icon: "sparkles", title: "智能体管理", detail: "\(model.agents.filter(\.available).count) 个可用")
                    }

                    NavigationLink {
                        ServerProvidersSettingsPage()
                    } label: {
                        settingsRow(icon: "cpu", title: "模型供应商", detail: "查看配置")
                    }

                    NavigationLink {
                        ServerMcpSettingsPage()
                    } label: {
                        settingsRow(icon: "wrench.and.screwdriver", title: "MCP 服务与工具组", detail: "工具开关")
                    }

                    NavigationLink {
                        ServerPushSettingsPage()
                    } label: {
                        settingsRow(icon: "bell.badge", title: "通知推送 (Bark)", detail: "服务端持久化")
                    }

                    NavigationLink {
                        ServerOpsAndLogsPage()
                    } label: {
                        settingsRow(icon: "terminal", title: "服务端日志与运维", detail: model.serverVersion.map { "v\($0)" } ?? "日志")
                    }

                    if let base = model.activeServer?.baseURL, let url = URL(string: base) {
                        Button {
                            webSettingsTarget = SafariTarget(url: url)
                        } label: {
                            settingsRow(icon: "safari", title: "打开完整 Web 设置面板", detail: "Safari")
                        }
                    }
                }
                .listRowBackground(palette.groupedCard)
                .disabled(model.apiClient == nil)

                // 3. Local iOS Client Settings
                Section("本机 iOS 客户端") {
                    NavigationLink {
                        DiagnosticsView()
                    } label: {
                        settingsRow(
                            icon: "waveform.path.ecg",
                            title: "调试日志",
                            detail: model.liveActivityEnabled ? "灵动岛实验室" : "本机日志"
                        )
                    }
                    Toggle(isOn: $model.liveActivityEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("灵动岛 / 实时活动")
                                .font(.system(size: 15))
                                .foregroundStyle(palette.text)
                            Text("开启后，后台进度和提醒只显示在灵动岛与锁屏实时活动中。关闭后改用系统通知。")
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                    .tint(palette.accent)
                    Toggle(isOn: $model.bgKeepAliveEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("任务期后台按需保活")
                                .font(.system(size: 15))
                                .foregroundStyle(palette.text)
                            Text("回合进行时申请系统后台执行时间（约 30 秒），不占用音频焦点，结束后自动释放。")
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                    .tint(palette.accent)
                    Toggle(isOn: $model.bgAudioKeepAliveEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("后台静音音频延长保活")
                                .font(.system(size: 15))
                                .foregroundStyle(palette.text)
                            Text("仅在切到后台且任务进行中时启用混音保活，以持续更新灵动岛；回到前台或任务结束后立即释放音频会话。")
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                    .tint(palette.accent)
                    .disabled(!model.bgKeepAliveEnabled)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("外观主题")
                            .font(.system(size: 15))
                            .foregroundStyle(palette.text)

                        HStack(spacing: 10) {
                            ForEach(CodegAppearance.allCases) { item in
                                themeSwatch(item)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
                .listRowBackground(palette.groupedCard)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(palette.groupedBackground.ignoresSafeArea())
            .navigationTitle("设置中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .foregroundStyle(palette.textSecondary)
                }
            }
            .sheet(item: $webSettingsTarget) { target in
                SafariSheetView(url: target.url)
                    .ignoresSafeArea()
            }
        }
    }

    private func settingsRow(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.accent)
                .frame(width: 28, height: 28)
                .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(title)
                .font(.system(size: 15))
                .foregroundStyle(palette.text)
            Spacer()
            Text(detail)
                .font(CodegTheme.caption)
                .foregroundStyle(palette.textSecondary)
        }
    }

    private func themeSwatch(_ item: CodegAppearance) -> some View {
        let selected = model.appearance == item
        let preview = item.palette
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                model.appearance = item
            }
        } label: {
            VStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(preview.userBubble)
                        .frame(width: 44, height: 7)
                    HStack {
                        Spacer()
                        RoundedRectangle(cornerRadius: 4)
                            .fill(preview.accent)
                            .frame(width: 28, height: 8)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(preview.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(preview.borderStrong, lineWidth: 0.6)
                )

                Text(item.title)
                    .font(CodegTheme.caption.weight(selected ? .semibold : .medium))
                    .foregroundStyle(selected ? palette.accent : palette.text)
            }
            .padding(8)
            .background(selected ? palette.accentSoft : palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(selected ? palette.accent : palette.border, lineWidth: selected ? 1.5 : 0.5)
            )
        }
        .buttonStyle(CodegButtonStyle())
    }

    private var serverMeta: String {
        guard let server = model.activeServer else { return "点击添加服务器" }
        var parts = [server.baseURL]
        if let ms = model.serverLatencyMs { parts.append("\(ms) ms") }
        if let v = model.serverVersion { parts.append("v\(v)") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Server Subpages

private struct ServerAgentsSettingsPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette

    var body: some View {
        List {
            Section("已检测到的智能体") {
                ForEach(model.agents) { agent in
                    HStack(spacing: 12) {
                        DesktopAgentIcon(agent: agent.agentType, size: 21).foregroundStyle(palette.text)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(agent.name.isEmpty ? agent.agentType : agent.name)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(palette.text)
                            if let desc = agent.description, !desc.isEmpty {
                                Text(desc)
                                    .font(CodegTheme.caption)
                                    .foregroundStyle(palette.textSecondary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                        Text(agent.available ? "可用" : "未安装")
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(agent.available ? palette.success : palette.textTertiary)
                    }
                    .padding(.vertical, 2)
                }
            }
            .listRowBackground(palette.groupedCard)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(palette.groupedBackground.ignoresSafeArea())
        .navigationTitle("服务端智能体")
        .refreshable { await model.refresh() }
    }
}

private struct ServerProvidersSettingsPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @State private var providers: [ModelProviderInfo] = []
    @State private var loading = true
    @State private var errorText: String?

    var body: some View {
        List {
            if loading {
                ProgressView("加载中…")
                    .listRowBackground(palette.groupedCard)
            } else if let errorText {
                Text(errorText)
                    .foregroundStyle(palette.destructive)
                    .listRowBackground(palette.groupedCard)
            } else if providers.isEmpty {
                Text("服务端暂无自定义模型供应商")
                    .foregroundStyle(palette.textSecondary)
                    .listRowBackground(palette.groupedCard)
            } else {
                ForEach(providers) { p in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(p.name)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(palette.text)
                            Spacer()
                            Text(p.agentType)
                                .font(CodegTheme.micro)
                                .foregroundStyle(palette.accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(palette.accentSoft, in: Capsule())
                        }
                        Text(p.apiUrl)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                        if let m = p.model, !m.isEmpty {
                            Text("默认模型：\(m)")
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textTertiary)
                        }
                    }
                    .padding(.vertical, 3)
                    .listRowBackground(palette.groupedCard)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(palette.groupedBackground.ignoresSafeArea())
        .navigationTitle("模型供应商")
        .task { await load() }
    }

    private func load() async {
        guard let client = model.apiClient else { return }
        loading = true
        do {
            providers = try await client.listModelProviders()
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }
}

private struct ServerMcpSettingsPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @State private var status: CodegMcpServiceStatus?
    @State private var loading = true
    @State private var errorText: String?

    var body: some View {
        List {
            if loading && status == nil {
                ProgressView("正在读取 MCP 状态…")
                    .listRowBackground(palette.groupedCard)
            } else if let status {
                Section("服务状态") {
                    LabeledContent("运行状态") {
                        Text(status.listening ? "运行中" : status.state)
                            .foregroundStyle(status.listening ? palette.success : palette.warning)
                            .fontWeight(.semibold)
                    }
                    LabeledContent("活跃会话 / 伴生进程") {
                        Text("\(status.sessionCount) / \(status.companionCount)")
                            .foregroundStyle(palette.textSecondary)
                    }
                    if !status.listening {
                        Button("启动 codeg-mcp 服务") {
                            Task {
                                try? await model.apiClient?.startCodegMcpService()
                                await load()
                            }
                        }
                        .foregroundStyle(palette.accent)
                    }
                }
                .listRowBackground(palette.groupedCard)

                Section("工具组开关") {
                    ForEach(status.toolGroups) { group in
                        Toggle(isOn: Binding(
                            get: { group.enabled },
                            set: { next in
                                Task {
                                    try? await model.apiClient?.setCodegMcpToolGroup(key: group.key, enabled: next)
                                    await load()
                                }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(groupLabel(group.key))
                                    .foregroundStyle(palette.text)
                                Text(group.key)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(palette.textTertiary)
                            }
                        }
                        .tint(palette.accent)
                    }
                }
                .listRowBackground(palette.groupedCard)
            }

            if let errorText {
                Section {
                    Text(errorText)
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.destructive)
                }
                .listRowBackground(palette.groupedCard)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(palette.groupedBackground.ignoresSafeArea())
        .navigationTitle("MCP 服务与工具组")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let client = model.apiClient else { return }
        loading = true
        do {
            status = try await client.getCodegMcpServiceStatus()
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }

    private func groupLabel(_ key: String) -> String {
        switch key {
        case "delegation": return "多智能体委托"
        case "feedback": return "用户实时反馈"
        case "question": return "交互提问"
        case "session_info": return "跨会话读取"
        case "browser": return "浏览器控制"
        case "browser_eval": return "浏览器脚本执行"
        case "computer": return "桌面控制"
        case "authoring": return "任务与自动化编排"
        default: return key
        }
    }
}

private struct ServerPushSettingsPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette

    @State private var settings = ServerIosSettings.empty
    @State private var loading = true
    @State private var saving = false
    @State private var testing = false
    @State private var feedbackMessage: String?
    @State private var feedbackIsError = false

    var body: some View {
        Form {
            Section {
                Toggle("启用服务端 Bark 后台推送", isOn: $settings.barkEnabled)
                    .tint(palette.accent)
                TextField("Bark 地址 (https://api.day.app/你的Key/)", text: $settings.barkUrl)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                HStack {
                    TextField("服务器 UUID (用于通知深链跳转)", text: $settings.serverId)
                        .font(.system(size: 12, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if let currentId = model.activeServerId?.uuidString, settings.serverId.isEmpty {
                        Button("填入本机") {
                            settings.serverId = currentId
                        }
                        .font(CodegTheme.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                    }
                }
            } header: {
                Text("Bark 后台推送（App 被杀时兜底）")
            } footer: {
                Text("直接保存在 Codeg 服务器数据目录，无需手动配置环境变量，保存后立即生效。")
            }
            .listRowBackground(palette.groupedCard)

            Section("推送事件过滤") {
                Toggle("等待权限/提问确认时推送", isOn: $settings.notifyOnWaiting).tint(palette.accent)
                Toggle("任务完成时推送", isOn: $settings.notifyOnCompleted).tint(palette.accent)
                Toggle("任务失败/取消时推送", isOn: $settings.notifyOnFailed).tint(palette.accent)
                Toggle("任务刚开始时也推送", isOn: $settings.notifyOnRunning).tint(palette.accent)
            }
            .listRowBackground(palette.groupedCard)

            Section {
                Button {
                    Task { await save() }
                } label: {
                    HStack {
                        Text("保存到 Codeg 服务器")
                            .fontWeight(.semibold)
                            .foregroundStyle(palette.accent)
                        Spacer()
                        if saving { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(saving || loading)

                Button {
                    Task { await sendTestBark() }
                } label: {
                    HStack {
                        Text("发送测试 Bark 推送")
                            .foregroundStyle(palette.text)
                        Spacer()
                        if testing { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(testing || loading)
            }
            .listRowBackground(palette.groupedCard)

            if let feedbackMessage {
                Section {
                    Text(feedbackMessage)
                        .font(CodegTheme.secondary)
                        .foregroundStyle(feedbackIsError ? palette.destructive : palette.success)
                }
                .listRowBackground(palette.groupedCard)
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.groupedBackground.ignoresSafeArea())
        .navigationTitle("通知推送 (Bark)")
        .task { await load() }
    }

    private func load() async {
        guard let client = model.apiClient else { return }
        loading = true
        do {
            var loaded = try await client.getIosServerSettings()
            if loaded.serverId.isEmpty, let id = model.activeServerId?.uuidString {
                loaded.serverId = id
            }
            settings = loaded
            feedbackMessage = nil
        } catch {
            feedbackIsError = true
            feedbackMessage = "读取服务端推送设置失败（请确认服务端已更新）：\(error.localizedDescription)"
        }
        loading = false
    }

    private func save() async {
        guard let client = model.apiClient else { return }
        saving = true
        defer { saving = false }
        let payload: [String: Any] = [
            "barkEnabled": settings.barkEnabled,
            "barkUrl": settings.barkUrl,
            "serverId": settings.serverId,
            "notifyOnRunning": settings.notifyOnRunning,
            "notifyOnWaiting": settings.notifyOnWaiting,
            "notifyOnCompleted": settings.notifyOnCompleted,
            "notifyOnFailed": settings.notifyOnFailed,
        ]
        do {
            settings = try await client.saveIosServerSettings(payload)
            feedbackIsError = false
            feedbackMessage = "已保存并立即生效"
        } catch {
            feedbackIsError = true
            feedbackMessage = error.localizedDescription
        }
    }

    private func sendTestBark() async {
        guard let client = model.apiClient else { return }
        testing = true
        defer { testing = false }
        do {
            try await client.testBarkPush(
                barkUrl: settings.barkUrl,
                serverId: settings.serverId.isEmpty ? model.activeServerId?.uuidString : settings.serverId
            )
            feedbackIsError = false
            feedbackMessage = "测试推送已发送，请留意 Bark 通知"
        } catch {
            feedbackIsError = true
            feedbackMessage = error.localizedDescription
        }
    }
}

private struct ServerOpsAndLogsPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @State private var logs: [ServerLogRecord] = []
    @State private var loading = true
    @State private var errorText: String?
    @State private var confirmRestart = false
    @State private var statusBanner: String?

    var body: some View {
        List {
            Section("服务端运维") {
                LabeledContent("运行版本", value: model.serverVersion.map { "v\($0)" } ?? "未知")
                Button("刷新日志") {
                    Task { await loadLogs() }
                }
                .foregroundStyle(palette.accent)
                Button("重启 Codeg 服务端", role: .destructive) {
                    confirmRestart = true
                }
            }
            .listRowBackground(palette.groupedCard)

            if let statusBanner {
                Section {
                    Text(statusBanner)
                        .font(CodegTheme.secondary)
                        .foregroundStyle(palette.accent)
                }
                .listRowBackground(palette.groupedCard)
            }

            Section("近期日志 (\(logs.count))") {
                if loading && logs.isEmpty {
                    ProgressView("正在拉取日志…")
                } else if let errorText {
                    Text(errorText).foregroundStyle(palette.destructive)
                } else if logs.isEmpty {
                    Text("暂无日志记录").foregroundStyle(palette.textSecondary)
                } else {
                    ForEach(Array(logs.reversed())) { row in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(row.level.uppercased())
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(levelColor(row.level))
                                Text(row.target)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(palette.textTertiary)
                                    .lineLimit(1)
                                Spacer()
                                Text(String(row.timestamp.suffix(12)))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(palette.textTertiary)
                            }
                            Text(row.message)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .listRowBackground(palette.groupedCard)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(palette.groupedBackground.ignoresSafeArea())
        .navigationTitle("日志与运维")
        .task { await loadLogs() }
        .alert("确认重启服务端？", isPresented: $confirmRestart) {
            Button("重启", role: .destructive) {
                Task {
                    try? await model.apiClient?.restartApp()
                    statusBanner = "已发送重启指令，稍后下拉刷新即可重连。"
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前进行中的会话连接将会中断。")
        }
    }

    private func loadLogs() async {
        guard let client = model.apiClient else { return }
        loading = true
        do {
            logs = try await client.getRecentLogs(limit: 80)
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }

    private func levelColor(_ level: String) -> Color {
        switch level.uppercased() {
        case "ERROR": return palette.destructive
        case "WARN", "WARNING": return palette.warning
        default: return palette.accent
        }
    }
}

private struct SafariTarget: Identifiable {
    let id = UUID()
    let url: URL
}

private struct SafariSheetView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }
    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
