import Foundation

struct CodegAPIError: Error, LocalizedError, Equatable {
    let code: String?
    let message: String
    let status: Int?

    var errorDescription: String? { message }
}

@MainActor
final class CodegClient {
    let baseURL: String
    let token: String
    private let session: URLSession

    init(baseURL: String, token: String) {
        self.baseURL = baseURL
        self.token = token
        let configuration = URLSessionConfiguration.ephemeral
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
            return try CodegJSON.decoder.decode(type, from: data)
        } catch let error as CodegAPIError {
            throw error
        } catch {
            throw CodegAPIError(code: "decode", message: "响应无法解析", status: nil)
        }
    }

    func callVoid(_ command: String, args: [String: Any] = [:]) async throws {
        _ = try await perform(command, args: args)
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
            return try CodegJSON.plainDecoder.decode(CodegAttachmentResult.self, from: body)
        } catch {
            throw CodegAPIError(code: "decode", message: "响应无法解析", status: nil)
        }
    }

    func listAllFolderDetails() async throws -> [FolderDetail] {
        try await call("list_all_folder_details")
    }

    func listAllConversations(search: String? = nil) async throws -> [DbConversationSummary] {
        var args: [String: Any] = [
            "folderIds": NSNull(),
            "agentType": NSNull(),
            "sortBy": NSNull(),
            "status": NSNull(),
            "includeChildren": NSNull(),
            "searchMessages": NSNull(),
        ]
        if let search, !search.isEmpty {
            args["search"] = search
        } else {
            args["search"] = NSNull()
        }
        return try await call("list_all_conversations", args: args)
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

    func connect(agentType: String, workingDir: String?, sessionId: String?) async throws -> String {
        var args: [String: Any] = [
            "agentType": agentType,
            "workingDir": NSNull(),
            "sessionId": NSNull(),
            "preferredModeId": NSNull(),
            "preferredConfigValues": NSNull(),
        ]
        if let workingDir { args["workingDir"] = workingDir }
        if let sessionId { args["sessionId"] = sessionId }
        return try await call("acp_connect", args: args)
    }

    func createChatConversation(agentType: String, title: String? = nil) async throws -> CreateChatConversationResult {
        var args: [String: Any] = ["agentType": agentType]
        if let title { args["title"] = title }
        return try await call("create_chat_conversation", args: args)
    }

    func prompt(
        connectionId: String,
        blocks: [[String: Any]],
        folderId: Int?,
        conversationId: Int?,
        clientMessageId: String?
    ) async throws {
        var args: [String: Any] = [
            "connectionId": connectionId,
            "blocks": blocks,
        ]
        if let folderId { args["folderId"] = folderId }
        if let conversationId { args["conversationId"] = conversationId }
        if let clientMessageId { args["clientMessageId"] = clientMessageId }
        try await callVoid("acp_prompt", args: args)
    }

    func cancel(connectionId: String) async throws {
        try await callVoid("acp_cancel", args: ["connectionId": connectionId])
    }

    func disconnect(connectionId: String) async throws {
        try await callVoid("acp_disconnect", args: ["connectionId": connectionId])
    }

    func respondPermission(connectionId: String, requestId: String, optionId: String) async throws {
        try await callVoid("acp_respond_permission", args: [
            "connectionId": connectionId,
            "requestId": requestId,
            "optionId": optionId,
        ])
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
        try await callVoid("acp_answer_question", args: [
            "connectionId": connectionId,
            "questionId": questionId,
            "answer": [
                "answers": items,
                "declined": declined,
            ],
        ])
    }

    func answerPlanApproval(
        connectionId: String,
        approvalId: String,
        decision: String,
        feedback: String?
    ) async throws {
        var answer: [String: Any] = ["decision": decision]
        if let feedback { answer["feedback"] = feedback }
        try await callVoid("acp_answer_plan_approval", args: [
            "connectionId": connectionId,
            "approvalId": approvalId,
            "answer": answer,
        ])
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
        let body: Data
        let response: URLResponse
        do {
            (body, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw CodegAPIError(code: "network", message: "网络请求失败", status: nil)
        }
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
        if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let text = object["message"] as? String, !text.isEmpty {
                message = text
            }
            code = object["code"] as? String
        }
        throw CodegAPIError(code: code, message: message, status: status)
    }

    private func isJSONNull(_ data: Data) -> Bool {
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
        let safeName = fileName.replacingOccurrences(of: "\"", with: "")
        body.append(Data("--\(boundary)\(line)".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\(line)".utf8))
        body.append(Data("Content-Type: \(mimeType)\(line)\(line)".utf8))
        body.append(data)
        body.append(Data("\(line)--\(boundary)--\(line)".utf8))
        return body
    }
}
