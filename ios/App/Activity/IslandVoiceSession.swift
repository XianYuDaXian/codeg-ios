import Foundation

struct IslandVoiceSession {
    let serverId: String
    let sessionId: String
    let connectionId: String
    let questionId: String
    let token = UUID().uuidString
    var draft = ""
    var started: Date?
    var stage: IslandVoice.Stage = .starting

    func matches(_ server: String, _ session: String, _ connection: String) -> Bool {
        server == serverId && session == sessionId && connection == connectionId
    }
}
