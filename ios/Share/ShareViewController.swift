import UIKit
import SwiftUI
import QuickLook
import QuickLookThumbnailing

@MainActor
@objc(ShareViewController)
final class ShareViewController: UIViewController, QLPreviewControllerDataSource {
    private let state = ShareState()
    private var preview: SharePreview?
    private var finished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = CGSize(width: 0, height: 540)
        let directory = ServerDirectory.load()
        state.servers = directory.servers
        let active = directory.activeServerId
        let selected = directory.servers.first { CodegNames.sameID($0.id, active ?? "") } ?? directory.servers.first
        state.selectServer(selected?.id)
        if let selected, CodegNames.sameID(selected.id, active ?? "") {
            state.selectedSession = state.sessions.first { $0.id == directory.currentSession }?.id
        }
        let content = ShareSheet(state: state, cancel: { [weak self] in self?.cancel() },
                                 confirm: { [weak self] in self?.confirm() },
                                 preview: { [weak self] row in self?.showPreview(row) })
        let host = UIHostingController(rootView: content)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor), host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        host.didMove(toParent: self)
        Task { await loadInput() }
    }

    private func showPreview(_ row: ShareRow) {
        guard let staged = row.staged, !staged.oversize, presentedViewController == nil else { return }
        if let text = staged.text {
            let reader = UIViewController()
            reader.title = row.title
            let body = UITextView()
            body.isEditable = false
            body.text = text
            body.font = .preferredFont(forTextStyle: .body)
            body.adjustsFontForContentSizeCategory = true
            body.textContainerInset = UIEdgeInsets(top: 18, left: 16, bottom: 18, right: 16)
            reader.view = body
            reader.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak reader] _ in reader?.dismiss(animated: true) })
            present(UINavigationController(rootViewController: reader), animated: true)
        } else if let url = staged.fileURL {
            let item = SharePreview(url: url, title: row.title)
            guard QLPreviewController.canPreview(item) else {
                let alert = UIAlertController(title: "无法预览此格式", message: "仍可将文件添加到输入框。", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "好", style: .default))
                present(alert, animated: true)
                return
            }
            preview = item
            let controller = QLPreviewController()
            controller.dataSource = self
            present(controller, animated: true)
        }
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { preview == nil ? 0 : 1 }
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        preview ?? SharePreview(url: URL(fileURLWithPath: "/"), title: "")
    }

    private func loadInput() async {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        defer { state.loaded = true }
        guard providers.count <= CodegShared.maxShareItems else {
            state.error = "一次最多添加 \(CodegShared.maxShareItems) 项，请重新选择。"
            return
        }
        for provider in providers {
            guard !finished else { return }
            switch await ProviderLoad.load(provider) {
            case .success(let staged):
                if finished {
                    if let url = staged.fileURL { try? FileManager.default.removeItem(at: url) }
                    return
                }
                state.rows.append(ShareRow(title: staged.name, staged: staged,
                                           error: staged.oversize ? "超过 20 MB，无法上传" : nil))
            case .failure(let error):
                state.rows.append(ShareRow(title: provider.suggestedName ?? "未命名文件", staged: nil,
                                           error: (error as? FileFlowError)?.message ?? "无法读取文件"))
            }
        }
    }

    private func confirm() {
        guard state.canAdd, !finished else { return }
        state.saving = true
        var committed: [String] = []
        do {
            for row in state.rows {
                guard let staged = row.staged else { continue }
                let item = try InboxStore.commit(staged, serverId: state.selectedServer, sessionId: state.selectedSession, keepStaged: true)
                committed.append(item.id)
            }
            guard !committed.isEmpty, let url = buildAttachURL(ids: committed) else {
                throw FileFlowError(message: "没有可添加的文件")
            }
            cleanupStaged()
            openHostApp(url: url)
            finishSuccess()
        } catch {
            for id in committed { try? InboxStore.remove(id) }
            state.saving = false
            state.error = (error as? FileFlowError)?.message ?? "添加失败，请重试。"
        }
    }

    private func buildAttachURL(ids: [String]) -> URL? {
        var components = URLComponents()
        components.scheme = "codeg"
        components.host = "attach"
        var items = [URLQueryItem(name: "ids", value: ids.joined(separator: ","))]
        if let serverId = state.selectedServer {
            items.append(URLQueryItem(name: "serverId", value: serverId))
        }
        if let sessionId = state.selectedSession {
            items.append(URLQueryItem(name: "sessionId", value: sessionId))
        }
        components.queryItems = items
        return components.url
    }

    private func openHostApp(url: URL) {
        let selector = NSSelectorFromString("openURL:")
        var responder: UIResponder? = self
        while let current = responder {
            if current.responds(to: selector) {
                _ = current.perform(selector, with: url)
                return
            }
            responder = current.next
        }
    }

    private func cancel() {
        guard !finished, !state.saving else { return }
        cleanupStaged()
        finished = true
        extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }

    private func finishSuccess() {
        guard !finished else { return }
        finished = true
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    private func cleanupStaged() {
        for row in state.rows {
            if let url = row.staged?.fileURL {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}

private final class SharePreview: NSObject, QLPreviewItem {
    let previewItemURL: URL?
    let previewItemTitle: String?
    init(url: URL, title: String) { previewItemURL = url; previewItemTitle = title }
}

private struct ShareRow: Identifiable {
    let id = UUID()
    let title: String
    let staged: StagedPayload?
    let error: String?

    var detail: String {
        if let error { return error }
        guard let staged else { return "无法读取" }
        let ext = (title as NSString).pathExtension.uppercased()
        let type = staged.kind == .url ? "链接" : staged.kind == .text ? "文本" : ext.isEmpty ? "文件" : ext
        return type + " · " + ByteCountFormatter.string(fromByteCount: staged.size, countStyle: .file)
    }

    var icon: String {
        if error != nil { return "exclamationmark.triangle" }
        if staged?.kind == .url { return "link" }
        let mime = staged?.mime ?? ""
        if mime.hasPrefix("video/") { return "film" }
        if mime.hasPrefix("image/") { return "photo" }
        if mime == "application/pdf" { return "doc.richtext" }
        return "doc.text"
    }
}

@MainActor
private final class ShareState: ObservableObject {
    @Published var servers: [CachedServer] = []
    @Published var sessions: [CachedSession] = []
    @Published var selectedServer: String?
    @Published var selectedSession: String?
    @Published var rows: [ShareRow] = []
    @Published var loaded = false
    @Published var saving = false
    @Published var error: String?
    let hasContainer = CodegShared.containerURL() != nil

    func selectServer(_ id: String?) {
        guard selectedServer != id else { return }
        selectedServer = id
        selectedSession = nil
        sessions = id.map { ServerDirectory.sessions(for: $0) } ?? []
    }

    var canAdd: Bool {
        loaded && !saving && hasContainer && selectedServer != nil && !rows.isEmpty && rows.allSatisfy { $0.error == nil && $0.staged != nil }
    }

    var warning: String? {
        if !hasContainer { return "共享容器不可用，请从文件 App 选择“用 Codeg 打开”。" }
        if servers.isEmpty { return "请先打开 Codeg 并连接服务端，再重新分享。" }
        if let error { return error }
        if loaded && rows.isEmpty { return "没有可添加的内容。" }
        if rows.contains(where: { $0.error != nil }) { return "请移除无法上传的项目后再添加。" }
        return nil
    }
}

private struct ShareSheet: View {
    @ObservedObject var state: ShareState
    let cancel: () -> Void
    let confirm: () -> Void
    let preview: (ShareRow) -> Void
    private let accent = Color(red: 0.93, green: 0.48, blue: 0.28)

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("分享到 Codeg").font(.headline)
                HStack {
                    Button(action: cancel) {
                        Image(systemName: "xmark").font(.body.weight(.medium)).foregroundStyle(.primary)
                            .frame(width: 34, height: 34).background(Color(uiColor: .tertiarySystemFill), in: Circle())
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("取消")
                    Spacer()
                    Button(action: confirm) {
                        Text(state.saving ? "正在添加" : "添加").font(.subheadline.bold())
                            .padding(.horizontal, 17).frame(minHeight: 34)
                            .foregroundStyle(state.canAdd ? Color.black : Color.secondary)
                            .background(state.canAdd ? accent : Color(uiColor: .tertiarySystemFill), in: Capsule())
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(!state.canAdd).accessibilityLabel("添加到输入框")
                }
            }.padding(.horizontal, 16).padding(.vertical, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("添加到").font(.title2.bold()).padding(.bottom, 12)
                    VStack(spacing: 0) {
                        Menu {
                            ForEach(state.servers, id: \.id) { server in
                                Button { state.selectServer(server.id) } label: {
                                    if server.id == state.selectedServer { Label(server.name, systemImage: "checkmark") }
                                    else { Text(verbatim: server.name) }
                                }
                            }
                        } label: {
                            destination("服务端", icon: "server.rack", value: state.servers.first { $0.id == state.selectedServer }?.name ?? "暂无服务端")
                        }.disabled(state.servers.isEmpty)
                        Divider().padding(.leading, 55)
                        Menu {
                            Button { state.selectedSession = nil } label: {
                                if state.selectedSession == nil { Label("当前输入框", systemImage: "checkmark") }
                                else { Text("当前输入框") }
                            }
                            ForEach(state.sessions, id: \.id) { session in
                                Button { state.selectedSession = session.id } label: {
                                    Label(session.name, systemImage: state.selectedSession == session.id ? "checkmark" : session.id.hasPrefix("pa:") ? "person.crop.circle" : "bubble.left")
                                }
                            }
                        } label: {
                            destination("会话", icon: "bubble.left.and.bubble.right", value: state.sessions.first { $0.id == state.selectedSession }?.name ?? "当前输入框")
                        }.disabled(state.selectedServer == nil)
                    }
                    .buttonStyle(.plain).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                    Text("回到 Codeg 后，可补充文字再发送。")
                        .font(.footnote).foregroundStyle(.secondary).padding(.top, 9).padding(.horizontal, 4)
                    if let warning = state.warning {
                        Text(warning).font(.footnote).foregroundStyle(.red).padding(.top, 10)
                    }
                    HStack {
                        Text("待分享文件").font(.headline)
                        Spacer()
                        if !state.loaded { ProgressView().controlSize(.small) }
                        else {
                            let size = state.rows.reduce(Int64(0)) { $0 + ($1.staged?.size ?? 0) }
                            Text("\(state.rows.count) 项 · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))")
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }.padding(.top, 28).padding(.bottom, 12)
                    LazyVStack(spacing: 0) {
                        ForEach(state.rows) { row in
                            HStack(spacing: 0) {
                                Button { preview(row) } label: {
                                    HStack(spacing: 12) {
                                        FileThumbnail(row: row)
                                        VStack(alignment: .leading, spacing: 5) {
                                            Text(verbatim: row.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                                                .lineLimit(2).truncationMode(.middle).multilineTextAlignment(.leading)
                                            Text(verbatim: row.detail).font(.caption).foregroundStyle(row.error == nil ? Color.secondary : Color.red)
                                        }.frame(maxWidth: .infinity, alignment: .leading)
                                        if row.error == nil { Image(systemName: "eye").font(.body).foregroundStyle(.secondary) }
                                    }.padding(.vertical, 12).padding(.horizontal, 14).contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(row.error != nil).accessibilityHint("轻点预览文件")
                                if row.error != nil || state.rows.count > 1 {
                                    Button {
                                        if let url = row.staged?.fileURL { try? FileManager.default.removeItem(at: url) }
                                        state.rows.removeAll { $0.id == row.id }
                                    } label: {
                                        Image(systemName: "minus.circle").foregroundStyle(.secondary).frame(width: 44, height: 44)
                                    }.buttonStyle(.plain).accessibilityLabel("移除\(row.title)")
                                }
                            }
                            if row.id != state.rows.last?.id { Divider().padding(.leading, 72) }
                        }
                    }.background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                }.padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 24)
            }.scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }

    private func destination(_ label: String, icon: String, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundStyle(accent).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: value).font(.body.weight(.semibold)).lineLimit(3).multilineTextAlignment(.leading)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.up.chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
        }.padding(.horizontal, 15).padding(.vertical, 13).contentShape(Rectangle())
    }
}

private struct FileThumbnail: View {
    let row: ShareRow
    @State private var image: UIImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        ZStack {
            Color(uiColor: .tertiarySystemFill)
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else { Image(systemName: row.icon).font(.title2).foregroundStyle(row.error == nil ? Color.secondary : Color.red) }
        }
        .frame(width: 46, height: 56).clipShape(RoundedRectangle(cornerRadius: 7)).accessibilityHidden(true)
        .task(id: row.id) {
            guard let url = row.staged?.fileURL else { return }
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 46, height: 56), scale: scale, representationTypes: .thumbnail)
            let thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            if !Task.isCancelled { image = thumbnail?.uiImage }
        }
    }
}
