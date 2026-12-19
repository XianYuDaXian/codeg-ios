import SwiftUI

struct RootView: View {
    @ObservedObject var shell: CodegWebController
    @Environment(\.scenePhase) private var scenePhase
    @State private var sheet: ShellSheet?
    @State private var pendingDelete: UUID?

    var body: some View {
        VStack(spacing: 0) {
            serverBar
            if let banner = shell.banner {
                bannerBar(banner)
            }
            ZStack {
                WebShellRepresentable(controller: shell)
                if shell.needsTrust {
                    trustCard
                } else if shell.servers.isEmpty {
                    emptyState
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(uiColor: .systemBackground))
        .onOpenURL { shell.openExternal($0) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { shell.enteredBackground() }
            if phase == .active { shell.becameActive() }
        }
        .onChange(of: sheet) { _, value in
            shell.allowEdgeGestures = value == nil
        }
        .sheet(item: $sheet) { item in
            switch item {
            case .switcher:
                switcher
            case .editor(let id):
                ServerEditor(shell: shell, serverId: id) { sheet = nil }
            case .sort:
                sorter
            }
        }
        .alert("移除这台服务器？", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )) {
            Button("移除", role: .destructive) {
                if let pendingDelete { shell.removeServer(pendingDelete) }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("这台的登录、草稿和收件箱会从本机删掉，不会删服务器上的会话。")
        }
        .overlay {
            if scenePhase != .active {
                Color(uiColor: .systemBackground)
                    .ignoresSafeArea()
                    .overlay(Text("Codeg").font(.headline))
            }
        }
    }

    private var serverBar: some View {
        HStack(spacing: 8) {
            Button {
                sheet = .switcher
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(phaseColor).frame(width: 8, height: 8)
                    Text(shell.activeServer?.name ?? "选择服务器")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2)
                    if shell.isLoading { ProgressView().controlSize(.small) }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(shell.activeServer?.name ?? "选择服务器")
            .accessibilityHint("打开服务器菜单")
            Spacer()
            if shell.isRecording {
                Text("录音").font(.caption2).foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .accessibilityAction(named: "打开侧栏") { shell.openSidebar() }
        .accessibilityAction(named: "打开辅助栏") { shell.openAux() }
    }

    private var phaseColor: Color {
        switch shell.phase {
        case .online: return .green
        case .connecting, .recovering: return .orange
        case .failed: return .red
        case .idle: return .gray
        }
    }

    private func bannerBar(_ banner: ShellBanner) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(banner.message).font(.footnote)
            HStack {
                if banner.retry { Button("重试") { shell.retry() } }
                if banner.edit { Button("编辑") { sheet = .editor(shell.activeServerId) } }
                if banner.back { Button("回到上一台") { shell.goBackServer() } }
                if banner.note { Button("知道了") { shell.banner = nil } }
            }
            .font(.footnote.weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.16))
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Text("还没有服务器").font(.title3.weight(.semibold))
            Text("填写 Codeg 地址。每台服务器的登录和网页数据都分开保存。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("添加服务器") { sheet = .editor(nil) }
                .buttonStyle(.borderedProminent)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }

    private var trustCard: some View {
        VStack(spacing: 12) {
            Text("信任「\(shell.trustName)」？").font(.title3.weight(.semibold))
            Text(shell.trustURL).font(.footnote).textSelection(.enabled)
            Text("只有确认后才会打开网页。登录只留在这台配置自己的存储里。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack {
                Button("取消") { shell.declineTrust() }
                Button("信任并打开") { shell.acceptTrust() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }

    private var switcher: some View {
        NavigationStack {
            List {
                ForEach(shell.orderedServers()) { server in
                    Button {
                        shell.select(server.id)
                        sheet = nil
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(server.name)
                                Text(server.baseURL).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if server.id == shell.activeServerId {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    .contextMenu {
                        Text(server.baseURL)
                        Text(server.speechURL.isEmpty ? "未设置语音地址" : server.speechURL)
                        Text(server.latencyMs.map { "延迟 \($0) ms" } ?? "尚未测试延迟")
                        Button("编辑") { sheet = .editor(server.id) }
                        Button("测试") {
                            Task { shell.banner = ShellBanner(message: await shell.probe(baseURL: server.baseURL, tokenServerId: server.id), note: true) }
                        }
                        Button("移除", role: .destructive) { pendingDelete = server.id }
                    }
                }
            }
            .navigationTitle("服务器")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { sheet = nil }
                }
                ToolbarItem(placement: .bottomBar) {
                    HStack {
                        Button("新增") { sheet = .editor(nil) }
                        Button("编辑") { sheet = .editor(shell.activeServerId) }
                            .disabled(shell.activeServerId == nil)
                        Button("排序") { sheet = .sort }
                        Button("测试") { testActive() }
                            .disabled(shell.activeServerId == nil)
                        Button("移除", role: .destructive) { pendingDelete = shell.activeServerId }
                            .disabled(shell.activeServerId == nil)
                    }
                    .font(.caption)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var sorter: some View {
        Sorter(shell: shell) { sheet = nil }
    }

    private func testActive() {
        guard let server = shell.activeServer else { return }
        Task {
            let message = await shell.probe(baseURL: server.baseURL, tokenServerId: server.id)
            shell.banner = ShellBanner(message: message, note: true)
        }
    }
}

private struct Sorter: View {
    @ObservedObject var shell: CodegWebController
    var close: () -> Void
    @State private var ids: [UUID] = []

    var body: some View {
        NavigationStack {
            List {
                ForEach(ids, id: \.self) { id in
                    Text(shell.servers.first { $0.id == id }?.name ?? "服务器")
                }
                .onMove { from, to in
                    ids.move(fromOffsets: from, toOffset: to)
                    shell.applyManualOrder(ids)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("手动排序")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { close() }
                }
            }
        }
        .onAppear { ids = shell.manualServers().map(\.id) }
    }
}

private struct ServerEditor: View {
    @ObservedObject var shell: CodegWebController
    var serverId: UUID?
    var close: () -> Void
    @State private var name = ""
    @State private var baseURL = ""
    @State private var speechURL = ""
    @State private var pinned = false
    @State private var status = ""
    @State private var error = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $name)
                TextField("Codeg 地址", text: $baseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("语音地址（可选）", text: $speechURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Toggle("常用，排在前面", isOn: $pinned)
                if let serverId {
                    LabeledContent("Server ID") {
                        Text(serverId.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    Button("复制服务器 ID") { UIPasteboard.general.string = serverId.uuidString }
                }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                if !status.isEmpty { Text(status).font(.footnote) }
                Button("测试连接") {
                    Task { status = await shell.probe(baseURL: baseURL, tokenServerId: serverId) }
                }
            }
            .navigationTitle(serverId == nil ? "新增服务器" : "编辑服务器")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { close() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() } }
            }
        }
        .onAppear {
            guard let serverId, let server = shell.servers.first(where: { $0.id == serverId }) else { return }
            name = server.name
            baseURL = server.baseURL
            speechURL = server.speechURL
            pinned = server.pinned
        }
    }

    private func save() {
        let message = shell.saveServer(ServerDraft(
            id: serverId, name: name, baseURL: baseURL, speechURL: speechURL, pinned: pinned
        ))
        if let message {
            error = message
        } else {
            close()
        }
    }
}

private struct WebShellRepresentable: UIViewControllerRepresentable {
    let controller: CodegWebController
    func makeUIViewController(context: Context) -> CodegWebController { controller }
    func updateUIViewController(_ uiViewController: CodegWebController, context: Context) {}
}

enum ShellSheet: Identifiable, Equatable {
    case switcher
    case editor(UUID?)
    case sort

    var id: String {
        switch self {
        case .switcher: return "switcher"
        case .editor(let id): return "editor-\(id?.uuidString ?? "new")"
        case .sort: return "sort"
        }
    }
}
