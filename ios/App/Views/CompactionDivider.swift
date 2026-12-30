import SwiftUI

enum ContextCompaction {
    static func matches(_ name: String) -> Bool {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "context_compaction", "context compaction", "context compacted", "compacting context": return true
        default: return false
        }
    }

    static func marked(_ raw: [String: Any]) -> Bool {
        for key in ["meta", "_meta"] {
            guard let meta = raw[key] as? [String: Any] else { continue }
            let air = (meta["jetbrains"] as? [String: Any])?["air"] as? [String: Any]
            guard let marker = meta["contextCompaction"] ?? air?["contextCompaction"] else { continue }
            if marker as? Bool == true { return true }
            if let version = (marker as? [String: Any])?["version"] as? Int, version >= 1 { return true }
        }
        return false
    }

    static func active(_ status: String) -> Bool {
        ["", "in_progress", "pending", "running", "started"].contains(status.lowercased())
    }

    static func statusText(status: String, isError: Bool = false) -> String {
        if isError { return "上下文压缩失败" }
        switch status.lowercased() {
        case "failed", "error": return "上下文压缩失败"
        case "cancelled", "canceled": return "上下文压缩已停止"
        default: return active(status) ? "正在压缩上下文…" : "上下文已压缩"
        }
    }
}

struct CompactionDivider: View {
    let status: String
    @Environment(\.codegPalette) private var palette
    private var title: String {
        ContextCompaction.statusText(status: status)
    }
    var body: some View {
        HStack(spacing: 12) {
            Rectangle().fill(palette.border).frame(height: 0.5)
            Label(title, systemImage: "archivebox").fixedSize()
            Rectangle().fill(palette.border).frame(height: 0.5)
        }
        .font(CodegTheme.caption)
        .foregroundStyle(palette.textSecondary)
        .padding(.vertical, 8)
    }
}

struct CompactionMarker: Decodable {
    private enum Keys: String, CodingKey { case contextCompaction }
    private struct Payload: Decodable { let version: Int }
    let marked: Bool

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        marked = (try? values.decode(Bool.self, forKey: .contextCompaction)) == true
            || ((try? values.decode(Payload.self, forKey: .contextCompaction))?.version ?? 0) >= 1
    }
}

struct CompactionSection: Identifiable {
    let id: Int
    var blocks: [ContentBlock] = []
    var status: String?

    static func split(_ blocks: [ContentBlock]) -> [Self] {
        var sections = [Self(id: 0)]
        var boundaries: [String: Int] = [:]
        for block in blocks {
            switch block {
            case .toolUse(let id, let name, _, let status, _) where ContextCompaction.matches(name):
                if let id { boundaries[id] = sections.count - 1 }
                sections[sections.count - 1].status = status.flatMap { ContextCompaction.active($0) ? nil : $0 } ?? "completed"
                sections.append(Self(id: sections.count))
            case .toolResult(let id, _, let failed, _) where id.flatMap({ boundaries[$0] }) != nil:
                if let id, let index = boundaries[id] { sections[index].status = failed ? "failed" : "completed" }
            default:
                sections[sections.count - 1].blocks.append(block)
            }
        }
        return sections
    }
}
