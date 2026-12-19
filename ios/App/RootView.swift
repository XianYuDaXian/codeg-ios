import SwiftUI

struct ChatRoute: Hashable {
    let conversationId: Int?
    let agentType: String
}

enum RootSheet: Identifiable {
    case switcher
    case editor(UUID?)
    case sorter

    var id: String {
        switch self {
        case .switcher:
            return "switcher"
        case .sorter:
            return "sorter"
        case .editor(let serverId):
            return "editor-\(serverId?.uuidString ?? "new")"
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var path: [ChatRoute] = []
    @State private var sheet: RootSheet?
    @State private var didLoad = false
    @State private var leftBackground = false

    var body: some View {
        VStack(spacing: 0) {
            if model.banner != nil {
                BannerBar(onEdit: { sheet = .editor(model.activeServerId) })
            }
            NavigationStack(path: $path) {
                ZStack {
                    root
                }
                .navigationDestination(for: ChatRoute.self) { route in
                    ChatView(route: route)
                }
            }
        }
        .background(CodegTheme.background)
        .tint(CodegTheme.accent)
        .task {
            guard !didLoad else { return }
            didLoad = true
            model.load()
            await model.refresh()
            openPending()
        }
        .onOpenURL { model.handleOpenURL($0) }
        .onChange(of: model.pendingOpenConversationId) { _, id in
            guard id != nil else { return }
            Task { @MainActor in openPending() }
        }
        .onChange(of: model.activeServerId) { previous, next in
            guard previous != next else { return }
            path.removeAll()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                leftBackground = true
                model.cancelSpeech()
            } else if phase == .active, leftBackground {
                leftBackground = false
                model.refreshInbox()
                Task { await model.refresh() }
            }
        }
        .sheet(item: $sheet) { item in
            switch item {
            case .switcher:
                ServerSwitcherSheet(close: { sheet = nil })
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            case .editor(let serverId):
                NavigationStack {
                    ServerEditorSheet(serverId: serverId, onClose: { sheet = nil })
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            case .sorter:
                NavigationStack {
                    ServerSorterSheet(close: { sheet = nil })
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
    }

    @ViewBuilder
    private var root: some View {
        if model.servers.isEmpty {
            WelcomeView { sheet = .editor(nil) }
                .navigationTitle("Codeg")
        } else if model.activeServer != nil && !model.hasToken {
            TokenPromptView { sheet = .editor(model.activeServerId) }
                .navigationTitle("Codeg")
                .toolbar { serverToolbar }
        } else {
            ConversationListView(path: $path, openSheet: { sheet = $0 })
        }
    }

    @ToolbarContentBuilder
    private var serverToolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            ServerMenuButton { sheet = .switcher }
        }
    }

    private func openPending() {
        guard let id = model.pendingOpenConversationId else { return }
        let agent = model.conversations.first { $0.id == id }?.agentType ?? "grok"
        let route = ChatRoute(conversationId: id, agentType: agent)
        if !path.contains(route) {
            path.append(route)
        }
        model.clearPendingOpen()
    }
}

struct ServerMenuButton: View {
    @EnvironmentObject private var model: AppModel
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Circle()
                    .fill(CodegTheme.phaseColor(model.phase))
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(model.activeServer?.name ?? "选择服务器")
                    .font(CodegTheme.secondary.weight(.semibold))
                    .foregroundStyle(CodegTheme.text)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(CodegTheme.caption)
                    .foregroundStyle(CodegTheme.textSecondary)
                    .accessibilityHidden(true)
                if model.isLoadingList {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(CodegButtonStyle())
        .accessibilityLabel("服务器 \(model.activeServer?.name ?? "未选择")，\(phaseName)")
        .accessibilityHint("打开服务器菜单")
    }

    private var phaseName: String {
        switch model.phase {
        case .online: return "在线"
        case .connecting: return "连接中"
        case .recovering: return "恢复中"
        case .failed: return "连接失败"
        case .idle: return "未连接"
        }
    }
}

struct BannerBar: View {
    @EnvironmentObject private var model: AppModel
    var onEdit: () -> Void

    var body: some View {
        if let banner = model.banner {
            HStack(spacing: CodegTheme.s8) {
                Image(systemName: banner.note ? "info.circle" : "exclamationmark.triangle")
                    .foregroundStyle(banner.note ? CodegTheme.warning : CodegTheme.destructive)
                    .accessibilityHidden(true)
                Text(banner.message)
                    .font(CodegTheme.secondary)
                    .foregroundStyle(CodegTheme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if banner.retry {
                    Button("重试") {
                        model.banner = nil
                        Task { await model.refresh() }
                    }
                    .frame(minHeight: 44)
                }
                if banner.edit {
                    Button("编辑", action: onEdit)
                        .frame(minHeight: 44)
                }
                if banner.back {
                    Button("返回") { model.banner = nil }
                        .frame(minHeight: 44)
                }
                Button {
                    model.banner = nil
                } label: {
                    Image(systemName: "xmark")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CodegButtonStyle())
                .accessibilityLabel("关闭提示")
            }
            .padding(.horizontal, CodegTheme.s12)
            .background(CodegTheme.surface)
            .overlay(alignment: .bottom) {
                Rectangle().fill(CodegTheme.border).frame(height: 1)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
