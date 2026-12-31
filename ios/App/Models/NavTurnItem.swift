import Foundation

struct LiveNavMessage: Equatable, Sendable {
    let id: String
    let messageId: String?
    let text: String
    let hasImage: Bool
}

extension ChatSession {
    var liveNavMessages: [LiveNavMessage] {
        var messages: [LiveNavMessage] = []
        if pendingUserText?.isEmpty == false || !pendingUserImages.isEmpty {
            messages.append(.init(id: NavTurnItem.pendingID, messageId: promptMessageId,
                                  text: pendingUserText ?? "", hasImage: !pendingUserImages.isEmpty))
        }
        for block in liveBlocks {
            if case .steering(let note) = block.kind, note.isVisible {
                messages.append(.init(id: block.id, messageId: note.id, text: note.text, hasImage: !note.images.isEmpty))
            }
        }
        return messages
    }
}

struct NavTurnItem: Identifiable, Sendable {
    static let pendingID = "chat-pending-user"
    let id: String
    let index: Int
    let preview: String
    let hasImage: Bool

    static func build(earlier: [MessageTurn], loaded: [MessageTurn], live: [LiveNavMessage],
                      inFlight: String?) -> [NavTurnItem] {
        // 当大纲覆盖全会话（包括当前窗口之后）时，按大纲原始时间顺序合入已加载完整消息，
        // 避免分窗回看历史时窗口内消息错位排到列表末尾。
        let orderedTurns: [MessageTurn]
        if earlier.isEmpty {
            orderedTurns = loaded
        } else {
            var loadedById: [String: MessageTurn] = [:]
            loadedById.reserveCapacity(loaded.count)
            for turn in loaded { loadedById[turn.id] = turn }
            var merged: [MessageTurn] = []
            merged.reserveCapacity(max(earlier.count, loaded.count))
            var used = Set<String>()
            for turn in earlier {
                if let full = loadedById[turn.id] {
                    merged.append(full)
                    used.insert(full.id)
                } else {
                    merged.append(turn)
                }
            }
            for turn in loaded where !used.contains(turn.id) {
                merged.append(turn)
            }
            orderedTurns = merged
        }
        var seen = Set<String>()
        var result: [NavTurnItem] = []
        func append(_ id: String, text: String, hasImage: Bool) {
            guard seen.insert(id).inserted else { return }
            let cleaned = CodegPlainText.cleanSummary(UserMessageSanitizer.clean(text), maxChars: 90)
            let preview = cleaned.isEmpty ? (hasImage ? "[图片消息]" : "（空消息）") : cleaned
            result.append(.init(id: id, index: result.count + 1, preview: preview, hasImage: hasImage))
        }
        var persisted = Set<String>()
        for turn in orderedTurns where turn.role == "user" {
            var text: [String] = []
            var image = false
            for block in turn.blocks {
                switch block {
                case .text(let value): text.append(value)
                case .image: image = true
                default: break
                }
            }
            persisted.insert(turn.id)
            persisted.insert(turn.actionTurnId)
            let combined = text.joined(separator: "\n")
            let cleaned = UserMessageSanitizer.clean(combined)
            // 纯跨智能体交接上下文或系统自动续接指令不是用户提问，跳过不录入消息导航。
            if cleaned.isEmpty && !image { continue }
            append(turn.id, text: combined, hasImage: image)
        }
        for message in live {
            if let id = message.messageId, persisted.contains(id) { continue }
            if message.id == pendingID, let inFlight, persisted.contains(inFlight) { continue }
            append(message.id, text: message.text, hasImage: message.hasImage)
        }
        return result
    }
}
