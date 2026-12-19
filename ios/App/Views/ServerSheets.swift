import SwiftUI
import UIKit

struct ServerSwitcherSheet: View {
    @EnvironmentObject private var model: AppModel
    var close: () -> Void
    @State private var showEditor = false
    @State private var editingId: UUID?
    @State private var showSorter = false
    @State private var pendingDelete: UUID?
    @State private var testNote = false

    var body: some View {
        NavigationStack {
            List {
                if model.displayServers.isEmpty {
                    ContentUnavailableView("还没有服务器", systemImage: "server.rack", description: Text("先添加一台。"))
                } else {
                    ForEach(model.displayServers) { server in
                        Button {
                            model.select(server.id)
                            close()
                        } label: {
                            HStack(spacing: CodegTheme.s8) {
                                Circle()
                                    .fill(server.id == model.activeServerId ? CodegTheme.accent : CodegTheme.border)
                                    .frame(width: 8, height: 8)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(server.name)
                                        .font(CodegTheme.body.weight(.semibold))
                                        .foregroundStyle(CodegTheme.text)
                                        .lineLimit(1)
                                    Text(server.baseURL)
                                        .font(CodegTheme.caption)
                                        .foregroundStyle(CodegTheme.textSecondary)
                                        .lineLimit(1)
                                    if let latency = server.latencyMs {
                                        Text("\(latency) ms")
                                            .font(CodegTheme.caption)
                                            .foregroundStyle(CodegTheme.textSecondary)
                                    }
                                }
                                Spacer(minLength: 8)
                                if server.id == model.activeServerId {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(CodegTheme.accent)
                                        .accessibilityHidden(true)
                                }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(CodegButtonStyle())
                        .accessibilityLabel("\(server.name)，\(server.baseURL)")
                        .accessibilityAddTraits(server.id == model.activeServerId ? .isSelected : [])
                    }
                }
            }
            .navigationTitle("服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: close)
                        .frame(minHeight: 44)
                }
            }
            .safeAreaInset(edge: .bottom) {
                actionBar
            }
            .navigationDestination(isPresented: $showEditor) {
                ServerEditorSheet(serverId: editingId, onClose: { showEditor = false })
            }
            .navigationDestination(isPresented: $showSorter) {
                ServerSorterSheet(close: { showSorter = false })
            }
        }
        .alert("移除这台服务器？", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )) {
            Button("移除", role: .destructive) {
                if let pendingDelete { model.removeServer(pendingDelete) }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("只会从这台手机删除配置和令牌，不会删除服务器上的会话。")
        }
        .alert("连接测试", isPresented: $testNote) {
            Button("去编辑") {
                editingId = model.activeServerId
                showEditor = true
            }
            Button("关闭", role: .cancel) {}
        } message: {
            Text("已保存的令牌不能在列表里读取。请到编辑页填写令牌后测试，或直接保存（保存会用已存令牌检查连接）。")
        }
    }

    private var actionBar: some View {
        HStack(spacing: 0) {
            barButton("添加", systemImage: "plus") {
                editingId = nil
                showEditor = true
            }
            barButton("编辑", systemImage: "pencil", disabled: model.activeServerId == nil) {
                editingId = model.activeServerId
                showEditor = true
            }
            barButton("排序", systemImage: "arrow.up.arrow.down", disabled: model.servers.count < 2) {
                showSorter = true
            }
            barButton("测试", systemImage: "antenna.radiowaves.left.and.right", disabled: model.activeServer == nil) {
                testNote = true
            }
            barButton("移除", systemImage: "trash", destructive: true, disabled: model.activeServerId == nil) {
                pendingDelete = model.activeServerId
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .background(.bar)
    }

    private func barButton(
        _ title: String,
        systemImage: String,
        destructive: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: systemImage)
                    .accessibilityHidden(true)
                Text(title)
                    .font(CodegTheme.caption)
                    .lineLimit(1)
            }
            .foregroundStyle(destructive ? CodegTheme.destructive : CodegTheme.text)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(CodegButtonStyle())
        .disabled(disabled)
        .accessibilityLabel(title)
    }
}

