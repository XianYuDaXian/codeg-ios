import AVKit
import Foundation
import PhotosUI
import QuickLook
import UIKit
import UniformTypeIdentifiers

/// `NativeEmit` is declared by the app shell. Events: `files.items`, `files.imported`, `error`.
@MainActor
final class FileCoordinator: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate, UIAdaptivePresentationControllerDelegate {
    private let emit: NativeEmit
    weak var presenter: UIViewController?
    /// Shell stores the latest upload token against this server. Tokens are not persisted by the inbox.
    var onCredential: ((String, String) -> Void)?
    /// Fired only when Open In should move a staged file to another configured server.
    var onImportTarget: ((UUID, StagedPayload) -> Void)?
    var sessionLabel: String?

    private var currentServer: String?

    func bind(_ payload: [String: Any]) {
        currentServer = payload["serverId"] as? String
        ServerDirectory.setActiveServer(currentServer)
    }

    /// Accepts a file the shell already copied while switching servers.
    func receiveStaged(_ staged: StagedPayload) {
        guard let server = currentServer else { return }
        do {
            _ = try InboxStore.commit(staged, serverId: server, sessionId: nil)
            emitItems("open")
        } catch { fail("open", error) }
    }

    static func deleteInbox(_ id: UUID) {
        for item in InboxStore.list() where CodegNames.sameID(item.serverId ?? "", id.uuidString) {
            try? InboxStore.remove(item.id)
        }
    }

    private var generation: UInt = 0
    private var pins: [String: CodegOrigin] = [:]
    private var importing = Set<String>()
    private var transport = ControlledSession()
    private var previewItem: LocalPreviewItem?
    private var presentedPreview: UIViewController?
    private var player: AVPlayer?
    private var interaction: UIDocumentInteractionController?
    private var documentRelay: DocumentRelay?
    private var photoRelay: PhotoRelay?
    private let previewCap: Int64 = 256 * 1024 * 1024

    init(emit: @escaping NativeEmit) {
        self.emit = emit
        super.init()
    }

    func handle(_ type: String, id: String, payload: [String: Any]) {
        switch type {
        case "files.session":
            guard let server = currentServer, let session = payload["sessionId"] as? String else { return }
            sessionLabel = session
            ServerDirectory.remember(sessionID: session, name: session, serverID: server)
        case "files.list":
            _ = try? pin(payload)
            emitItems(id)
        case "files.pick":
            startPick(id, payload)
        case "files.import":
            startImport(id, payload)
        case "files.ack":
            acknowledge(id, payload)
        case "files.preview":
            startPreview(id, payload)
        default:
            break
        }
    }

    func reset() {
        generation &+= 1
        importing.removeAll()
        pins.removeAll()
        transport.invalidate()
        transport = ControlledSession()
        previewItem = nil
        player?.pause()
        player = nil
        interaction = nil
        presentedPreview?.dismiss(animated: false)
        presentedPreview = nil
        sweepPreview(olderThan: 0)
    }

    func open(_ url: URL) {
        guard url.isFileURL else { return }
        if InboxStore.isManagedFile(url) {
            emitItems("open")
            return
        }
        let token = generation
        Task { @MainActor in
            guard token == self.generation else { return }
            do {
                let staged = try await CodegStaging.stageFile(url, suggestedName: url.lastPathComponent, uti: nil)
                guard token == self.generation else { return }
                let serverID = ServerDirectory.load().activeServerId
                if let serverID, ServerDirectory.load().servers.count > 1 {
                    let target = await self.confirmOpenTarget(fileName: staged.name, serverID: serverID)
                    guard token == self.generation else { return }
                    if let target, !CodegNames.sameID(target, serverID) {
                        if let uuid = UUID(uuidString: target) {
                            self.onImportTarget?(uuid, staged)
                        }
                        return
                    }
                    if target == nil {
                        if let file = staged.fileURL { try? FileManager.default.removeItem(at: file) }
                        return
                    }
                }
                _ = try InboxStore.commit(staged, serverId: serverID, sessionId: nil)
                self.emitItems("open")
            } catch {
                guard token == self.generation else { return }
                self.fail("open", error)
            }
        }
    }

