import Foundation
import WebKit

struct CodegAPIError: Error, LocalizedError, Equatable {
    let code: String?
    let message: String
    let status: Int?
    let i18nKey: String?
    let paramsJSON: String?

    init(
        code: String?,
        message: String,
        status: Int?,
        i18nKey: String? = nil,
        paramsJSON: String? = nil
    ) {
        self.code = code
        self.message = message
        self.status = status
        self.i18nKey = i18nKey
        self.paramsJSON = paramsJSON
    }

    var errorDescription: String? { message }

    /// 后端错误附带的结构化参数字典。
    var params: [String: Any] {
        guard let paramsJSON,
              let data = paramsJSON.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }

    /// 将 `source_*` 系列错误解析为强类型结构。
    var sourceError: SourceErrorInfo? {
        SourceErrorInfo.parse(code: code, message: message, params: params)
    }

    /// 判定是否为服务端连接已切换拒绝（与 Web 端 `connection-replaced.ts` 保持一致）。
    var isConnectionReplaced: Bool {
        message.localizedCaseInsensitiveContains("the conversation goes on at another connection")
    }

    /// 判定是否为目标连接已不存在或已关闭。
    var isConnectionNotFound: Bool {
        if code == "not_found" || status == 404 {
            return message.localizedCaseInsensitiveContains("connection")
        }
        let lower = message.lowercased()
        return lower.contains("connection not found") || lower.contains("connection_not_found")
    }
}

@MainActor
final class CodegClient {
    lazy var assistantWebStore = WKWebsiteDataStore.nonPersistent()
    let baseURL: String
    let token: String
    private let session: URLSession
    let recentNativeChildren: NSCache<NSString, NativeChildSnapshot> = {
        let cache = NSCache<NSString, NativeChildSnapshot>()
        cache.countLimit = 24
        return cache
    }()
    let historyCache: NSCache<NSString, HistoryWindow> = {
        let cache = NSCache<NSString, HistoryWindow>()
        cache.countLimit = 6
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    // Scope previews to the authenticated client, just like transcript history.
    private var overviewFolders: (date: Date, rows: [FolderDetail])?
    private var overviewRows: [Int: (date: Date, row: DbConversationSummary)] = [:]

    func overviewSummary(_ id: Int) -> DbConversationSummary? {
        guard let entry = overviewRows[id], Date().timeIntervalSince(entry.date) < 60 else { return nil }
        return entry.row
    }

    private struct OverviewEnvelope: Decodable { let summary: DbConversationSummary }

    func grokTurnSummary(_ id: Int) async throws -> String? {
        let data = try await perform("get_grok_turn_summary", args: ["conversationId": id])
        return try JSONDecoder().decode(String?.self, from: data)
    }

    func fetchOverviewSummary(_ id: Int) async throws -> DbConversationSummary? {
        if let cached = overviewSummary(id) { return cached }
        let response: OverviewEnvelope = try await call("get_folder_conversation", args: ["conversationId": id, "tailTurns": 1])
        guard response.summary.id == id else { return nil }
        rememberOverviewSummary(response.summary)
        return response.summary
    }

    private func rememberOverviewSummary(_ row: DbConversationSummary) {
        if overviewRows.count >= 128, overviewRows[row.id] == nil,
           let oldest = overviewRows.min(by: { $0.value.date < $1.value.date })?.key { overviewRows[oldest] = nil }
        overviewRows[row.id] = (Date(), row)
    }

    func overviewFolder(_ id: Int) async throws -> FolderDetail? {
        if let cached = overviewFolders, Date().timeIntervalSince(cached.date) < 60 {
            return cached.rows.first { $0.id == id }
        }
        let rows = try await listAllFolderDetails()
        try Task.checkCancellation()
        overviewFolders = (Date(), rows)
        return rows.first { $0.id == id }
    }

    func prefetchOverviewTail(server: UUID, id: Int, known: DbConversationSummary?) async throws -> DbConversationSummary? {
        let key = HistoryWindow.key(server: server, conversation: id)
        let prior = historyCache.object(forKey: key)
        if let prior, let row = known ?? overviewSummary(id), row.externalId == prior.externalId,
           Date().timeIntervalSince(prior.validatedAt) < 60 { return row }
        let (response, bytes) = try await history(["conversationId": id, "tailTurns": HistoryWindow.coldStart])
        try Task.checkCancellation()
        let detail = response.detail
        guard detail.summary.id == id else { return nil }
        // A foreground request may have filled the cache while the preview was in flight.
        if bytes <= 2 * 1024 * 1024, detail.turns.count <= HistoryWindow.coldStart,
           historyCache.object(forKey: key) === prior,
           prior == nil || prior?.externalId != detail.summary.externalId || (prior?.turns.count ?? 0) <= detail.turns.count {
            historyCache.setObject(HistoryWindow(detail: detail, bytes: bytes), forKey: key, cost: bytes)
        }
        return detail.summary
    }

    func history(_ args: [String: Int]) async throws -> (ChatHistoryWithUsage, Int) {
        let data = try await perform("get_folder_conversation", args: args)
        let response = try await Self.decodeBody(ChatHistoryWithUsage.self, data)
        if response.detail.summary.id == args["conversationId"] { rememberOverviewSummary(response.detail.summary) }
        return (response, data.count)
    }

    private nonisolated static func decodeBody<T: Decodable>(_ type: T.Type, _ data: Data) async throws -> T {
        try Task.checkCancellation()
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(type, from: data) }
        catch { throw CodegAPIError(code: "decode", message: "响应无法解析", status: nil) }
    }

