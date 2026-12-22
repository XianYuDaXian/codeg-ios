import Foundation
import UserNotifications

enum IslandReply {
    static let category = "codeg.compose"
    static let action = "codeg.send"
    @MainActor static var send: ((String, String, String, String, String) async -> Bool)?

    static func register() {
        let input = UNTextInputNotificationAction(identifier: action, title: "回复", options: [.authenticationRequired],
                                                  textInputButtonTitle: "发送", textInputPlaceholder: "输入消息…")
        let item = UNNotificationCategory(identifier: category, actions: [input], intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current().setNotificationCategories([item])
    }

    static func present(_ server: String, _ session: String, _ connection: String, _ question: String,
                        title: String, body: String, interactive: Bool = true) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if interactive { content.categoryIdentifier = category }
        content.userInfo = ["serverId": server, "sessionId": session, "connectionId": connection, "questionId": question]
        content.interruptionLevel = .active
        let request = UNNotificationRequest(identifier: "compose.\(server).\(session)", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    @MainActor static func receive(_ server: String, _ session: String, _ connection: String,
                                   _ question: String, _ text: String, _ date: Date) async {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if Date().timeIntervalSince(date) <= 300,
           await send?(server, session, connection, question, clean) == true { return }
        await present(server, session, connection, question, title: "Codeg · 发送未确认",
                      body: "请打开原会话检查连接和提问状态。", interactive: false)
    }
}
