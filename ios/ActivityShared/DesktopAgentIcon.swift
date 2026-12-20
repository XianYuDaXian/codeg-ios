import SwiftUI

/// Rendered from the desktop client's src/components/agent-icon.tsx (blob b835df51).
/// The shared catalog preserves COLOR_ICONS as originals and MONO_ICONS as templates.
struct DesktopAgentIcon: View {
    static let types = [
        "claude_code", "codex", "gemini", "open_claw", "kimi_code", "minimax_code", "pi",
        "deepseek", "kiro", "zcode", "trae", "command_code", "open_code", "cline", "hermes",
        "code_buddy", "grok", "cursor", "qoder", "antigravity"
    ]
    private static let aliases = Dictionary(uniqueKeysWithValues: types.map { ($0.replacingOccurrences(of: "_", with: ""), $0) })

    static func type(for name: String) -> String? {
        let key = name.lowercased().filter { $0.isLetter || $0.isNumber }
        if let exact = aliases[key] { return exact }
        switch key {
        case "agy", "googleantigravity", "antigravitycli", "googleantigravitycli": return "antigravity"
        case "grokbuild", "xaigrok", "grokcli": return "grok"
        case "openaicodex", "openaicodexcli": return "codex"
        case "claude": return "claude_code"
        case "kimi": return "kimi_code"
        default: return key.hasSuffix("cli") ? aliases[String(key.dropLast(3))] : nil
        }
    }

    let agent: String
    let size: CGFloat

    var body: some View {
        Group {
            if let type = Self.type(for: agent) {
                Image("agent-" + type).resizable().scaledToFit()
            } else {
                Text(String(agent.prefix(1)).uppercased()).font(.system(size: size * 0.76, weight: .bold))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