    init(baseURL: String, token: String, configuration: URLSessionConfiguration = .ephemeral) {
        self.baseURL = baseURL
        self.token = token
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 60
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    nonisolated static func health(baseURL: String, token: String) async -> Bool {
        guard let url = endpoint(baseURL: baseURL, command: "health") else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = Data("{}".utf8)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (_, response) = try await session.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    nonisolated static func endpoint(baseURL: String, command: String) -> URL? {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard !base.isEmpty else { return nil }
        return URL(string: base + "/api/" + command)
    }

    func call<T: Decodable>(_ command: String, args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        let data = try await perform(command, args: args)
        if data.isEmpty || isJSONNull(data) {
            if let value = try? CodegJSON.decoder.decode(T.self, from: Data("null".utf8)) {
                return value
            }
            throw CodegAPIError(code: "empty", message: "响应为空", status: nil)
        }
        do {
            if data.count > 32768 { return try await Self.decodeBody(type, data) }
            return try CodegJSON.decoder.decode(type, from: data)
        } catch let error as CodegAPIError {
            throw error
        } catch {
            throw CodegAPIError(code: "decode", message: "响应无法解析", status: nil)
        }
    }

    func callPlain<T: Decodable>(
        _ command: String,
        args: [String: Any] = [:],
        as type: T.Type = T.self
    ) async throws -> T {
        let data = try await perform(command, args: args)
        guard !data.isEmpty else {
            throw CodegAPIError(code: "empty", message: "响应为空", status: nil)
        }
        do {
            return try CodegJSON.plainDecoder.decode(type, from: data)
        } catch let error as CodegAPIError {
            throw error
        } catch {
            throw CodegAPIError(code: "decode", message: "响应无法解析", status: nil)
        }
    }

    func callVoid(_ command: String, args: [String: Any] = [:]) async throws {
        _ = try await perform(command, args: args)
    }

    /// Scheme A transcript snapshot. The WebSocket supplies live `agent://event`
    /// envelopes; this endpoint is the recovery path after a lag or reconnect.
    func conversationTranscriptSnapshot(connectionId: String, sinceSeq: Int? = nil) async throws -> [String: Any] {
        var args: [String: Any] = ["connectionId": connectionId]
        if let sinceSeq { args["since"] = ["seq": sinceSeq] }
        let data = try await perform("conversation_transcript_snapshot", args: args)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CodegAPIError(code: "decode", message: "转写快照无法解析", status: nil)
        }
        return object
    }

    /// Scheme A request response path. New request ids are generation-qualified
    /// by the server and are accepted without translating them on the client.
    func respondTranscriptRequest(connectionId: String, requestId: String, answer: [String: Any]) async throws {
        try await callVoid("conversation_request_respond", args: [
            "connectionId": connectionId,
            "requestId": requestId,
            "answer": answer,
        ])
    }

    func uploadAttachment(
        data: Data,
        fileName: String,
        mimeType: String?,
        sessionId: String? = nil
    ) async throws -> CodegAttachmentResult {
        guard let url = Self.endpoint(baseURL: baseURL, command: "upload_attachment") else {
            throw CodegAPIError(code: "bad_url", message: "服务器地址无效", status: nil)
        }
        guard !data.isEmpty, Int64(data.count) <= CodegShared.maxAttachmentBytes else {
            throw CodegAPIError(code: "size", message: data.isEmpty ? "文件为空" : "文件超过 20 MB 上限", status: nil)
        }
        let boundary = "CodegBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = multipartBody(
            data: data,
            fileName: fileName,
            mimeType: mimeType ?? "application/octet-stream",
            sessionId: sessionId,
            boundary: boundary
        )
        let (body, _) = try await send(request)
        do {
            let result = try CodegJSON.plainDecoder.decode(CodegAttachmentResult.self, from: body)
            guard result.size == data.count, !result.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CodegAPIError(code: "upload", message: "服务器返回的文件不完整，请重新上传", status: nil)
            }
            return result
        } catch let error as CodegAPIError { throw error } catch {
            throw CodegAPIError(code: "decode", message: "响应无法解析", status: nil)
        }
    }

    func listAllFolderDetails() async throws -> [FolderDetail] {
        try await call("list_all_folder_details")
    }

    /// 拉取全部会话列表（v0.61 中该接口只按标题过滤，正文检索统一走 `conversationSearch`）。
    func listAllConversations(search: String? = nil) async throws -> [DbConversationSummary] {
        var args: [String: Any] = [
            "folderIds": NSNull(),
            "agentType": NSNull(),
            "sortBy": NSNull(),
            "status": NSNull(),
            "includeChildren": true,
        ]
        if let search, !search.isEmpty {
            args["search"] = search
        } else {
            args["search"] = NSNull()
        }
        return try await call("list_all_conversations", args: args)
    }

    /// v0.61 全局全文搜索：同时匹配会话标题与历史消息内容，返回高亮摘录与命中数。
    func conversationSearch(
        query: String,
        folderIds: [Int]? = nil,
        agentTypes: [String]? = nil,
        limit: Int? = 60
    ) async throws -> ConversationSearchResults {
        var q: [String: Any] = ["query": query]
        if let folderIds, !folderIds.isEmpty { q["folder_ids"] = folderIds }
        if let agentTypes, !agentTypes.isEmpty { q["agent_types"] = agentTypes }
        if let limit { q["limit"] = limit }
        return try await call("conversation_search", args: ["query": q])
    }

    /// 解析搜索命中记录在对应会话中的轮次索引与消息 ID，用于打开后直达定位。
    func conversationSearchLocate(
        conversationId: Int,
        matchId: Int64,
        connectionId: String? = nil
    ) async throws -> ConversationPlace? {
        var args: [String: Any] = [
            "conversationId": conversationId,
            "matchId": matchId,
        ]
        if let connectionId, !connectionId.isEmpty {
            args["connectionId"] = connectionId
        }
        let data = try await perform("conversation_search_locate", args: args)
        if data.isEmpty || isJSONNull(data) { return nil }
        return try CodegJSON.decoder.decode(ConversationPlace.self, from: data)
    }

    /// 查询全文搜索索引开关与后台构建进度。
    func conversationSearchStatus() async throws -> ConversationSearchStatus {
        try await call("conversation_search_status", args: [:])
    }

    /// 开启或关闭服务端全文搜索索引。
    func conversationSearchSetEnabled(_ enabled: Bool) async throws -> ConversationSearchStatus {
        try await call("conversation_search_set_enabled", args: ["enabled": enabled])
    }

    /// 会话内全文查找，覆盖用户消息与助手回复。
    func conversationFind(
        conversationId: Int,
        query: String,
        connectionId: String? = nil
    ) async throws -> [ConversationFindMatch] {
        var args: [String: Any] = [
            "conversationId": conversationId,
            "query": query,
        ]
        if let connectionId, !connectionId.isEmpty {
            args["connectionId"] = connectionId
        }
        return try await call("conversation_find", args: args)
    }

    /// 上报会话已读水位，消除侧边栏未读红点。
    func markConversationRead(conversationId: Int, seenTurnEndedAt: Int64) async throws {
        try await callVoid("mark_conversation_read", args: [
            "conversationId": conversationId,
            "seenTurnEndedAt": seenTurnEndedAt,
        ])
    }

    /// 获取当前会话的停止挂起状态卡片（如配额耗尽、限流或源异常）。
    func getConversationStop(conversationId: Int) async throws -> ConversationStopInfo? {
        let data = try await perform("conversation_stop_get", args: ["conversationId": conversationId])
        if data.isEmpty || isJSONNull(data) { return nil }
        return try CodegJSON.decoder.decode(ConversationStopInfo.self, from: data)
    }

    /// 提交已停止会话的恢复决策（重试、切换源、等待重置或忽略）。
    func answerConversationStop(
        conversationId: Int,
        attemptId: String,
        action: [String: Any],
        remember: Bool = false
    ) async throws {
        try await callVoid("source_stop_answer", args: [
            "conversationId": conversationId,
            "attemptId": attemptId,
            "action": action,
            "remember": remember,
            "others": [],
        ])
    }

    func getFolderConversation(conversationId: Int, tailTurns: Int = 80) async throws -> DbConversationDetail {
        try await call("get_folder_conversation", args: [
            "conversationId": conversationId,
            "tailTurns": tailTurns,
        ])
    }

    func listAgents() async throws -> [AcpAgentInfo] {
        try await call("acp_list_agents")
    }

    /// 拉取模型提供方列表，用于读取模型配置的上下文窗口。
    func listModelProviderConfigs() async throws -> [ModelProviderConfig] {
        try await call("list_model_providers", args: [:])
    }

    func connect(
        agentType: String,
        workingDir: String?,
        sessionId: String?,
        preferredModeId: String? = nil,
        preferredConfigValues: [String: String]? = nil,
        conversationId: Int? = nil
    ) async throws -> String {
        let info = try await connectFollowing(
            agentType: agentType,
            workingDir: workingDir,
            sessionId: sessionId,
            preferredModeId: preferredModeId,
            preferredConfigValues: preferredConfigValues,
            conversationId: conversationId,
            follow: false
        )
        return info.connectionId
    }

    /// 建立连接并跟随会话当前实际运行的智能体（兼容旧版纯字符串返回）。
    func connectFollowing(
        agentType: String,
        workingDir: String?,
        sessionId: String?,
        preferredModeId: String? = nil,
        preferredConfigValues: [String: String]? = nil,
        conversationId: Int? = nil,
        follow: Bool = true
    ) async throws -> ConnectedInfo {
        var args: [String: Any] = [
            "agentType": agentType,
            "workingDir": NSNull(),
            "sessionId": NSNull(),
            "preferredModeId": NSNull(),
            "preferredConfigValues": NSNull(),
            "conversationId": NSNull(),
        ]
        if let workingDir { args["workingDir"] = workingDir }
        if let sessionId { args["sessionId"] = sessionId }
        if let preferredModeId, !preferredModeId.isEmpty { args["preferredModeId"] = preferredModeId }
        if let preferredConfigValues, !preferredConfigValues.isEmpty {
            args["preferredConfigValues"] = preferredConfigValues
        }
        if let conversationId, conversationId > 0 { args["conversationId"] = conversationId }
        if follow { args["follow"] = true }
        let data = try await perform("acp_connect", args: args)
        if let plainId = try? JSONDecoder().decode(String.self, from: data), !plainId.isEmpty {
            return ConnectedInfo(
                connectionId: plainId,
                started: true,
                agentType: agentType,
                agentInstance: agentType
            )
        }
        if let decoded = try? CodegJSON.plainDecoder.decode(ConnectedInfo.self, from: data) {
            return decoded
        }
        if let decoded = try? CodegJSON.decoder.decode(ConnectedInfo.self, from: data) {
            return decoded
        }
        throw CodegAPIError(code: "decode", message: "连接响应无法解析", status: nil)
    }

    func describeAgentOptions(
        agentType: String,
        workingDir: String? = nil,
        configValues: [String: String]? = nil,
        agentInstance: String? = nil
    ) async throws -> AgentOptionsSnapshot {
        var args: [String: Any] = ["agentType": agentType]
        if let workingDir, !workingDir.isEmpty { args["workingDir"] = workingDir }
        if let configValues, !configValues.isEmpty { args["configValues"] = configValues }
        if let agentInstance, !agentInstance.isEmpty { args["agentInstance"] = agentInstance }
        return try await call("acp_describe_agent_options", args: args)
    }

    // MARK: - 跨智能体切换端点

    func conversationSourceGet(conversationId: Int) async throws -> ConversationSource {
        try await callPlain("conversation_source_get", args: ["conversationId": conversationId])
    }

    func agentSwitchOptions(conversationId: Int) async throws -> AgentSwitchOptions {
        try await callPlain("agent_switch_options", args: ["conversationId": conversationId])
    }

    func sourceSwitch(
        conversationId: Int,
        to: String,
        model: String? = nil,
        when: String = "next_message",
        stopBackgroundWork: Bool? = nil,
        start: SwitchStart? = nil
    ) async throws -> ConversationSource {
        var args: [String: Any] = [
            "conversationId": conversationId,
            "to": to,
            "when": when,
        ]
        if let model, !model.isEmpty { args["model"] = model }
        if let stopBackgroundWork { args["stopBackgroundWork"] = stopBackgroundWork }
        if let start, !start.isEmpty { args["start"] = start.toJSONDictionary() }
        return try await callPlain("source_switch", args: args)
    }

    func agentSwitchSettle(conversationId: Int, goesOn: Bool) async throws -> AgentSwitchSettled {
        try await callPlain("agent_switch_settle", args: [
            "conversationId": conversationId,
            "goesOn": goesOn,
        ])
    }

    func setMode(connectionId: String, modeId: String) async throws {
        try await callVoid("acp_set_mode", args: [
            "connectionId": connectionId,
            "modeId": modeId,
        ])
    }

    /// 设置会话配置项；v0.62 服务端返回 `true` 表示立即生效，`false` 表示回合结束后自动应用。
    @discardableResult
    func setConfigOption(connectionId: String, configId: String, valueId: String) async throws -> Bool {
        let data = try await perform("acp_set_config_option", args: [
            "connectionId": connectionId,
            "configId": configId,
            "valueId": valueId,
        ])
        if let taken = try? JSONDecoder().decode(Bool.self, from: data) {
            return taken
        }
        return true
    }

    /// Grok 原生三模式回溯（`execute == false` 为预检预览，`execute == true` 为确认执行）。
    func acpRewind(
        connectionId: String,
        conversationId: Int,
        turnId: String,
        mode: String,
        execute: Bool,
        expectedFingerprint: String? = nil
    ) async throws -> GrokRewindResult {
        var args: [String: Any] = [
            "connectionId": connectionId,
            "conversationId": conversationId,
            "turnId": turnId,
            "mode": mode,
            "execute": execute,
        ]
        if let expectedFingerprint, !expectedFingerprint.isEmpty {
            args["expectedFingerprint"] = expectedFingerprint
        } else {
            args["expectedFingerprint"] = NSNull()
        }
        return try await call("acp_rewind", args: args)
    }

    func keysmithSession(
        connectionId: String,
        prepareInject: Bool? = nil,
        rewrite: Bool? = nil
    ) async throws -> KeysmithSessionStatus {
        var req: [String: Any] = ["connectionId": connectionId]
        if let prepareInject { req["prepareInject"] = prepareInject }
        if let rewrite { req["rewrite"] = rewrite }
        return try await call("keysmith_session", args: ["request": req])
    }

    func createConversation(folderId: Int, agentType: String, title: String? = nil) async throws -> Int {
        var args: [String: Any] = [
            "folderId": folderId,
            "agentType": agentType,
        ]
        if let title { args["title"] = title }
        return try await call("create_conversation", args: args)
    }

    func updateConversationPinned(conversationId: Int, pinned: Bool) async throws {
        try await callVoid("update_conversation_pinned", args: [
            "conversationId": conversationId,
            "pinned": pinned,
        ])
    }

    func deleteConversation(conversationId: Int) async throws {
        try await callVoid("delete_conversation", args: [
            "conversationId": conversationId,
        ])
    }

    func updateConversationTitle(conversationId: Int, title: String) async throws {
        try await callVoid("update_conversation_title", args: [
            "conversationId": conversationId,
            "title": title,
        ])
    }

    func updateConversationStatus(conversationId: Int, status: String) async throws {
        try await callVoid("update_conversation_status", args: [
            "conversationId": conversationId,
            "status": status,
        ])
    }

    func listConversationTags() async throws -> [ConversationTagInfo] {
        try await call("list_conversation_tags")
    }

    func updateConversationTags(conversationId: Int, add: [Int] = [], remove: [Int] = []) async throws {
        try await callVoid("update_conversation_tags", args: [
            "conversationId": conversationId,
            "add": add,
            "remove": remove,
        ])
    }

    func assistantList() async throws -> [AssistantInfo] {
        try await call("assistant_list")
    }

    // MARK: - Personal Agent (个人助手 — wire format uses explicit snake_case CodingKeys, so decode with plainDecoder)

    func listPersonalAgentBots() async throws -> [PersonalAgentRosterEntry] {
        try await callPlain("personal_agent_bots")
    }

    func getPersonalAgent(botId: Int?) async throws -> PersonalAgentSnapshot {
        var args: [String: Any] = [:]
        if let botId { args["botId"] = botId }
        return try await callPlain("personal_agent_get", args: args)
    }

    func createPersonalAgentBot(
        name: String,
        uid: String? = nil,
        avatar: PABotAvatar? = nil,
        persona: String?,
        workAgentType: String?,
        workAgentLabel: String? = nil,
        workModeId: String? = nil,
        workModeLabel: String? = nil,
        workConfigValues: [String: String] = [:],
        workOptionSnapshots: [[String: Any]] = []
    ) async throws -> PABotMade {
        var draft: [String: Any] = [
            "name": name,
            "locale": "zh-CN",
        ]
        if let uid, !uid.isEmpty {
            draft["uid"] = uid
        }
        if let avatar {
            draft["avatar"] = avatar.toPayload()
        }
        if let persona, !persona.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft["persona"] = persona.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let workAgentType, !workAgentType.isEmpty {
            var agentOptions: [String: Any] = [
                "config_values": workConfigValues,
            ]
            if let workModeId, !workModeId.isEmpty {
                agentOptions["mode_id"] = workModeId
            }
            var labelSnapshot: [String: Any] = [
                "agent": workAgentLabel ?? workAgentType,
                "options": workOptionSnapshots,
            ]
            if let workModeLabel, !workModeLabel.isEmpty {
                labelSnapshot["mode"] = workModeLabel
            }
            draft["work"] = [
                "kind": "config",
                "config": [
                    "agent_type": workAgentType,
                    "agent_options": agentOptions,
                    "label_snapshot": labelSnapshot,
                ],
            ]
        } else {
            draft["work"] = ["kind": "same_as_brain"]
        }
        return try await callPlain("personal_agent_bot_create", args: ["draft": draft])
    }

    func deletePersonalAgentBot(botId: Int, deleteWorkdir: Bool = false) async throws {
        try await callVoid("personal_agent_bot_delete", args: [
            "botId": botId,
            "options": ["delete_workdir": deleteWorkdir],
        ])
    }

    func savePersonalAgent(botId: Int?, name: String? = nil, workInstructions: String? = nil) async throws {
        var draft: [String: Any] = ["locale": "zh-CN"]
        if let name { draft["name"] = name }
        if let workInstructions { draft["work_instructions"] = workInstructions }
        var args: [String: Any] = ["draft": draft]
        if let botId { args["botId"] = botId }
        try await callVoid("personal_agent_save", args: args)
    }

    func getPersonalAgentTimeline(botId: Int?, beforeId: Int? = nil, limit: Int = 50) async throws -> PATimelinePage {
        var args: [String: Any] = ["limit": limit]
        if let botId { args["botId"] = botId }
        if let beforeId { args["beforeId"] = beforeId }
        return try await callPlain("personal_agent_timeline", args: args)
    }

    func getPersonalAgentTimelineChanges(botId: Int?, after: PATimelineCursor?) async throws -> PATimelineChanges {
        var args: [String: Any] = [:]
        if let botId { args["botId"] = botId }
        if let after {
            args["after"] = ["updated_at": after.updatedAt, "id": after.id]
        }
        return try await callPlain("personal_agent_timeline_updated_since", args: args)
    }

    func sendPersonalAgentMessage(
        botId: Int?,
        text: String,
        blocks: [[String: Any]]? = nil,
        replyTo: Int? = nil
    ) async throws -> PATimelineRow {
        var args: [String: Any] = ["text": text]
        if let botId { args["botId"] = botId }
        if let blocks, !blocks.isEmpty { args["blocks"] = blocks }
        if let replyTo { args["replyTo"] = replyTo }
        return try await callPlain("personal_agent_send", args: args)
    }

    func cancelPersonalAgent(botId: Int?) async throws {
        var args: [String: Any] = [:]
        if let botId { args["botId"] = botId }
        try await callVoid("personal_agent_cancel", args: args)
    }

    func stopAllPersonalAgent(botId: Int?) async throws {
        var args: [String: Any] = [:]
        if let botId { args["botId"] = botId }
        try await callVoid("personal_agent_stop_all", args: args)
    }

    func compactPersonalAgent(botId: Int?) async throws {
        var args: [String: Any] = [:]
        if let botId { args["botId"] = botId }
        try await callVoid("personal_agent_compact", args: args)
    }

    func newPersonalAgentSession(botId: Int?) async throws {
        var args: [String: Any] = [:]
        if let botId { args["botId"] = botId }
        try await callVoid("personal_agent_new_session", args: args)
    }

    func keepalivePersonalAgent(botId: Int?) async throws {
        var args: [String: Any] = [:]
        if let botId { args["botId"] = botId }
        try await callVoid("personal_agent_keepalive", args: args)
    }

    func markSeenPersonalAgent(botId: Int?, upTo: Int) async throws {
        var args: [String: Any] = ["upTo": upTo]
        if let botId { args["botId"] = botId }
        try await callVoid("personal_agent_mark_seen", args: args)
    }

    func getPersonalAgentTurnSteps(botId: Int?) async throws -> [PAStepLine] {
        var args: [String: Any] = [:]
        if let botId { args["botId"] = botId }
        return try await callPlain("personal_agent_turn_steps", args: args)
    }

    func actPersonalAgentRoster(botId: Int, act: String) async throws {
        try await callVoid("personal_agent_roster_act", args: [
            "botId": botId,
            "act": ["act": act],
        ])
    }

    func getPersonalAgentActivity(botId: Int?) async throws -> PAActivityResponse {
        var args: [String: Any] = [:]
        if let botId { args["botId"] = botId }
        return try await callPlain("personal_agent_activity", args: args)
    }

    func getPersonalAgentDispatches(botId: Int?, ids: [Int]? = nil, limit: Int? = nil) async throws -> [PADispatchInfo] {
        var args: [String: Any] = [
            "mode": NSNull(),
            "limit": limit ?? NSNull(),
            "ids": ids ?? NSNull(),
            "botId": botId ?? NSNull(),
        ]
        if botId == nil { args["botId"] = NSNull() }
        return try await callPlain("personal_agent_dispatches", args: args)
    }

    func getPersonalAgentOutputs(botId: Int?) async throws -> [PAOutputDoc] {
        var args: [String: Any] = [:]
        if let botId { args["botId"] = botId }
        return try await callPlain("personal_agent_outputs", args: args)
    }

    func readPersonalAgentOutput(botId: Int?, path: String) async throws -> String {
        var args: [String: Any] = ["path": path]
        if let botId { args["botId"] = botId }
        let data = try await perform("personal_agent_output_read", args: args)
        return try JSONDecoder().decode(String.self, from: data)
    }

    func getPersonalAgentFiles(botId: Int?) async throws -> [PAWorkspaceFile] {
        var args: [String: Any] = [:]
        if let botId { args["botId"] = botId }
        return try await callPlain("personal_agent_files", args: args)
    }

    func savePersonalAgentFile(botId: Int?, name: String, content: String) async throws {
        var args: [String: Any] = ["name": name, "content": content]
        if let botId { args["botId"] = botId }
        try await callVoid("personal_agent_file_save", args: args)
    }

    func getPersonalAgentStats(botId: Int?, days: Int = 14) async throws -> PAStatsResponse {
        var args: [String: Any] = ["days": days]
        if let botId { args["botId"] = botId }
        return try await callPlain("personal_agent_stats", args: args)
    }

    func listPersonalAgentRoutines(botId: Int?) async throws -> [PARoutine] {
        var args: [String: Any] = [:]
        if let botId { args["botId"] = botId }
        return try await callPlain("personal_agent_routines", args: args)
    }

    func savePersonalAgentRoutine(
        botId: Int?,
        routineId: Int? = nil,
        title: String,
        what: String,
        cron: String?
    ) async throws -> PARoutine {
        var draft: [String: Any] = [
            "title": title,
            "what": what,
            "kind": "check",
        ]
        if let cron, !cron.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft["cron"] = cron.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var args: [String: Any] = ["draft": draft]
        if let botId { args["botId"] = botId }
        if let routineId { args["routineId"] = routineId }
        return try await callPlain("personal_agent_routine_save", args: args)
    }

    func actPersonalAgentRoutine(botId: Int?, routineId: Int, action: String) async throws -> PARoutine {
        var args: [String: Any] = [
            "routineId": routineId,
            "action": action,
        ]
        if let botId { args["botId"] = botId }
        return try await callPlain("personal_agent_routine_act", args: args)
    }

    func searchPersonalAgentHistory(botId: Int?, query: String) async throws -> PAHistoryResults {
        var args: [String: Any] = ["query": query]
        if let botId { args["botId"] = botId }
        return try await callPlain("personal_agent_history_search", args: args)
    }

    func actPersonalAgentNotice(botId: Int?, noticeId: Int, action: String, text: String? = nil) async throws -> PATimelineRow {
        var args: [String: Any] = [
            "noticeId": noticeId,
            "action": action,
        ]
        if let botId { args["botId"] = botId }
        if let text { args["text"] = text }
        return try await callPlain("personal_agent_notice_act", args: args)
    }

    func respondPersonalAgentPermission(botId: Int?, requestId: String, optionId: String) async throws {
        var args: [String: Any] = [
            "requestId": requestId,
            "optionId": optionId,
        ]
        if let botId { args["botId"] = botId }
        try await callVoid("personal_agent_respond_permission", args: args)
    }

    func personalAgentChecks(conversationId: Int) async throws -> [MessageCheckView] {
        try await callPlain("personal_agent_checks", args: [
            "conversationId": conversationId,
        ])
    }

    func personalAgentCheckMessage(
        conversationId: Int,
        message: String,
        asked: String?,
        quote: String?,
        again: Bool = false
    ) async throws -> MessageCheckView {
        var args: [String: Any] = [
            "conversationId": conversationId,
            "message": message,
            "again": again,
        ]
        if let asked, !asked.isEmpty { args["asked"] = asked }
        if let quote, !quote.isEmpty { args["quote"] = quote }
        return try await callPlain("personal_agent_check_message", args: args)
    }

    func acpFork(
        connectionId: String,
        conversationId: Int?,
        folderId: Int?,
        forkFromTurnId: String?
    ) async throws -> ForkResult {
        var args: [String: Any] = ["connectionId": connectionId]
        if let conversationId { args["conversationId"] = conversationId }
        if let folderId { args["folderId"] = folderId }
        if let forkFromTurnId, !forkFromTurnId.isEmpty { args["forkFromTurnId"] = forkFromTurnId }
        return try await callPlain("acp_fork", args: args)
    }

    /// 通过 v0.61 `acp_read_task_output` 增量追尾读取后台任务日志，支持超大日志文件。
    func readTaskOutput(
        connectionId: String,
        taskId: String,
        offset: UInt64 = 0,
        maxBytes: Int = 256 * 1024
    ) async throws -> TaskOutputChunk {
        try await call("acp_read_task_output", args: [
            "connectionId": connectionId,
            "taskId": taskId,
            "offset": offset,
            "maxBytes": maxBytes,
        ])
    }

    func sendGrokInteraction(connectionId: String, command: [String: Any]) async throws -> GrokInteractionResult {
        try await call("acp_send_grok_interaction", args: [
            "connectionId": connectionId,
            "command": command,
        ])
    }

    func goalControl(connectionId: String, action: String) async throws {
        try await callVoid("acp_goal_control", args: [
            "connectionId": connectionId,
            "action": action,
        ])
    }

    func ksRulesList(agentType: String) async throws -> KsRulesResponse {
        let data = try await perform("ks_rules_list", args: ["agentType": agentType])
        return try CodegJSON.plainDecoder.decode(KsRulesResponse.self, from: data)
    }

    func ksPreviewSelect(connectionId: String, skipped: [String]) async throws {
        try await callVoid("ks_preview_select", args: [
            "connectionId": connectionId,
            "skipped": skipped,
        ])
    }

    func getHomeDirectory() async throws -> String {
        try await call("get_home_directory")
    }

    func listDirectoryEntries(path: String) async throws -> [DirectoryEntry] {
        try await call("list_directory_entries", args: ["path": path])
    }

    func createDirectory(parentPath: String, name: String) async throws -> String {
        try await call("create_directory", args: [
            "parentPath": parentPath,
            "name": name,
        ])
    }

    func openFolder(path: String) async throws -> FolderDetail {
        try await call("open_folder", args: ["path": path])
    }

    func listWorkspaceFiles(path: String) async throws -> [WorkspaceFileEntry] {
        try await call("list_workspace_files", args: ["path": path])
    }

    func healthInfo() async throws -> ServerHealthInfo {
        try await call("health")
    }

    func getCodegMcpServiceStatus() async throws -> CodegMcpServiceStatus {
        try await call("get_codeg_mcp_service_status")
    }

    func startCodegMcpService() async throws {
        try await callVoid("start_codeg_mcp_service")
    }

    func setCodegMcpToolGroup(key: String, enabled: Bool) async throws {
        try await callVoid("set_codeg_mcp_tool_group", args: [
            "key": key,
            "enabled": enabled,
        ])
    }

    func listModelProviders() async throws -> [ModelProviderInfo] {
        try await call("list_model_providers")
    }

    func getRecentLogs(limit: Int = 60) async throws -> [ServerLogRecord] {
        try await call("get_recent_logs", args: ["limit": limit])
    }

    func restartApp() async throws {
        try await callVoid("restart_app")
    }

    func getIosServerSettings() async throws -> ServerIosSettings {
        let data = try await perform("ios/settings/get", args: [:])
        return try CodegJSON.plainDecoder.decode(ServerIosSettings.self, from: data)
    }

    func saveIosServerSettings(_ args: [String: Any]) async throws -> ServerIosSettings {
        let data = try await perform("ios/settings/save", args: args)
        return try CodegJSON.plainDecoder.decode(ServerIosSettings.self, from: data)
    }

    func testBarkPush(barkUrl: String?, serverId: String?) async throws {
        var args: [String: Any] = [:]
        if let barkUrl, !barkUrl.isEmpty { args["barkUrl"] = barkUrl }
        if let serverId, !serverId.isEmpty { args["serverId"] = serverId }
        try await callVoid("ios/settings/test_bark", args: args)
    }

    func createChatConversation(agentType: String, title: String? = nil) async throws -> CreateChatConversationResult {
        var args: [String: Any] = ["agentType": agentType]
        if let title { args["title"] = title }
        return try await call("create_chat_conversation", args: args)
    }

    /// 发送消息：优先走 v0.61 幂等接口 `acp_send_prompt`（支持携带 `rewind` 原子编辑回溯），
    /// 若服务端正在排队发送则返回 `{ sending: true }` 时继续以同一 `clientMessageId` 等待确认。
    func prompt(
        connectionId: String?,
        blocks: [[String: Any]],
        folderId: Int?,
        conversationId: Int?,
        clientMessageId: String?,
        rewind: RewindTargetPayload? = nil
    ) async throws {
        var args: [String: Any] = [
            "blocks": blocks,
        ]
        if let connectionId, !connectionId.isEmpty {
            args["connectionId"] = connectionId
        } else {
            args["connectionId"] = NSNull()
        }
        if let folderId { args["folderId"] = folderId }
        if let conversationId { args["conversationId"] = conversationId }
        if let clientMessageId { args["clientMessageId"] = clientMessageId }
        if let rewind { args["rewind"] = rewind.jsonObject }

        // 无 clientMessageId 且无回溯参数时直接调用 acp_prompt，否则使用幂等 acp_send_prompt。
        guard clientMessageId != nil || rewind != nil else {
            try await callVoid("acp_prompt", args: args)
            return
        }

        for attempt in 0..<8 {
            do {
                let data = try await perform("acp_send_prompt", args: args)
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if obj["sending"] as? Bool == true {
                        try await Task.sleep(nanoseconds: 1_200_000_000)
                        continue
                    }
                    if obj["unknown"] as? Bool == true {
                        throw CodegAPIError(code: "delivery_unknown", message: "消息发送状态未知，请刷新会话确认", status: nil)
                    }
                }
                return
            } catch let api as CodegAPIError where attempt == 0 && rewind == nil && (api.status == 404 || api.status == 501) {
                try await callVoid("acp_prompt", args: args)
                return
            }
        }
    }

    func cancel(connectionId: String) async throws {
        try await callVoid("acp_cancel", args: ["connectionId": connectionId])
    }

    func findConnectionForConversation(conversationId: Int, agentType: String, sessionId: String?) async throws -> String? {
        let info = try await findConversationConnection(
            conversationId: conversationId,
            agentType: agentType,
            sessionId: sessionId,
            follow: false
        )
        return info?.connectionId
    }

    /// 查找会话当前绑定的连接，并在 `follow: true` 时返回真实活跃智能体与实例。
    func findConversationConnection(
        conversationId: Int,
        agentType: String,
        sessionId: String?,
        follow: Bool = true
    ) async throws -> ConversationConnectionInfo? {
        var args: [String: Any] = ["conversationId": conversationId, "agentType": agentType]
        if let sessionId, !sessionId.isEmpty { args["sessionId"] = sessionId }
        if follow { args["follow"] = true }
        let data = try await perform("acp_find_connection_for_conversation", args: args)
        if isJSONNull(data) { return nil }
        if let decoded = try? CodegJSON.plainDecoder.decode(ConversationConnectionInfo.self, from: data) {
            if !follow, (decoded.connectionId?.isEmpty ?? true) {
                return nil
            }
            return decoded
        }
        let response = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let id = (response?["connection_id"] ?? response?["connectionId"]) as? String
        if !follow, (id?.isEmpty ?? true) {
            throw CodegAPIError(code: "invalid_connection", message: "无法识别当前会话连接", status: nil)
        }
        let resolvedAgent = (response?["agent_type"] ?? response?["agentType"]) as? String ?? agentType
        let resolvedInstance = (response?["agent_instance"] ?? response?["agentInstance"]) as? String ?? resolvedAgent
        let seq = (response?["event_seq"] ?? response?["eventSeq"]) as? Int ?? 0
        return ConversationConnectionInfo(
            connectionId: (id?.isEmpty == false) ? id : nil,
            eventSeq: seq,
            agentType: resolvedAgent,
            agentInstance: resolvedInstance
        )
    }

    /// 消息导航的大纲：0.61 服务端没有 `get_folder_conversation_outline`，
    /// 用 `withoutReplies` 拉全会话轮次，由服务端裁掉回复内容与图片。
    func getFolderConversationOutlineTurns(conversationId: Int) async throws -> [MessageTurn] {
        struct OutlineDetail: Decodable { let turns: [MessageTurn] }
        let detail: OutlineDetail = try await call("get_folder_conversation", args: [
            "conversationId": conversationId,
            "withoutReplies": true,
        ])
        return detail.turns
    }

    func stopAsyncTask(connectionId: String, taskId: String) async throws {
        try await callVoid("acp_stop_async_task", args: [
            "connectionId": connectionId,
            "taskId": taskId,
        ])
    }

    func listChildConversations(parentConversationId: Int) async throws -> [DbConversationSummary] {
        try await call("list_child_conversations", args: [
            "parentConversationId": parentConversationId,
        ])
    }

    func readFilePreview(rootPath: String, path: String) async throws -> FilePreviewContent {
        try await call("read_file_preview", args: [
            "rootPath": rootPath,
            "path": path,
        ])
    }

    func readFileBase64(path: String, maxBytes: Int? = nil) async throws -> String {
        var args: [String: Any] = ["path": path]
        if let maxBytes { args["maxBytes"] = maxBytes }
        let data = try await perform("read_file_base64", args: args)
        return try JSONDecoder().decode(String.self, from: data)
    }

    func readWorkspaceFileBase64(rootPath: String, path: String, maxBytes: Int? = nil) async throws -> String {
        var args: [String: Any] = [
            "rootPath": rootPath,
            "path": path,
        ]
        if let maxBytes { args["maxBytes"] = maxBytes }
        let data = try await perform("read_workspace_file_base64", args: args)
        return try JSONDecoder().decode(String.self, from: data)
    }

    static func downloadPaths(rootPath: String, path: String) throws -> (root: String, relative: String) {
        let root = FileLinkTarget.normalizePath(rootPath)
        var relative = FileLinkTarget.normalizePath(path)
        let prefix = root.hasSuffix("/") ? root : root + "/"
        let windows = root.hasPrefix("//") || root.dropFirst().hasPrefix(":/")
        if let range = relative.range(of: prefix, options: windows ? [.anchored, .caseInsensitive] : [.anchored]) {
            relative.removeSubrange(range)
        }
        if relative.hasPrefix("./") { relative.removeFirst(2) }
        guard !root.isEmpty, !relative.hasPrefix("/"), !relative.dropFirst().hasPrefix(":/"),
              !relative.split(separator: "/").contains("..") else {
            throw CodegAPIError(code: "bad_path", message: "文件路径与工作区不匹配", status: nil)
        }
        return (root, relative)
    }

    func downloadWorkspaceFile(rootPath: String, path: String) async throws -> Data {
        let target = try Self.downloadPaths(rootPath: rootPath, path: path)
        do {
            return try await perform("download_workspace_file", args: [
                "rootPath": target.root,
                "path": target.relative,
            ])
        } catch let error as CodegAPIError where error.status == 405 || (error.status == 404 && error.code == nil) {
            // Fallback for older servers without `/api/download_workspace_file`
            ClientLog.shared.record("download", "base64 fallback")
            let b64 = try await readWorkspaceFileBase64(rootPath: target.root, path: target.relative, maxBytes: 32_000_000)
            guard let decoded = Data(base64Encoded: b64) else {
                throw CodegAPIError(code: nil, message: "文件解码失败", status: nil)
            }
            return decoded
        }
    }

    func downloadWorkspaceDir(rootPath: String, path: String) async throws -> Data {
        let target = try Self.downloadPaths(rootPath: rootPath, path: path)
        return try await perform("download_workspace_dir", args: [
            "rootPath": target.root,
            "path": target.relative,
        ])
    }

    func disconnect(connectionId: String) async throws {
        try await callVoid("acp_disconnect", args: ["connectionId": connectionId])
    }

    func respondPermission(connectionId: String, requestId: String, optionId: String) async throws {
        do {
            try await respondTranscriptRequest(connectionId: connectionId, requestId: requestId, answer: [
                "type": "option",
                "option_id": optionId,
            ])
        } catch {
            try await callVoid("acp_respond_permission", args: [
                "connectionId": connectionId,
                "requestId": requestId,
                "optionId": optionId,
            ])
        }
    }

    func answerQuestion(
        connectionId: String,
        questionId: String,
        answers: [(questionId: String, labels: [String])],
        declined: Bool
    ) async throws {
        let items: [[String: Any]] = answers.map { item in
            ["questionId": item.questionId, "labels": item.labels]
        }
        do {
            let transcriptAnswer: [String: Any] = declined
                ? ["type": "decline"]
                : ["type": "answers", "answers": items]
            try await respondTranscriptRequest(connectionId: connectionId, requestId: questionId, answer: transcriptAnswer)
        } catch {
            try await callVoid("acp_answer_question", args: [
                "connectionId": connectionId,
                "questionId": questionId,
                "answer": [
                    "answers": items,
                    "declined": declined,
                ],
            ])
        }
    }

    func answerPlanApproval(
        connectionId: String,
        approvalId: String,
        decision: String,
        feedback: String?
    ) async throws {
        do {
            var transcriptAnswer: [String: Any]
            if decision == "approve" {
                transcriptAnswer = ["type": "option", "option_id": "approve"]
            } else {
                transcriptAnswer = ["type": "decline"]
                if let feedback, !feedback.isEmpty {
                    transcriptAnswer["message"] = feedback
                }
            }
            try await respondTranscriptRequest(
                connectionId: connectionId,
                requestId: approvalId,
                answer: transcriptAnswer
            )
        } catch {
            var answer: [String: Any] = ["decision": decision]
            if let feedback { answer["feedback"] = feedback }
            try await callVoid("acp_answer_plan_approval", args: [
                "connectionId": connectionId,
                "approvalId": approvalId,
                "answer": answer,
            ])
        }
    }

    /// 统一中途插话接口（支持所有智能体含 Grok），返回 submitted / rerouted / denied。
    func submitSessionFeedback(
        connectionId: String,
        text: String,
        blocks: [[String: Any]]? = nil,
        requestId: String? = nil
    ) async throws -> (kind: String, item: LiveFeedbackBubble?, reason: String?) {
        var args: [String: Any] = [
            "connectionId": connectionId,
            "text": text,
        ]
        if let blocks, !blocks.isEmpty {
            args["blocks"] = blocks
        }
        if let requestId, !requestId.isEmpty {
            args["requestId"] = requestId
        }
        let data = try await perform("submit_session_feedback", args: args)
        guard let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CodegAPIError(code: nil, message: "无法确认插话结果", status: nil)
        }
        let kind = dict["kind"] as? String ?? "submitted"
        let reason = dict["reason"] as? String
        let item = kind == "submitted" ? LiveFeedbackBubble(raw: dict["item"] as? [String: Any] ?? dict) : nil
        return (kind, item, reason)
    }

    func getVoiceStatus() async throws -> VoiceServerStatus {
        try await call("voice_get_status", args: [:])
    }

    func getVoiceSettings() async throws -> VoiceServerSettings {
        try await call("voice_get_settings", args: [:])
    }

    func prepareVoicePolish() async throws -> VoicePolishPrepareResponse {
        try await call("voice_polish_prepare", args: [:])
    }

    func polishVoice(
        polishId: String,
        text: String,
        before: String,
        after: String = ""
    ) async throws -> VoicePolishResponse {
        let trimmedBefore = String(before.suffix(500))
        let trimmedAfter = String(after.prefix(500))
        return try await call("voice_polish", args: [
            "request": [
                "polishId": polishId,
                "text": text,
                "before": trimmedBefore,
                "after": trimmedAfter,
            ]
        ])
    }

    func cancelVoice(id: String) async {
        guard !id.isEmpty else { return }
        try? await callVoid("voice_cancel", args: ["id": id])
    }

    // MARK: - Auxiliary Panel Git Endpoints

    func getGitBranch(path: String) async throws -> String? {
        let data = try await perform("get_git_branch", args: ["path": path])
        if isJSONNull(data) { return nil }
        return try JSONDecoder().decode(String.self, from: data)
    }

    func gitStatus(path: String) async throws -> [GitStatusEntry] {
        try await call("git_status", args: ["path": path, "showAllUntracked": true])
    }

    func gitDiff(path: String, file: String?) async throws -> String {
        var args: [String: Any] = ["path": path]
        if let file { args["file"] = file }
        return try await call("git_diff", args: args)
    }

    func gitLog(path: String, limit: Int = 30) async throws -> GitLogResult {
        try await call("git_log", args: ["path": path, "limit": limit, "withFiles": false])
    }

    func gitCommit(folderId: Int?, path: String, message: String, files: [String]) async throws -> GitCommitResult {
        var args: [String: Any] = [
            "path": path,
            "message": message,
            "files": files,
        ]
        if let folderId { args["folderId"] = folderId }
        return try await call("git_commit", args: args)
    }

    private func perform(_ command: String, args: [String: Any]) async throws -> Data {
        guard let url = Self.endpoint(baseURL: baseURL, command: command) else {
            throw CodegAPIError(code: "bad_url", message: "服务器地址无效", status: nil)
        }
        guard JSONSerialization.isValidJSONObject(args) else {
            throw CodegAPIError(code: "bad_body", message: "请求无法编码", status: nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: args, options: [])
        let (body, _) = try await send(request)
        return body
    }

    private func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let start = ProcessInfo.processInfo.systemUptime
        let route = request.url?.pathComponents.drop(while: { $0 != "api" }).dropFirst().first ?? "request"
        let operation = route.range(of: "^[a-z_]+$", options: .regularExpression) != nil ? route : "other"
        let trace = String(UUID().uuidString.prefix(6))
        ClientLog.shared.record("http", "\(trace) start \(operation)")
        var status = 0
        var bytes = 0
        var networkError = 0
        defer {
            let duration = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            ClientLog.shared.record("http", "\(trace) \(operation) status=\(status) network=\(networkError) bytes=\(bytes) ms=\(duration)")
        }
        let body: Data
        let response: URLResponse
        do {
            (body, response) = try await session.data(for: request)
        } catch is CancellationError {
            networkError = NSURLErrorCancelled
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            networkError = NSURLErrorCancelled
            throw CancellationError()
        } catch {
            networkError = (error as NSError).code
            throw CodegAPIError(code: "network", message: "网络请求失败", status: nil)
        }
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        bytes = body.count
        try throwIfNeeded(body: body, response: response)
        return (body, response)
    }

    private func throwIfNeeded(body: Data, response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard !(200..<300).contains(status) else { return }
        if status == 401 {
            throw CodegAPIError(code: "unauthorized", message: "令牌无效或已过期", status: 401)
        }
        var message = "请求失败 (\(status))"
        var code: String?
        var i18nKey: String?
        var paramsJSON: String?
        if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let text = object["message"] as? String, !text.isEmpty {
                message = text
            }
            code = object["code"] as? String
            i18nKey = (object["i18n_key"] ?? object["i18nKey"]) as? String
            if let params = object["params"],
               !(params is NSNull),
               JSONSerialization.isValidJSONObject(params),
               let encoded = try? JSONSerialization.data(withJSONObject: params, options: [.sortedKeys]),
               let text = String(data: encoded, encoding: .utf8) {
                paramsJSON = text
            }
        }
        throw CodegAPIError(
            code: code,
            message: message,
            status: status,
            i18nKey: i18nKey,
            paramsJSON: paramsJSON
        )
    }

    private func isJSONNull(_ data: Data) -> Bool {
        guard data.count < 64 else { return false }
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text == "null"
    }

    private func multipartBody(
        data: Data,
        fileName: String,
        mimeType: String,
        sessionId: String?,
        boundary: String
    ) -> Data {
        var body = Data()
        let line = "\r\n"
        if let sessionId, !sessionId.isEmpty {
            body.append(Data("--\(boundary)\(line)".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"session_id\"\(line)\(line)".utf8))
            body.append(Data(sessionId.utf8))
            body.append(Data(line.utf8))
        }
        let safeName = CodegNames.fileName(fileName).replacingOccurrences(of: "\"", with: "")
        body.append(Data("--\(boundary)\(line)".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\(line)".utf8))
        body.append(Data("Content-Type: \(mimeType)\(line)\(line)".utf8))
        body.append(data)
        body.append(Data("\(line)--\(boundary)--\(line)".utf8))
        return body
    }
}