    private func confirmOpenTarget(fileName: String, serverID: String) async -> String? {
        let servers = ServerDirectory.load().servers
        guard servers.count > 1, let host = try? host() else { return serverID }
        let name = servers.first { CodegNames.sameID($0.id, serverID) }?.name ?? serverID
        let session = sessionLabel.map { "会话 \($0)。" } ?? "还没有记下会话。"
        return await withCheckedContinuation { continuation in
            let once = Once()
            let alert = UIAlertController(title: "导入到「\(name)」？", message: "\(session)\n\(fileName)", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "导入", style: .default) { _ in
                once.run { continuation.resume(returning: serverID) }
            })
            alert.addAction(UIAlertAction(title: "其他服务器", style: .default) { [weak self] _ in
                self?.presentOtherServer(from: host, servers: servers) { selected in
                    once.run { continuation.resume(returning: selected) }
                }
            })
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
                once.run { continuation.resume(returning: nil) }
            })
            host.present(alert, animated: true)
        }
    }

    private func presentOtherServer(from host: UIViewController, servers: [CachedServer], done: @escaping (String?) -> Void) {
        let sheet = UIAlertController(title: "选择服务器", message: nil, preferredStyle: .actionSheet)
        for server in servers {
            sheet.addAction(UIAlertAction(title: server.name, style: .default) { _ in
                done(server.id)
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in done(nil) })
        configurePopover(sheet, on: host)
        host.present(sheet, animated: true)
    }

    func activate() {
        InboxStore.sweepPartials()
        sweepPreview(olderThan: 3600)
        emitItems("activate")
    }

    func publishServers(_ servers: [[String: String]]) {
        ServerDirectory.publish(servers: servers)
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
        previewItem == nil ? 0 : 1
    }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        previewItem ?? LocalPreviewItem(url: URL(fileURLWithPath: "/"), title: "")
    }

    nonisolated func previewControllerDidDismiss(_ controller: QLPreviewController) {
        let identifier = ObjectIdentifier(controller)
        Task { @MainActor [weak self] in
            guard let self, let preview = self.presentedPreview, ObjectIdentifier(preview) == identifier else { return }
            self.presentedPreview = nil
            self.previewItem = nil
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard presentationController.presentedViewController === presentedPreview else { return }
        player?.pause()
        player = nil
        presentedPreview = nil
        previewItem = nil
    }

    private func startPick(_ id: String, _ payload: [String: Any]) {
        do {
            let bound = try pin(payload)
            let sessionID = try optionalSession(payload)
            let source = payload["source"] as? String
            if source == "photo" {
                presentPhotos(id: id, serverID: bound.serverID, sessionID: sessionID)
            } else if source == "file" {
                presentDocuments(id: id, serverID: bound.serverID, sessionID: sessionID)
            } else {
                presentPickSheet(id: id, serverID: bound.serverID, sessionID: sessionID)
            }
        } catch {
            fail(id, error)
        }
    }

    private func presentPickSheet(id: String, serverID: String, sessionID: String?) {
        do {
            let host = try host()
            let sheet = UIAlertController(title: "添加文件", message: nil, preferredStyle: .actionSheet)
            sheet.addAction(UIAlertAction(title: "文件", style: .default) { [weak self] _ in
                self?.presentDocuments(id: id, serverID: serverID, sessionID: sessionID)
            })
            sheet.addAction(UIAlertAction(title: "照片和视频", style: .default) { [weak self] _ in
                self?.presentPhotos(id: id, serverID: serverID, sessionID: sessionID)
            })
            sheet.addAction(UIAlertAction(title: "取消", style: .cancel) { [weak self] _ in
                self?.fail(id, FileFlowError(message: "已取消"))
            })
            configurePopover(sheet, on: host)
            host.present(sheet, animated: true)
        } catch {
            fail(id, error)
        }
    }

    private func presentDocuments(id: String, serverID: String, sessionID: String?) {
        do {
            let host = try host()
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
            picker.allowsMultipleSelection = true
            picker.shouldShowFileExtensions = true
            let relay = DocumentRelay()
            relay.onPick = { [weak self] urls in
                self?.ingest(urls: urls, serverID: serverID, sessionID: sessionID, requestID: id)
            }
            relay.onCancel = { [weak self] in
                self?.fail(id, FileFlowError(message: "已取消"))
            }
            documentRelay = relay
            picker.delegate = relay
            host.present(picker, animated: true)
        } catch {
            fail(id, error)
        }
    }

    private func presentPhotos(id: String, serverID: String, sessionID: String?) {
        do {
            let host = try host()
            var config = PHPickerConfiguration()
            config.selectionLimit = 10
            config.filter = .any(of: [.images, .videos])
            config.preferredAssetRepresentationMode = .automatic
            let picker = PHPickerViewController(configuration: config)
            let relay = PhotoRelay()
            relay.onFinish = { [weak self] results in
                guard let self else { return }
                if results.isEmpty {
                    self.fail(id, FileFlowError(message: "已取消"))
                    return
                }
                let token = self.generation
                Task { @MainActor in
                    var failed = false
                    for result in results {
                        guard token == self.generation else { return }
                        let loaded = await ProviderLoad.load(result.itemProvider)
                        switch loaded {
                        case .success(let staged):
                            do {
                                _ = try InboxStore.commit(staged, serverId: serverID, sessionId: sessionID)
                            } catch {
                                failed = true
                            }
                        case .failure:
                            failed = true
                        }
                    }
                    guard token == self.generation else { return }
                    if failed && InboxStore.list().isEmpty {
                        self.fail(id, FileFlowError(message: "未能保存所选照片"))
                    } else {
                        self.emitItems(id)
                        if failed {
                            self.fail(id, FileFlowError(message: "部分照片未能保存"))
                        }
                    }
                }
            }
            photoRelay = relay
            picker.delegate = relay
            host.present(picker, animated: true)
        } catch {
            fail(id, error)
        }
    }

    private func ingest(urls: [URL], serverID: String?, sessionID: String?, requestID: String) {
        guard urls.count <= 20 else {
            fail(requestID, FileFlowError(message: "一次最多选择 20 个文件"))
            return
        }
        let token = generation
        Task { @MainActor in
            var failed = false
            var saved = 0
            for url in urls {
                guard token == self.generation else { return }
                do {
                    let staged = try await CodegStaging.stageFile(url, suggestedName: url.lastPathComponent, uti: nil)
                    guard token == self.generation else { return }
                    _ = try InboxStore.commit(staged, serverId: serverID, sessionId: sessionID)
                    saved += 1
                } catch {
                    failed = true
                }
            }
            guard token == self.generation else { return }
            if saved == 0 {
                self.fail(requestID, FileFlowError(message: "未能保存所选文件"))
            } else {
                self.emitItems(requestID)
                if failed {
                    self.fail(requestID, FileFlowError(message: "部分文件未能保存"))
                }
            }
        }
    }

    private func startImport(_ id: String, _ payload: [String: Any]) {
        let token = generation
        Task { @MainActor in
            await self.importItem(id, payload, token: token)
        }
    }

    private func importItem(_ id: String, _ payload: [String: Any], token: UInt) async {
        do {
            let bound = try pin(payload)
            if let tokenText = payload["token"] as? String {
                onCredential?(bound.serverID, tokenText)
            }
            guard let rawID = payload["itemId"] as? String, CodegNames.isItemID(rawID) else {
                throw FileFlowError(message: "缺少文件编号")
            }
            guard !importing.contains(rawID) else {
                throw FileFlowError(message: "该文件正在导入")
            }
            importing.insert(rawID)
            defer { importing.remove(rawID) }
            guard InboxStore.item(rawID) != nil else {
                throw FileFlowError(message: "找不到该文件")
            }
            let sessionID = try optionalSession(payload)
            var item = try InboxStore.claim(id: rawID, serverId: bound.serverID, sessionId: sessionID)
            guard token == generation else { return }
            if item.kind == .text || item.kind == .url {
                guard let text = item.text, !text.isEmpty else {
                    throw FileFlowError(message: "文本内容丢失")
                }
                emit("files.imported", id, ["itemId": item.id, "text": text])
                return
            }
            if item.oversize {
                throw FileFlowError(message: "超过 20MB 上限，已留在收件箱")
            }
            if let attachment = item.attachment {
                emit("files.imported", id, ["itemId": item.id, "attachment": wireAttachment(attachment)])
                return
            }
            guard let blob = InboxStore.blobURL(item.id) else {
                throw FileFlowError(message: "文件内容丢失")
            }
            guard let tokenText = payload["token"] as? String else {
                throw FileFlowError(message: "缺少上传凭据")
            }
            guard let endpoint = bound.origin.endpoint("/api/upload_attachment") else {
                throw FileFlowError(message: "上传地址无效")
            }
            let mime = MultipartBody.safeMime(item.mime)
            let body = try MultipartBody.write(
                file: blob,
                fileName: item.name,
                mime: mime,
                sessionID: item.sessionId
            )
            defer { try? FileManager.default.removeItem(at: body.url) }
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.httpShouldHandleCookies = false
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(try authorization(tokenText), forHTTPHeaderField: "Authorization")
            request.setValue("multipart/form-data; boundary=\(body.boundary)", forHTTPHeaderField: "Content-Type")
            let outcome = try await transport.upload(request: request, file: body.url, maxBytes: 1_048_576)
            guard token == generation else { return }
            try throwIfHTTPFailed(outcome)
            let parsed = try parseUpload(outcome)
            item = try InboxStore.saveReceipt(id: item.id, attachment: parsed)
            if let session = item.sessionId {
                let name = (payload["sessionName"] as? String) ?? (payload["sessionTitle"] as? String) ?? session
                ServerDirectory.remember(sessionID: session, name: name, serverID: bound.serverID)
            }
            emit("files.imported", id, ["itemId": item.id, "attachment": wireAttachment(parsed)])
        } catch {
            guard token == generation else { return }
            fail(id, error)
        }
    }

    private func acknowledge(_ id: String, _ payload: [String: Any]) {
        do {
            let bound = try pin(payload)
            guard let itemID = payload["itemId"] as? String, CodegNames.isItemID(itemID) else {
                throw FileFlowError(message: "缺少文件编号")
            }
            guard let item = InboxStore.item(itemID) else {
                throw FileFlowError(message: "找不到该文件")
            }
            if let owner = item.serverId, !CodegNames.sameID(owner, bound.serverID) {
                throw FileFlowError(message: "该文件属于另一台服务器")
            }
            try InboxStore.remove(itemID)
            emitItems(id)
        } catch {
            fail(id, error)
        }
    }

    private func startPreview(_ id: String, _ payload: [String: Any]) {
        let token = generation
        Task { @MainActor in
            do {
                let bound = try self.pin(payload)
                if let tokenText = payload["token"] as? String {
                    self.onCredential?(bound.serverID, tokenText)
                }
                guard let path = payload["path"] as? String, !path.isEmpty, path.count <= 4096,
                      !path.contains("\n"), !path.contains("\r"), !path.contains("\0")
                else {
                    throw FileFlowError(message: "预览路径无效")
                }
                guard token == self.generation else { return }
                if let local = self.jailedFile(path) {
                    try self.presentLocal(local, title: local.lastPathComponent)
                    return
                }
                if self.looksRemotePath(path), payload["rootPath"] == nil {
                    throw FileFlowError(message: "远程预览需要当前工作区的 rootPath")
                }
                let file = try await self.downloadPreview(path: path, payload: payload, origin: bound.origin, tokenText: payload["token"] as? String)
                guard token == self.generation else { return }
                try self.presentLocal(file, title: file.lastPathComponent)
            } catch {
                guard token == self.generation else { return }
                self.fail(id, error, requestType: "files.preview")
            }
        }
    }

    private func downloadPreview(path: String, payload: [String: Any], origin: CodegOrigin, tokenText: String?) async throws -> URL {
        guard let tokenText else {
            throw FileFlowError(message: "缺少预览凭据")
        }
        let requestURL: URL
        var method = "GET"
        var body: Data?
        if let ticket = ticketURL(path: path, origin: origin) {
            requestURL = ticket
        } else if let root = payload["rootPath"] as? String, isWorkspaceRelative(path), isWorkspaceRoot(root),
                  let endpoint = origin.endpoint("/api/download_workspace_file") {
            requestURL = endpoint
            method = "POST"
            body = try JSONSerialization.data(withJSONObject: ["rootPath": root, "path": path])
        } else if let root = payload["rootPath"] as? String, isWorkspaceRoot(root),
                  let issued = try await issueTicket(path: path, origin: origin, tokenText: tokenText, root: root) {
            requestURL = issued
        } else {
            throw FileFlowError(message: "只能预览受控下载地址或本地收件箱文件")
        }
        var request = URLRequest(url: requestURL)
        request.httpMethod = method
        request.httpBody = body
        request.httpShouldHandleCookies = false
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue(try authorization(tokenText), forHTTPHeaderField: "Authorization")
        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let root = try previewRoot()
        let partial = root.appendingPathComponent("partial-\(UUID().uuidString)")
        do {
            let outcome = try await transport.data(request: request, maxBytes: previewCap, streamTo: partial)
            try throwIfHTTPFailed(outcome, file: partial)
            let size = try FileManager.default.attributesOfItem(atPath: partial.path)[.size] as? NSNumber
            guard let size, size.int64Value > 0 else {
                throw FileFlowError(message: "服务器返回了空文件")
            }
            let headerName = DispositionName.parse(outcome.response.value(forHTTPHeaderField: "Content-Disposition"))
            let name = headerName ?? hintName(path)
            let final = root.appendingPathComponent(UUID().uuidString.lowercased() + "-" + name)
            try FileManager.default.moveItem(at: partial, to: final)
            try CodegDisk.rejectSymlink(final)
            return final
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
    }

    private func presentLocal(_ url: URL, title: String) throws {
        let resolved = url.resolvingSymlinksInPath()
        guard jailedFile(resolved.path) != nil || isInsidePreview(resolved) else {
            throw FileFlowError(message: "拒绝预览受控目录之外的文件")
        }
        presentedPreview?.dismiss(animated: false)
        player?.pause()
        player = nil
        let host = try host()
        switch PreviewKind.classify(resolved) {
        case .quickLook:
            let item = LocalPreviewItem(url: resolved, title: title)
            previewItem = item
            let controller = QLPreviewController()
            controller.dataSource = self
            controller.delegate = self
            presentedPreview = controller
            host.present(controller, animated: true)
        case .player:
            let av = AVPlayer(url: resolved)
            let controller = AVPlayerViewController()
            controller.player = av
            controller.presentationController?.delegate = self
            presentedPreview = controller
            player = av
            host.present(controller, animated: true) {
                av.play()
            }
        case .handOff:
            presentHandoff(resolved, title: title, host: host)
        }
    }

    private func presentHandoff(_ url: URL, title: String, host: UIViewController) {
        let sheet = UIAlertController(title: title, message: "此格式不在应用内预览", preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "存储到“文件”", style: .default) { [weak self] _ in
            let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
            self?.presenter?.present(picker, animated: true)
        })
        sheet.addAction(UIAlertAction(title: "分享", style: .default) { [weak self] _ in
            guard let self, let host = try? self.host() else { return }
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            self.configurePopover(activity, on: host)
            host.present(activity, animated: true)
        })
        sheet.addAction(UIAlertAction(title: "用其他 App 打开", style: .default) { [weak self] _ in
            guard let self else { return }
            let controller = UIDocumentInteractionController(url: url)
            self.interaction = controller
            if !controller.presentOpenInMenu(from: host.view.bounds, in: host.view, animated: true) {
                self.fail("preview", FileFlowError(message: "没有可打开此格式的 App"))
            }
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        configurePopover(sheet, on: host)
        presentedPreview = sheet
        sheet.presentationController?.delegate = self
        host.present(sheet, animated: true)
    }

    private func pin(_ payload: [String: Any]) throws -> (serverID: String, origin: CodegOrigin) {
        guard let serverID = payload["serverId"] as? String, CodegNames.isServerID(serverID) else {
            throw FileFlowError(message: "缺少服务器")
        }
        guard let raw = payload["baseURL"] as? String else {
            throw FileFlowError(message: "缺少服务器地址")
        }
        let origin = try CodegOrigin.parse(raw)
        let key = serverID.lowercased()
        if let existing = pins[key], existing != origin {
            throw FileFlowError(message: "服务器地址与当前会话不一致")
        }
        pins[key] = origin
        ServerDirectory.setActiveServer(serverID)
        if let sessions = payload["sessions"] as? [[String: Any]] {
            ServerDirectory.replaceSessions(sessions, serverID: serverID)
        }
        return (serverID, origin)
    }

    private func optionalSession(_ payload: [String: Any]) throws -> String? {
        guard let raw = payload["sessionId"] as? String, !raw.isEmpty else { return nil }
        guard CodegNames.isSessionID(raw) else {
            throw FileFlowError(message: "会话编号无效")
        }
        return raw
    }

    private func authorization(_ token: String) throws -> String {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 8192,
              trimmed.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 })
        else {
            throw FileFlowError(message: "上传凭据无效")
        }
        return "Bearer \(trimmed)"
    }

    private func throwIfHTTPFailed(_ outcome: ControlledSession.Outcome, file: URL? = nil) throws {
        let status = outcome.response.statusCode
        guard (200 ..< 300).contains(status) else {
            let body = file.flatMap { prefix($0) } ?? outcome.data
            throw FileFlowError(message: failureMessage(status: status, body: body))
        }
        if let type = outcome.response.value(forHTTPHeaderField: "Content-Type")?.lowercased(), type.contains("text/html") {
            throw FileFlowError(message: "服务器返回了网页而不是文件数据")
        }
    }

    private func failureMessage(status: Int, body: Data) -> String {
        if status == 401 { return "登录已过期或未授权" }
        if status == 413 { return "文件超过服务器限制" }
        if (300 ..< 400).contains(status) { return "服务器返回了重定向，已拒绝" }
        if let message = jsonMessage(body) { return message }
        return "请求失败（HTTP \(status)）"
    }

    private func jsonMessage(_ data: Data) -> String? {
        guard data.count <= 8192,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = object["message"] as? String
        else { return nil }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 180, !trimmed.contains("<"), !trimmed.contains("\n") else { return nil }
        return trimmed
    }

    private func parseUpload(_ outcome: ControlledSession.Outcome) throws -> ImportedAttachment {
        guard let object = try? JSONSerialization.jsonObject(with: outcome.data) as? [String: Any],
              let path = object["path"] as? String, !path.isEmpty, path.count <= 4096,
              !path.contains("\n"), !path.contains("\r"),
              let name = object["name"] as? String, !name.isEmpty,
              let size = jsonInt(object["size"]), size >= 0
        else {
            throw FileFlowError(message: "服务器返回的上传结果不完整")
        }
        let mime = object["mimeType"] as? String
        return ImportedAttachment(path: path, name: name, size: size, mimeType: mime)
    }

    private func jsonInt(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let number = value as? Int64 { return number }
        if let number = value as? Int { return Int64(number) }
        return nil
    }

    private func wireAttachment(_ attachment: ImportedAttachment) -> [String: Any] {
        var row: [String: Any] = [
            "path": attachment.path,
            "name": attachment.name,
            "size": NSNumber(value: attachment.size),
        ]
        if let mime = attachment.mimeType { row["mimeType"] = mime }
        return row
    }

    private func issueTicket(path: String, origin: CodegOrigin, tokenText: String, root: String) async throws -> URL? {
        let relative = relativeWorkspacePath(path, root: root)
        guard !relative.isEmpty, isWorkspaceRelative(relative), let endpoint = origin.endpoint("/api/workspace_download_ticket") else {
            return nil
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(try authorization(tokenText), forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "rootPath": root,
            "path": relative,
            "kind": "file",
        ])
        let outcome = try await transport.data(request: request, maxBytes: 16_384, streamTo: nil)
        try throwIfHTTPFailed(outcome)
        guard let object = try? JSONSerialization.jsonObject(with: outcome.data) as? [String: Any],
              let raw = object["url"] as? String,
              let url = ticketURL(path: raw, origin: origin)
        else {
            throw FileFlowError(message: "服务器没有返回受控下载地址")
        }
        return url
    }

    private func looksRemotePath(_ path: String) -> Bool {
        path.hasPrefix("/") || path.hasPrefix("file:")
    }

    private func relativeWorkspacePath(_ path: String, root: String) -> String {
        let original = path.hasPrefix("file:") ? (URL(string: path)?.path ?? path) : path
        let file = original.replacingOccurrences(of: "\\", with: "/")
        let directory = root.replacingOccurrences(of: "\\", with: "/")
        let normalizedRoot = directory.hasSuffix("/") ? String(directory.dropLast()) : directory
        if file == normalizedRoot { return "" }
        if file.hasPrefix(normalizedRoot + "/") {
            return String(file.dropFirst(normalizedRoot.count + 1))
        }
        return file
    }

    private func ticketURL(path: String, origin: CodegOrigin) -> URL? {
        let relative: String
        if path.hasPrefix("https://") || path.hasPrefix("http://") {
            guard let url = URL(string: path), origin.matches(url), url.query == nil, url.fragment == nil else { return nil }
            relative = url.path
        } else if path.hasPrefix("/api/workspace_download/") {
            relative = path
        } else {
            return nil
        }
        let prefix = "/api/workspace_download/"
        guard let range = relative.range(of: prefix) else { return nil }
        let ticket = String(relative[range.upperBound...])
        guard ticket.count == 32, ticket.allSatisfy(\.isHexDigit) else { return nil }
        return origin.endpoint(prefix + ticket)
    }

    private func isWorkspaceRelative(_ path: String) -> Bool {
        !path.isEmpty && path.count <= 2048 && !path.hasPrefix("/") && !path.hasPrefix("http")
            && !path.contains("..") && !path.contains("\\") && !path.contains(":")
    }

    private func isWorkspaceRoot(_ path: String) -> Bool {
        !path.isEmpty && path.count <= 4096 && !path.contains("\n") && !path.contains("\r") && !path.contains("\0")
    }

    private func hintName(_ path: String) -> String {
        let last = URL(fileURLWithPath: path).lastPathComponent
        guard last.contains("."), !(last.count == 32 && last.allSatisfy(\.isHexDigit)) else { return "file" }
        return CodegNames.fileName(last)
    }

    private func jailedFile(_ path: String) -> URL? {
        let url: URL
        if path.hasPrefix("file:") {
            guard let parsed = URL(string: path), parsed.isFileURL else { return nil }
            url = parsed
        } else if path.hasPrefix("/") {
            url = URL(fileURLWithPath: path)
        } else {
            return nil
        }
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return nil
        }
        if InboxStore.isManagedFile(resolved) || isInsidePreview(resolved) {
            return resolved
        }
        return nil
    }

    private func isInsidePreview(_ url: URL) -> Bool {
        guard let root = try? previewRoot() else { return false }
        let file = url.resolvingSymlinksInPath().standardizedFileURL.path
        var base = root.resolvingSymlinksInPath().standardizedFileURL.path
        if !base.hasSuffix("/") { base += "/" }
        return file.hasPrefix(base)
    }

    private func previewRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("codeg-preview", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try CodegDisk.rejectSymlink(url)
        return url
    }

    private func sweepPreview(olderThan seconds: TimeInterval) {
        guard let root = try? previewRoot(),
              let files = try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
              )
        else { return }
        let cutoff = Date().addingTimeInterval(-seconds)
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < cutoff {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func prefix(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: 4096)
    }

    private func emitItems(_ id: String) {
        guard let currentServer else { return }
        let items = InboxStore.list().filter { item in
            item.serverId.map { CodegNames.sameID($0, currentServer) } ?? true
        }.map { item -> [String: Any] in
            var row: [String: Any] = [
                "id": item.id,
                "name": item.name,
                "size": NSNumber(value: item.size),
            ]
            if let serverID = item.serverId { row["serverId"] = serverID }
            if let sessionID = item.sessionId { row["sessionId"] = sessionID }
            return row
        }
        emit("files.items", id, ["items": items])
    }

    private func fail(_ id: String, _ error: Error, requestType: String = "files") {
        let text: String
        if let flow = error as? FileFlowError {
            text = flow.message
        } else {
            text = "无法完成文件操作"
        }
        emit("error", id, ["message": text, "requestType": requestType])
    }

    private func host() throws -> UIViewController {
        guard var current = presenter else {
            throw FileFlowError(message: "无法显示系统界面")
        }
        while let next = current.presentedViewController, !next.isBeingDismissed {
            current = next
        }
        return current
    }

    private func configurePopover(_ controller: UIViewController, on host: UIViewController) {
        guard let popover = controller.popoverPresentationController else { return }
        popover.sourceView = host.view
        popover.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.midY, width: 1, height: 1)
        popover.permittedArrowDirections = []
    }
}

