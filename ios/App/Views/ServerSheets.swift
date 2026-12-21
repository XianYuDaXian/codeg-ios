import SwiftUI
import UIKit

// MARK: - Bespoke Server Switcher & Manager Sheet

struct ServerSwitcherSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    var close: () -> Void

    @State private var showEditor = false
    @State private var editingId: UUID?
    @State private var showSorter = false
    @State private var pendingDelete: CodegServer?
    @State private var probingIds: Set<UUID> = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                customHeader
                Divider().overlay(palette.border)

                if model.displayServers.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(model.displayServers) { server in
                                serverCard(server)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, 20)
                    }
                }

                bottomDock
            }
            .background(palette.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showEditor) {
                ServerEditorSheet(serverId: editingId, onClose: { showEditor = false })
            }
            .navigationDestination(isPresented: $showSorter) {
                ServerSorterSheet(close: { showSorter = false })
            }
        }
        .alert("移除服务器节点？", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )) {
            Button("移除", role: .destructive) {
                if let target = pendingDelete {
                    model.removeServer(target.id)
                }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("将从本机移除“\(pendingDelete?.name ?? "")”的连接配置与令牌，不会影响服务器上的任何会话数据。")
        }
        .onAppear { model.refreshServerStatuses(force: true) }
    }

    private var customHeader: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(palette.accentSoft)
                    .frame(width: 38, height: 38)
                Image(systemName: "server.rack")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.accent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("服务器节点")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(palette.text)
                Text("共 \(model.displayServers.count) 台已配置 · 轻点卡片快速切换")
                    .font(CodegTheme.micro)
                    .foregroundStyle(palette.textSecondary)
            }

            Spacer()

            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 34, height: 34)
                    .background(palette.elevated, in: Circle())
                    .overlay(Circle().stroke(palette.border, lineWidth: 0.6))
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(palette.surface)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            ZStack {
                Circle()
                    .fill(palette.accentSoft)
                    .frame(width: 68, height: 68)
                Image(systemName: "server.rack")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(palette.accent)
            }
            Text("尚未添加 Codeg 服务器")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(palette.text)
            Text("添加局域网或公网 Codeg 服务端地址与令牌，即可在手机上无缝接管所有智能体会话。")
                .font(CodegTheme.caption)
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func serverCard(_ server: CodegServer) -> some View {
        let isActive = server.id == model.activeServerId
        let isProbing = probingIds.contains(server.id)
        let probe = model.serverProbeStates[server.id]
        let latency = isActive ? (model.serverLatencyMs ?? server.latencyMs) : (probe?.latencyMs ?? server.latencyMs)
        let dotColor: Color = isActive
            ? CodegTheme.phaseColor(model.phase)
            : (probe?.isChecking == true
                ? palette.textTertiary.opacity(0.45)
                : (probe?.ok == true ? palette.success : (probe?.ok == false ? palette.destructive : palette.textTertiary.opacity(0.45))))

        return VStack(alignment: .leading, spacing: 10) {
            Button {
                model.select(server.id)
                close()
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(dotColor.opacity(0.22))
                                .frame(width: 22, height: 22)
                            Circle()
                                .fill(dotColor)
                                .frame(width: 9, height: 9)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(server.name)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(palette.text)
                                    .lineLimit(1)
                                if server.pinned {
                                    Image(systemName: "pin.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(palette.accent)
                                }
                                if isActive {
                                    Text("当前连接")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(palette.accent)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(palette.accentSoft, in: Capsule())
                                }
                            }

                            Text(server.baseURL)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer(minLength: 6)

                        if let latency {
                            Text("\(latency) ms")
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(latencyColor(latency))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(latencyColor(latency).opacity(0.12), in: Capsule())
                        }
                    }

                    if let probe, !probe.isChecking {
                        HStack(spacing: 5) {
                            Image(systemName: probe.ok == true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                            Text(probe.message)
                                .font(CodegTheme.micro.weight(.medium))
                        }
                        .foregroundStyle(probe.ok == true ? palette.success : palette.destructive)
                        .padding(.leading, 32)
                    } else if isActive, let ver = model.serverVersion, !ver.isEmpty {
                        HStack(spacing: 6) {
                            Text("服务端 v\(ver)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.textTertiary)
                            if model.isSpeechInputAvailable {
                                capabilityBadge("语音")
                            }
                            if model.isTtsAvailable {
                                capabilityBadge("朗读")
                            }
                        }
                        .padding(.leading, 32)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())

            Divider().overlay(palette.border.opacity(0.75))

            HStack(spacing: 8) {
                cardActionButton(
                    title: isProbing ? "测速中…" : "测速",
                    icon: "antenna.radiowaves.left.and.right",
                    loading: isProbing
                ) {
                    Task { await runProbe(for: server) }
                }
                .disabled(isProbing)

                cardActionButton(title: "编辑", icon: "pencil") {
                    editingId = server.id
                    showEditor = true
                }

                Spacer()

                Button {
                    pendingDelete = server
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.destructive.opacity(0.85))
                        .frame(width: 32, height: 30)
                        .background(palette.destructive.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(CodegButtonStyle())
                .accessibilityLabel("移除 \(server.name)")
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isActive ? palette.surface : palette.elevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(isActive ? palette.accent.opacity(0.55) : palette.border, lineWidth: isActive ? 1.1 : 0.6)
        )
        .shadow(color: isActive ? palette.accent.opacity(0.10) : .black.opacity(0.08), radius: 10, y: 3)
    }

    private func capabilityBadge(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(palette.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(palette.elevated, in: Capsule())
            .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))
    }

    private func cardActionButton(
        title: String,
        icon: String,
        loading: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if loading {
                    ProgressView().controlSize(.mini).tint(palette.accent)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(palette.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(palette.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(palette.border, lineWidth: 0.5))
        }
        .buttonStyle(CodegButtonStyle())
    }

    private var bottomDock: some View {
        HStack(spacing: 10) {
            if model.servers.count >= 2 {
                Button {
                    showSorter = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                        Text("排序")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(palette.text)
                    .frame(height: 44)
                    .padding(.horizontal, 16)
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(palette.borderStrong, lineWidth: 0.6))
                }
                .buttonStyle(CodegButtonStyle())
            }

            Button {
                editingId = nil
                showEditor = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .bold))
                    Text("添加服务器")
                        .font(.system(size: 14.5, weight: .semibold))
                }
                .foregroundStyle(palette.accentForeground)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(palette.accent, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            .buttonStyle(CodegButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(palette.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.border).frame(height: 0.5)
        }
    }

    private func latencyColor(_ ms: Int) -> Color {
        if ms < 150 { return palette.success }
        if ms < 400 { return palette.warning }
        return palette.destructive
    }

    private func runProbe(for server: CodegServer) async {
        probingIds.insert(server.id)
        defer { probingIds.remove(server.id) }
        _ = await model.probeServer(server.id)
    }
}

// MARK: - Bespoke Server Editor Sheet

struct ServerEditorSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    var serverId: UUID?
    var onClose: () -> Void

    @State private var name = ""
    @State private var baseURL = ""
    @State private var token = ""
    @State private var speechURL = ""
    @State private var pinned = false
    @State private var saving = false
    @State private var probing = false
    @State private var error: String?
    @State private var probeText: String?
    @State private var probeOK: Bool?
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            // Custom Top Bar
            HStack {
                Button(action: onClose) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 13, weight: .semibold))
                        Text("返回")
                            .font(.system(size: 14, weight: .medium))
                    }
                    .foregroundStyle(palette.textSecondary)
                }
                .buttonStyle(CodegButtonStyle())

                Spacer()

                Text(serverId == nil ? "添加服务器" : "编辑服务器")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(palette.text)

                Spacer()

                Button {
                    Task { await save() }
                } label: {
                    if saving {
                        ProgressView().controlSize(.mini).tint(palette.accent)
                            .frame(width: 52, height: 32)
                    } else {
                        Text("保存")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.accentForeground)
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .background(palette.accent, in: Capsule())
                    }
                }
                .buttonStyle(CodegButtonStyle())
                .disabled(saving || baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(palette.surface)
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.border).frame(height: 0.5)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Connection fields card
                    VStack(alignment: .leading, spacing: 8) {
                        Text("连接信息")
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.textTertiary)
                            .padding(.leading, 4)

                        VStack(spacing: 0) {
                            fieldRow(icon: "tag", label: "名称") {
                                TextField("例如：工作室 168", text: $name)
                                    .font(.system(size: 15))
                                    .foregroundStyle(palette.text)
                            }
                            Divider().overlay(palette.border).padding(.leading, 40)
                            fieldRow(icon: "globe", label: "地址") {
                                TextField("http://192.168.1.168:3080", text: $baseURL)
                                    .font(.system(size: 14, design: .monospaced))
                                    .foregroundStyle(palette.text)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .keyboardType(.URL)
                            }
                            Divider().overlay(palette.border).padding(.leading, 40)
                            fieldRow(icon: "key", label: "令牌") {
                                SecureField(serverId == nil ? "必填访问令牌" : "留空保留已保存令牌", text: $token)
                                    .font(.system(size: 14, design: .monospaced))
                                    .foregroundStyle(palette.text)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }
                            Divider().overlay(palette.border).padding(.leading, 40)
                            HStack(spacing: 12) {
                                Image(systemName: "pin")
                                    .font(.system(size: 14))
                                    .foregroundStyle(palette.accent)
                                    .frame(width: 22)
                                Toggle(isOn: $pinned) {
                                    Text("置顶到服务器列表首位")
                                        .font(.system(size: 14.5))
                                        .foregroundStyle(palette.text)
                                }
                                .tint(palette.accent)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.6))
                    }

                    // Connection test button
                    VStack(alignment: .leading, spacing: 8) {
                        Button {
                            Task { await testConnection() }
                        } label: {
                            HStack(spacing: 8) {
                                if probing {
                                    ProgressView().controlSize(.mini).tint(palette.accent)
                                } else {
                                    Image(systemName: "antenna.radiowaves.left.and.right")
                                        .font(.system(size: 14, weight: .semibold))
                                }
                                Text(probing ? "正在测试连通性…" : "测试服务器连接")
                                    .font(.system(size: 14.5, weight: .semibold))
                                Spacer()
                                if let probeText {
                                    Text(probeText)
                                        .font(CodegTheme.micro.weight(.semibold))
                                        .foregroundStyle(probeOK == true ? palette.success : palette.destructive)
                                }
                            }
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 14)
                            .frame(height: 46)
                            .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(CodegButtonStyle())
                        .disabled(probing || saving)

                        if let error {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                Text(error)
                            }
                            .font(CodegTheme.caption)
                            .foregroundStyle(palette.destructive)
                            .padding(.horizontal, 4)
                        }
                    }

                    if let serverId {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("节点标识")
                                .font(CodegTheme.caption.weight(.semibold))
                                .foregroundStyle(palette.textTertiary)
                                .padding(.leading, 4)
                            HStack(spacing: 10) {
                                Text(serverId.uuidString)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(palette.textSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button {
                                    UIPasteboard.general.string = serverId.uuidString
                                    copied = true
                                } label: {
                                    Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                                        .font(CodegTheme.micro.weight(.semibold))
                                        .foregroundStyle(copied ? palette.success : palette.accent)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(palette.surface, in: Capsule())
                                }
                                .buttonStyle(CodegButtonStyle())
                            }
                            .padding(12)
                            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(palette.border, lineWidth: 0.6))
                        }
                    }
                }
                .padding(16)
            }
        }
        .background(palette.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onAppear(perform: loadExisting)
    }

    private func fieldRow<Field: View>(icon: String, label: String, @ViewBuilder field: () -> Field) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundStyle(palette.accent)
                .frame(width: 22)
            Text(label)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.textSecondary)
                .frame(width: 38, alignment: .leading)
            field()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func loadExisting() {
        guard let serverId, let server = model.servers.first(where: { $0.id == serverId }) else { return }
        if name.isEmpty { name = server.name }
        if baseURL.isEmpty { baseURL = server.baseURL }
        if speechURL.isEmpty { speechURL = server.speechURL }
        pinned = server.pinned
    }

    private func testConnection() async {
        probing = true
        defer { probing = false }
        let typed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty {
            let msg = await model.probe(baseURL: baseURL, token: typed)
            probeText = msg
            probeOK = msg.hasPrefix("连接正常")
        } else if let serverId {
            let res = await model.probeServer(serverId)
            probeText = res.message
            probeOK = res.ok
        } else {
            probeText = "请先填写访问令牌"
            probeOK = false
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        let draft = ServerDraft(
            id: serverId,
            name: name,
            baseURL: baseURL,
            speechURL: speechURL,
            pinned: pinned,
            token: token
        )
        if let message = await model.saveServer(draft) {
            error = message
        } else {
            onClose()
        }
    }
}

