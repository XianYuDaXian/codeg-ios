import UIKit

/// Principal class of the Codeg share extension.
/// Commits shared files into the shared container and immediately launches Codeg
/// via `codeg://attach?...` so files attach straight into the active composer.
@MainActor
@objc(ShareViewController)
final class ShareViewController: UIViewController, UITableViewDataSource {
    private let header = UIStackView()
    private let cancelButton = UIButton(type: .system)
    private let sendButton = UIButton(type: .system)
    private let banner = UILabel()
    private let serverButton = UIButton(type: .system)
    private let sessionButton = UIButton(type: .system)
    private let table = UITableView(frame: .zero, style: .plain)
    private let spinner = UIActivityIndicatorView(style: .medium)

    private var rows: [ShareRow] = []
    private var servers: [CachedServer] = []
    private var sessions: [CachedSession] = []
    private var selectedServer: String?
    private var selectedSession: String?
    private var loaded = false
    private var saving = false
    private var finished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = CGSize(width: 0, height: 480)
        view.backgroundColor = .systemBackground
        configureChrome()
        layoutChrome()
        let state = ServerDirectory.load()
        servers = state.servers
        if let active = state.activeServerId, servers.contains(where: { CodegNames.sameID($0.id, active) }) {
            selectedServer = active
            sessions = ServerDirectory.sessions(for: active)
        } else if let first = servers.first {
            selectedServer = first.id
            sessions = ServerDirectory.sessions(for: first.id)
        }
        reloadMenus()
        spinner.startAnimating()
        Task { await loadInput() }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row")
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: "row")
        let row = rows[indexPath.row]
        cell.selectionStyle = .none
        cell.textLabel?.text = row.title
        cell.textLabel?.numberOfLines = 2
        cell.detailTextLabel?.text = row.detail
        cell.detailTextLabel?.numberOfLines = 2
        cell.detailTextLabel?.textColor = row.hardFailure ? .systemRed : .secondaryLabel
        return cell
    }

    private func configureChrome() {
        cancelButton.setTitle("取消", for: .normal)
        cancelButton.addAction(UIAction { [weak self] _ in self?.cancel() }, for: .touchUpInside)
        sendButton.setTitle("添加到对话框", for: .normal)
        sendButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        sendButton.addAction(UIAction { [weak self] _ in self?.confirm() }, for: .touchUpInside)
        sendButton.isEnabled = false

        let title = UILabel()
        title.text = "分享到 Codeg"
        title.font = .preferredFont(forTextStyle: .headline)
        title.textAlignment = .center

        header.axis = .horizontal
        header.alignment = .center
        header.addArrangedSubview(cancelButton)
        header.addArrangedSubview(title)
        header.addArrangedSubview(sendButton)
        cancelButton.setContentHuggingPriority(.required, for: .horizontal)
        sendButton.setContentHuggingPriority(.required, for: .horizontal)

        banner.font = .preferredFont(forTextStyle: .footnote)
        banner.textColor = .secondaryLabel
        banner.numberOfLines = 0
        banner.isHidden = true

        serverButton.showsMenuAsPrimaryAction = true
        serverButton.contentHorizontalAlignment = .leading
        sessionButton.showsMenuAsPrimaryAction = true
        sessionButton.contentHorizontalAlignment = .leading
        table.dataSource = self
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 56
        spinner.hidesWhenStopped = true
    }

    private func layoutChrome() {
        let stack = UIStackView(arrangedSubviews: [header, banner, serverButton, sessionButton, table])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        view.addSubview(spinner)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            header.heightAnchor.constraint(equalToConstant: 44),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }

    private func loadInput() async {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        var providers: [NSItemProvider] = []
        for item in items {
            providers.append(contentsOf: item.attachments ?? [])
        }
        guard providers.count <= CodegShared.maxShareItems else {
            loaded = true
            spinner.stopAnimating()
            show("一次最多接收 \(CodegShared.maxShareItems) 个项目", hard: true)
            return
        }
        var built: [ShareRow] = []
        for provider in providers {
            let result = await ProviderLoad.load(provider)
            switch result {
            case .success(let staged):
                built.append(row(for: staged))
            case .failure(let error):
                let message = (error as? FileFlowError)?.message ?? "无法读取"
                let skipped = message.contains("已跳过")
                let suggested = provider.suggestedName.map { CodegNames.fileName($0, fallback: "未命名") } ?? "未命名"
                built.append(ShareRow(
                    title: suggested,
                    detail: message,
                    staged: nil,
                    hardFailure: !skipped
                ))
            }
        }
        rows = built
        loaded = true
        spinner.stopAnimating()
        table.reloadData()
        updateChrome()
    }

    private func row(for staged: StagedPayload) -> ShareRow {
        let size = ByteCountFormatter.string(fromByteCount: staged.size, countStyle: .file)
        var detail = size
        if staged.oversize {
            detail = "\(size) · 超过 20MB，无法上传"
        } else if staged.kind == .url {
            detail = "链接"
        } else if staged.kind == .text {
            detail = "文本 · \(size)"
        }
        return ShareRow(title: staged.name, detail: detail, staged: staged, hardFailure: false)
    }

    private func reloadMenus() {
        if let server = selectedServer {
            sessions = ServerDirectory.sessions(for: server)
            if let selected = selectedSession, !sessions.contains(where: { CodegNames.sameID($0.id, selected) }) {
                selectedSession = nil
            }
        } else {
            sessions = []
            selectedSession = nil
        }
        serverButton.menu = serverMenu()
        sessionButton.menu = sessionMenu()
        let serverTitle = selectedServer.flatMap { id in
            servers.first { CodegNames.sameID($0.id, id) }?.name
        }
        serverButton.setTitle(serverTitle.map { "服务器：\($0)" } ?? "服务器：当前活跃服务器", for: .normal)
        sessionButton.isEnabled = selectedServer != nil
        let sessionTitle = selectedSession.flatMap { id in
            sessions.first { CodegNames.sameID($0.id, id) }?.name
        }
        sessionButton.setTitle(sessionTitle.map { "目标会话：\($0)" } ?? "目标会话：当前对话框（直贴附件）", for: .normal)
        updateChrome()
    }

    private func serverMenu() -> UIMenu {
        var actions = [UIAction(title: "当前活跃服务器", state: selectedServer == nil ? .on : .off) { [weak self] _ in
            self?.selectedServer = nil
            self?.selectedSession = nil
            self?.reloadMenus()
        }]
        for server in servers {
            let selected = selectedServer.map { CodegNames.sameID($0, server.id) } ?? false
            actions.append(UIAction(title: server.name, state: selected ? .on : .off) { [weak self] _ in
                self?.selectedServer = server.id
                self?.selectedSession = nil
                self?.reloadMenus()
            })
        }
        return UIMenu(title: "选择服务器", children: actions)
    }

    private func sessionMenu() -> UIMenu {
        var actions = [UIAction(title: "当前对话框（直贴附件）", state: selectedSession == nil ? .on : .off) { [weak self] _ in
            self?.selectedSession = nil
            self?.reloadMenus()
        }]
        for session in sessions {
            let selected = selectedSession.map { CodegNames.sameID($0, session.id) } ?? false
            actions.append(UIAction(title: session.name, state: selected ? .on : .off) { [weak self] _ in
                self?.selectedSession = session.id
                self?.reloadMenus()
            })
        }
        return UIMenu(title: "目标会话", children: actions)
    }

    private func updateChrome() {
        let containerOK = CodegShared.containerURL() != nil
        let hard = rows.contains(where: \.hardFailure)
        let saveable = rows.contains { $0.staged != nil }
        sendButton.isEnabled = loaded && containerOK && !hard && saveable && !saving
        if !containerOK {
            show("共享容器不可用。如使用自签安装，可直接使用系统「用 Codeg 打开」将文件直传到输入框。", hard: true)
        } else if !loaded {
            banner.isHidden = true
        } else if hard {
            show("部分内容未能读取，本次未发送。", hard: true)
        } else if rows.isEmpty {
            show("没有收到可添加的文件。", hard: true)
        } else {
            show("点击「添加到对话框」将自动跳回 Codeg 并直接粘贴为附件。", hard: false)
        }
    }

    private func show(_ text: String, hard: Bool) {
        banner.text = text
        banner.textColor = hard ? .systemRed : .secondaryLabel
        banner.isHidden = false
    }

    private func confirm() {
        guard !saving, !finished else { return }
        guard CodegShared.containerURL() != nil else {
            updateChrome()
            return
        }
        saving = true
        sendButton.isEnabled = false
        var committed: [String] = []
        do {
            for row in rows {
                guard let staged = row.staged else { continue }
                let item = try InboxStore.commit(
                    staged,
                    serverId: selectedServer,
                    sessionId: selectedServer == nil ? nil : selectedSession
                )
                guard InboxStore.verify(item.id) else {
                    throw FileFlowError(message: "保存校验失败")
                }
                committed.append(item.id)
            }
            guard !committed.isEmpty else {
                throw FileFlowError(message: "没有可添加的文件")
            }
            if let attachURL = buildAttachURL(ids: committed) {
                openHostApp(url: attachURL)
            }
            finishSuccess()
        } catch {
            for id in committed {
                try? InboxStore.remove(id)
            }
            saving = false
            show((error as? FileFlowError)?.message ?? "添加失败", hard: true)
            updateChrome()
        }
    }

    private func buildAttachURL(ids: [String]) -> URL? {
        var components = URLComponents()
        components.scheme = "codeg"
        components.host = "attach"
        var items = [URLQueryItem(name: "ids", value: ids.joined(separator: ","))]
        if let serverId = selectedServer {
            items.append(URLQueryItem(name: "serverId", value: serverId))
        }
        if let sessionId = selectedSession {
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
        guard !finished, !saving else { return }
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
        for row in rows {
            if let url = row.staged?.fileURL {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}

private struct ShareRow {
    var title: String
    var detail: String
    var staged: StagedPayload?
    var hardFailure: Bool
}