struct ServerEditorSheet: View {
    @EnvironmentObject private var model: AppModel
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
    @State private var copied = false

    var body: some View {
        Form {
            Section {
                TextField("名称", text: $name)
                TextField("Codeg 地址", text: $baseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                SecureField("访问令牌", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("语音服务器地址（可选）", text: $speechURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Toggle("置顶", isOn: $pinned)
            } footer: {
                Text("地址需要 http 或 https。访问令牌留空则保留已保存的令牌。语音地址可留空，或填写 ws / wss。")
            }
            if let serverId {
                Section {
                    LabeledContent("服务器 ID") {
                        Text(serverId.uuidString)
                            .font(CodegTheme.caption)
                            .textSelection(.enabled)
                    }
                    Button {
                        UIPasteboard.general.string = serverId.uuidString
                        copied = true
                    } label: {
                        Label(copied ? "已复制" : "复制服务器 ID", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                }
            }
            Section {
                Button {
                    Task { await testConnection() }
                } label: {
                    HStack {
                        Text("测试连接")
                        Spacer()
                        if probing { ProgressView() }
                    }
                    .frame(minHeight: 44)
                }
                .disabled(probing || saving)
                if let probeText {
                    Text(probeText)
                        .font(CodegTheme.secondary)
                        .foregroundStyle(CodegTheme.textSecondary)
                }
            }
            if let error {
                Section {
                    Text(error)
                        .foregroundStyle(CodegTheme.destructive)
                        .font(CodegTheme.secondary)
                }
            }
        }
        .navigationTitle(serverId == nil ? "添加服务器" : "编辑服务器")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭", action: onClose)
                    .frame(minHeight: 44)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task { await save() }
                } label: {
                    if saving {
                        ProgressView()
                    } else {
                        Text("保存")
                    }
                }
                .disabled(saving || baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .frame(minHeight: 44)
            }
        }
        .onAppear(perform: loadExisting)
    }

    private func loadExisting() {
        guard let serverId, let server = model.servers.first(where: { $0.id == serverId }) else { return }
        if name.isEmpty { name = server.name }
        if baseURL.isEmpty { baseURL = server.baseURL }
        if speechURL.isEmpty { speechURL = server.speechURL }
        pinned = server.pinned
    }

    private func testConnection() async {
        let typed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else {
            probeText = "请先填写访问令牌再测试。留空保存会使用已保存的令牌并检查连接。"
            return
        }
        probing = true
        defer { probing = false }
        probeText = await model.probe(baseURL: baseURL, token: typed)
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
    var close: () -> Void
    @State private var rows: [CodegServer] = []
    @State private var editMode: EditMode = .active

    var body: some View {
        List {
            ForEach(rows) { server in
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name)
                        .font(CodegTheme.body)
                    Text(server.baseURL)
                        .font(CodegTheme.caption)
                        .foregroundStyle(CodegTheme.textSecondary)
                        .lineLimit(1)
                }
                .frame(minHeight: 44)
            }
            .onMove { rows.move(fromOffsets: $0, toOffset: $1) }
        }
        .environment(\.editMode, $editMode)
        .navigationTitle("排序")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") {
                    model.applyManualOrder(rows.map(\.id))
                    close()
                }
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
    var openEditor: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("连接你的 Codeg 服务器", systemImage: "server.rack")
        } description: {
            Text("添加服务器地址和访问令牌，即可在手机上继续对话。")
        } actions: {
            Button("添加服务器", action: openEditor)
                .buttonStyle(.borderedProminent)
                .frame(minHeight: 44)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CodegTheme.background)
    }
}

struct TokenPromptView: View {
    var openEditor: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("需要访问令牌", systemImage: "key")
        } description: {
            Text("这台服务器还没有保存访问令牌，填好后才能加载会话。")
        } actions: {
            Button("填写访问令牌", action: openEditor)
                .buttonStyle(.borderedProminent)
                .frame(minHeight: 44)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CodegTheme.background)
    }
}
