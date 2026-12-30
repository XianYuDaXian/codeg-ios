import ActivityKit
import SwiftUI

struct IslandScript: Decodable {
    struct Step: Decodable {
        enum Action: String, Decodable { case think, command, reply, complete }
        let action: Action
        let text: String
        let seconds: Int
        let alert: Bool?
        let suggestion: String?
    }
    let agent: String
    let title: String
    let steps: [Step]
    var style: CodegActivityAttributes.LabStyle? = nil

    static func parse(_ data: Data) throws -> Self {
        guard data.count <= 65536 else { throw CocoaError(.fileReadTooLarge) }
        let script = try JSONDecoder().decode(Self.self, from: data)
        guard (1...60).contains(script.steps.count), script.agent.utf8.count <= 48,
              script.title.utf8.count <= 150, script.steps.allSatisfy({
                  (1...120).contains($0.seconds) && $0.text.utf8.count <= 600 && ($0.suggestion?.utf8.count ?? 0) <= 300
              }) else { throw CocoaError(.fileReadCorruptFile) }
        return script
    }

    static let demo = IslandScript(agent: "grok", title: "灵动岛刷新测试", steps: [
        .init(action: .think, text: "正在分析工作区", seconds: 6, alert: false, suggestion: nil),
        .init(action: .command, text: "核对文件与目录", seconds: 6, alert: true, suggestion: nil),
        .init(action: .think, text: "检查构建配置", seconds: 3, alert: false, suggestion: nil),
        .init(action: .command, text: "读取项目版本号", seconds: 3, alert: false, suggestion: nil),
        .init(action: .command, text: "验证主程序和两个扩展", seconds: 3, alert: false, suggestion: nil),
        .init(action: .think, text: "比对安装包内容", seconds: 3, alert: false, suggestion: nil),
        .init(action: .command, text: "核对文件校验值", seconds: 3, alert: false, suggestion: nil),
        .init(action: .reply, text: "正在汇总测试结果", seconds: 6, alert: false, suggestion: nil),
        .init(action: .complete, text: "已完成刷新测试", seconds: 20, alert: true, suggestion: "查看测试记录")
    ])

    func frame(_ index: Int, start: Date, revision: Int) -> CodegActivityAttributes.ContentState {
        let step = steps[index]
        let complete = step.action == .complete
        let labels: [Step.Action: String] = [.think: "正在思考", .command: "执行命令", .reply: "正在回复", .complete: "已完成"]
        var state = CodegActivityAttributes.ContentState(turnId: "lab", activityState: complete ? "completed" : "running",
                     startedAt: start.timeIntervalSince1970 * 1000, updatedAt: Date().timeIntervalSince1970 * 1000,
                     sessionTitle: "\(revision).\(index + 1) · \(title)", agentName: agent.capitalized,
                     phaseLabel: labels[step.action] ?? "", summaryText: step.action == .command ? "" : step.text,
                     agentType: agent, commandDescription: step.action == .command ? step.text : nil,
                     promptSuggestion: complete ? step.suggestion : nil)
        if !complete {
            let rows = steps.indices.prefix(index + 1).suffix(IslandStep.limit).map { i in
                let label = steps[i].action == .think ? "思考" : (steps[i].action == .command ? "命令" : "回复")
                return IslandStep(id: i, label: label, text: steps[i].text)
            }
            state.detail = IslandDetail(steps: rows)
        }
        state.labStyle = style
        return state
    }
}

@MainActor
final class IslandLab: ObservableObject {
    static let shared = IslandLab()
    @Published private(set) var running = false
    @Published private(set) var status = "未开始"
    @Published private(set) var issue: String?
    @Published private(set) var readback = ""
    @Published private(set) var backgroundFrame = ""
    @Published private(set) var widgetStatus = ""
    private var delivery: ActivityDelivery?
    private var lifecycle: Task<Void, Never>?
    private var probe: Task<Void, Never>?
    private var activity: Activity<CodegActivityAttributes>?
    private var playback: Task<Void, Never>?
    private var watcher: Task<Void, Never>?
    private var observer: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var revision = 0
    private var current = IslandScript.demo
    private var started = Date()
    private var lastAlert: Date = .distantPast
    private weak var model: AppModel?