struct ServerSorterSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    var close: () -> Void
    @State private var rows: [CodegServer] = []
    @State private var editMode: EditMode = .active

    var body: some View {
        List {
            ForEach(rows) { server in
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name)
                        .font(CodegTheme.body.weight(.medium))
                        .foregroundStyle(palette.text)
                    Text(server.baseURL)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
                .frame(minHeight: 44)
                .listRowBackground(palette.elevated)
            }
            .onMove { rows.move(fromOffsets: $0, toOffset: $1) }
        }
        .scrollContentBackground(.hidden)
        .background(palette.background)
        .environment(\.editMode, $editMode)
        .navigationTitle("节点排序")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") {
                    model.applyManualOrder(rows.map(\.id))
                    close()
                }
                .fontWeight(.semibold)
                .frame(minHeight: 44)
            }
        }
        .onAppear {
            if rows.isEmpty { rows = model.manualServers }
        }
        .onDisappear {
            if !rows.isEmpty { model.applyManualOrder(rows.map(\.id)) }
        }
    }
}

struct WelcomeView: View {
    @Environment(\.codegPalette) private var palette
    var openEditor: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(palette.accentSoft)
                    .frame(width: 72, height: 72)
                Image(systemName: "server.rack")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(palette.accent)
            }
            Text("连接你的 Codeg 服务器")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(palette.text)
            Text("添加服务器地址和访问令牌，即可在手机上无缝继续所有智能体对话。")
                .font(CodegTheme.secondary)
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Button(action: openEditor) {
                Label("添加服务器", systemImage: "plus")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.accentForeground)
                    .padding(.horizontal, 24)
                    .frame(height: 46)
                    .background(palette.accent, in: Capsule())
            }
            .buttonStyle(CodegButtonStyle())
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
    }
}

struct TokenPromptView: View {
    @Environment(\.codegPalette) private var palette
    var openEditor: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(palette.accentSoft)
                    .frame(width: 68, height: 68)
                Image(systemName: "key.fill")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(palette.accent)
            }
            Text("需要访问令牌")
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(palette.text)
            Text("这台服务器还没有保存访问令牌，填好后即可同步会话与文件。")
                .font(CodegTheme.secondary)
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Button(action: openEditor) {
                Label("填写访问令牌", systemImage: "key")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.accentForeground)
                    .padding(.horizontal, 24)
                    .frame(height: 46)
                    .background(palette.accent, in: Capsule())
            }
            .buttonStyle(CodegButtonStyle())
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
    }
}