private final class LocalPreviewItem: NSObject, QLPreviewItem {
    let url: URL
    let title: String
    init(url: URL, title: String) {
        self.url = url
        self.title = title
    }
    var previewItemURL: URL? { url }
    var previewItemTitle: String? { title }
}

private enum PreviewKind {
    case quickLook
    case player
    case handOff

    static func classify(_ url: URL) -> PreviewKind {
        let type = UTType(filenameExtension: url.pathExtension) ?? .data
        if type.conforms(to: .html) || type.conforms(to: .xml) || type.conforms(to: .svg) {
            return .handOff
        }
        if type.conforms(to: .movie) || type.conforms(to: .audio) || type.conforms(to: .mpeg4Audio) {
            return .player
        }
        if type.conforms(to: .image) || type.conforms(to: .pdf) || type.conforms(to: .text) || isOffice(type) {
            return .quickLook
        }
        return .handOff
    }

    private static func isOffice(_ type: UTType) -> Bool {
        let names = [
            "com.microsoft.word.doc",
            "org.openxmlformats.wordprocessingml.document",
            "com.microsoft.excel.xls",
            "org.openxmlformats.spreadsheetml.sheet",
            "com.microsoft.powerpoint.ppt",
            "org.openxmlformats.presentationml.presentation",
            "org.oasis-opendocument.text",
            "org.oasis-opendocument.spreadsheet",
            "org.oasis-opendocument.presentation",
            "com.apple.iwork.pages.pages",
            "com.apple.iwork.numbers.numbers",
            "com.apple.iwork.keynote.keynote",
            "public.presentation",
            "public.spreadsheet",
        ]
        return names.contains(type.identifier) || names.contains { identifier in
            guard let office = UTType(identifier) else { return false }
            return type.conforms(to: office)
        }
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        let should = !done
        done = true
        lock.unlock()
        if should { body() }
    }
}

private final class DocumentRelay: NSObject, UIDocumentPickerDelegate {
    var onPick: (([URL]) -> Void)?
    var onCancel: (() -> Void)?

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        onPick?(urls)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        onCancel?()
    }
}

private final class PhotoRelay: NSObject, PHPickerViewControllerDelegate {
    var onFinish: (([PHPickerResult]) -> Void)?

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true) {
            self.onFinish?(results)
        }
    }
}