    func start(model: AppModel, folder: FolderDetail?) {
        guard !running else { return }
        guard model.liveActivityEnabled else {
            issue = "请先在设置中开启「灵动岛 / 实时活动」后再启动实验室"
            status = "灵动岛已关闭"
            return
        }
        self.model = model
        ClientLog.shared.setTesting(true)
        issue = nil
        readback = ""
        widgetStatus = ""
        backgroundFrame = ""
        started = Date()
        revision = 0
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { stop("系统未允许实时活动"); return }
        let state = IslandScript.demo.frame(0, start: started, revision: 1)
        do {
            let active = try Activity.request(attributes: CodegActivityAttributes(sessionId: "island-lab", serverId: UUID().uuidString),
                                              content: ActivityContent(state: state, staleDate: nil, relevanceScore: 1), pushType: nil)
            activity = active
            delivery = ActivityDelivery(active, category: "lab")
            running = true
            model.setLabActive(true)
            inspectActivity()
            lifecycle = Task { [weak self] in
                for await state in active.activityStateUpdates {
                    guard !Task.isCancelled, let self, self.activity?.id == active.id else { return }
                    ClientLog.shared.record("lab", "activityState=\(state)")
                    if state == .dismissed || state == .ended {
                        self.stop(state == .dismissed ? "系统已移除实时活动" : "实时活动已结束")
                        return
                    }
                }
            }
            probe = Task { [weak self] in
                for delay in [1, 2, 5] {
                    try? await Task.sleep(for: .seconds(delay))
                    guard !Task.isCancelled, self?.activity?.id == active.id else { return }
                    self?.inspectActivity()
                }
            }
            observer = Task { [weak self] in
                for await content in active.contentUpdates {
                    guard !Task.isCancelled, let self, self.activity?.id == active.id else { return }
                    let number = content.state.sessionTitle.split(separator: " ").first ?? ""
                    self.readback = "\(number) · \(content.state.compactPhase)"
                    if UIApplication.shared.applicationState == .background {
                        self.backgroundFrame = self.readback
                    }
                    ClientLog.shared.record("lab", "contentUpdates frame=\(number) state=\(content.state.activityState)")
                }
            }
            expiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1800))
                if !Task.isCancelled { self?.stop("测试已到 30 分钟上限") }
            }
            play(.demo, skipFirst: true)
            if let folder, let client = model.apiClient {
                watcher = Task { [weak self, weak model] in
                    var previous: Data?
                    while !Task.isCancelled {
                        guard model?.apiClient === client else { self?.stop("服务器已切换"); return }
                        do {
                            let b64 = try await client.readWorkspaceFileBase64(rootPath: folder.path, path: "ios/IslandLab/scenario.json", maxBytes: 65536)
                            guard !Task.isCancelled else { return }
                            guard model?.apiClient === client else { self?.stop("服务器已切换"); return }
                            guard let data = Data(base64Encoded: b64) else { throw CocoaError(.fileReadCorruptFile) }
                            if previous != data {
                                let script = try IslandScript.parse(data)
                                previous = data
                                self?.play(script)
                            }
                            self?.issue = nil
                        } catch {
                            guard !Task.isCancelled else { return }
                            self?.issue = "读取或解析脚本失败，保留上一版：\(error.localizedDescription)"
                            ClientLog.shared.record("lab", "reload error code=\((error as NSError).code)")
                        }
                        try? await Task.sleep(for: .seconds(3))
                    }
                }
            }
        } catch { stop("启动失败：\(error.localizedDescription)") }
    }

    func replay() { play(current) }

    private func play(_ script: IslandScript, skipFirst: Bool = false) {
        guard let delivery else { return }
        current = script
        playback?.cancel()
        revision += 1
        let version = revision
        ClientLog.shared.record("lab", "load version=\(version) count=\(script.steps.count)")
        playback = Task { [weak self] in
            guard let self else { return }
            for (index, step) in script.steps.enumerated() {
                guard !Task.isCancelled, self.revision == version else { return }
                let state = script.frame(index, start: self.started, revision: version)
                self.status = "\(version).\(index + 1) · \(state.compactPhase)"
                let alert = step.alert == true && Date().timeIntervalSince(self.lastAlert) >= 10
                ClientLog.shared.record("lab", "submit version=\(version) step=\(index + 1) action=\(step.action.rawValue) alert=\(alert)")
                if !skipFirst || index > 0 {
                    if alert { self.lastAlert = Date() }
                    let config: AlertConfiguration? = alert ? AlertConfiguration(title: "灵动岛测试", body: "测试阶段已切换", sound: .default) : nil
                    await delivery.submit(ActivityContent(state: state, staleDate: nil, relevanceScore: 1), alert: config)
                }
                try? await Task.sleep(for: .seconds(step.seconds))
            }
            guard !Task.isCancelled else { return }
            #if DEBUG && targetEnvironment(simulator)
            // Keep the final frame alive until XCTest returns from SpringBoard and taps Stop.
            if ProcessInfo.processInfo.arguments.contains("-testIslandLab") { return }
            #endif
            if self.watcher == nil { self.stop("本轮测试结束") }
            else { self.status = "第 \(version) 版已结束，等待文件变化" }
        }
    }

    func resumeDelivery() async {
        await delivery?.resume()
    }

    func inspectActivity() {
        guard let activity else { return }
        let listed = Activity<CodegActivityAttributes>.activities.contains { $0.id == activity.id }
        let run = activity.attributes.serverId
        let island = IslandLabReceipt.island.version(for: run)
        let lock = IslandLabReceipt.lock.version(for: run)
        widgetStatus = "岛 \(island ?? "暂无") · 锁屏 \(lock ?? "暂无")"
        ClientLog.shared.record("lab", "activity=\(activity.activityState) listed=\(listed) island=\(island ?? "none") lock=\(lock ?? "none")")
    }

    func stop(_ message: String = "已停止") {
        inspectActivity()
        delivery?.cancel()
        delivery = nil
        lifecycle?.cancel(); probe?.cancel()
        lifecycle = nil; probe = nil
        playback?.cancel(); watcher?.cancel(); observer?.cancel(); expiry?.cancel()
        playback = nil; watcher = nil; observer = nil; expiry = nil
        if let activity, activity.activityState != .ended, activity.activityState != .dismissed {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        activity = nil
        running = false
        status = message
        model?.setLabActive(false)
        ClientLog.shared.setTesting(false)
    }
}
