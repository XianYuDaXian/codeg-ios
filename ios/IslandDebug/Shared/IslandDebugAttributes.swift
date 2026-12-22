import ActivityKit
import Foundation
import SwiftUI

enum IslandDebugConstants {
    static let appBundleId = "app.codeg.islanddebug"
    static let panelTag = "D223"
    static let widgetBundleId = "app.codeg.islanddebug.panel223"
    static let appGroupId = "group.app.codeg.islanddebug"
    static let urlScheme = "codeg-island-debug"
    static let packageId = "app.codeg.islanddebug"
}

enum IslandDebugState {
    static let running = "running"
    static let waiting = "waiting"
    static let completed = "completed"
    static let failed = "failed"
    static let cancelled = "cancelled"

    static let all: [String] = [running, waiting, completed, failed, cancelled]

    static func isLive(_ state: String) -> Bool {
        state == running || state == waiting
    }

    static func isTerminal(_ state: String) -> Bool {
        state == completed || state == failed || state == cancelled
    }

    static func title(for state: String) -> String {
        switch state {
        case waiting: return "等待授权确认（模拟）"
        case completed: return "模拟任务已完成"
        case failed: return "模拟任务失败"
        case cancelled: return "模拟任务已终止"
        default: return "模拟任务运行中"
        }
    }

    static func compact(for state: String) -> String {
        switch state {
        case waiting: return "待确认"
        case completed: return "已完成"
        case failed: return "失败"
        case cancelled: return "已停"
        default: return "运行中"
        }
    }

    static func symbol(for state: String) -> String {
        switch state {
        case waiting: return "exclamationmark.shield.fill"
        case completed: return "checkmark.circle.fill"
        case failed: return "xmark.octagon.fill"
        case cancelled: return "stop.circle.fill"
        default: return "sparkles"
        }
    }

    static func accentColor(for state: String, isRecordingVoice: Bool = false) -> Color {
        if isRecordingVoice {
            return Color(red: 1.0, green: 0.27, blue: 0.23)
        }
        switch state {
        case waiting: return Color(red: 0.96, green: 0.65, blue: 0.14)
        case completed: return Color(red: 0.20, green: 0.78, blue: 0.35)
        case failed: return Color(red: 1.0, green: 0.27, blue: 0.23)
        case cancelled: return Color.gray
        default: return Color(red: 0.88, green: 0.48, blue: 0.32)
        }
    }
}

enum IslandDebugAgent: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case agy
    case claude
    case codex
    case gemini
    case grok
    case assistant

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .agy: return "AGY"
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .gemini: return "Gemini"
        case .grok: return "Grok"
        case .assistant: return "助手"
        }
    }

    var symbolName: String {
        switch self {
        case .agy: return "sparkle"
        case .claude: return "asterisk"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .gemini: return "diamond.fill"
        case .grok: return "bolt.fill"
        case .assistant: return "waveform.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .agy: return Color(red: 0.36, green: 0.62, blue: 1.0)
        case .claude: return Color(red: 0.88, green: 0.48, blue: 0.32)
        case .codex: return Color(red: 0.25, green: 0.78, blue: 0.58)
        case .gemini: return Color(red: 0.56, green: 0.48, blue: 1.0)
        case .grok: return Color(red: 0.94, green: 0.94, blue: 0.96)
        case .assistant: return Color(red: 0.96, green: 0.64, blue: 0.20)
        }
    }
}

struct IslandDebugStyle: Codable, Hashable, Sendable {
    var fontSize: Double
    var iconSize: Double
    var fadeStart: Double
    var showDebugStrip: Bool

    static let standard = IslandDebugStyle(
        fontSize: 12,
        iconSize: 19,
        fadeStart: 0.80,
        showDebugStrip: true
    )

    static let compact = IslandDebugStyle(
        fontSize: 11,
        iconSize: 16,
        fadeStart: 0.72,
        showDebugStrip: false
    )

    static let bold = IslandDebugStyle(
        fontSize: 14,
        iconSize: 22,
        fadeStart: 0.86,
        showDebugStrip: true
    )

    var clampedFont: CGFloat { CGFloat(min(16, max(10, fontSize))) }
    var clampedIcon: CGFloat { CGFloat(min(24, max(14, iconSize))) }
    var clampedFade: CGFloat { CGFloat(min(1.0, max(0.25, fadeStart))) }
}

// A distinct ActivityKit type keeps previous widgets from matching new requests.
typealias IslandDebugAttributes = IslandPanel223Attributes
struct IslandPanel223Attributes: ActivityAttributes, Sendable {
    struct ContentState: Codable, Hashable, Sendable {
        var revision: Int
        var stepIndex: Int
        var totalSteps: Int
        var streamChunk: Int
        var activityState: String
        var startedAt: Double
        var updatedAt: Double
        var sessionTitle: String
        var agent: IslandDebugAgent
        var phaseLabel: String
        var commandDescription: String?
        var pendingActionTitle: String?
        var summaryText: String
        var promptSuggestion: String?
        var isRecordingVoice: Bool
        var style: IslandDebugStyle

        var isLive: Bool {
            IslandDebugState.isLive(activityState) || isRecordingVoice
        }

        var compactPhase: String {
            if isRecordingVoice { return "录音" }
            guard activityState == IslandDebugState.running else {
                return IslandDebugState.compact(for: activityState)
            }
            if let cmd = commandDescription, !cmd.isEmpty { return "命令" }
            if phaseLabel.contains("思考") { return "思考" }
            if phaseLabel.contains("回复") || phaseLabel.contains("流式") { return "回复" }
            return "执行"
        }

        var usableSuggestion: String? {
            guard activityState == IslandDebugState.completed,
                  let promptSuggestion else { return nil }
            let trimmed = promptSuggestion.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        var progressRatio: Double {
            guard totalSteps > 0 else { return 0 }
            let completed = min(max(stepIndex + 1, 0), totalSteps)
            return Double(completed) / Double(totalSteps)
        }

        var frameTag: String {
            "r\(revision).\(stepIndex + 1)/\(max(1, totalSteps))#\(streamChunk)"
        }

        var timerStartDate: Date {
            let originMs = startedAt > 0 ? startedAt : updatedAt
            return min(Date(timeIntervalSince1970: originMs / 1000.0), Date())
        }

        var updatedClockString: String {
            let date = Date(timeIntervalSince1970: updatedAt / 1000.0)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "HH:mm:ss"
            return formatter.string(from: date)
        }
    }

    var debugSessionId: String
    var scenarioId: String
}

struct IslandDebugLinkTarget: Equatable, Sendable {
    var action: String
    var scenarioId: String?
}

enum IslandDebugLink {
    static func url(action: String, scenarioId: String? = nil) -> URL? {
        guard !action.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = IslandDebugConstants.urlScheme
        components.host = "open"
        var items = [URLQueryItem(name: "action", value: action)]
        if let scenarioId, !scenarioId.isEmpty {
            items.append(URLQueryItem(name: "scenario", value: scenarioId))
        }
        components.queryItems = items
        return components.url
    }

    static func parse(_ url: URL) -> IslandDebugLinkTarget? {
        guard url.scheme?.lowercased() == IslandDebugConstants.urlScheme else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let action = components.queryItems?.first(where: { $0.name == "action" })?.value ?? "open"
        let scenarioId = components.queryItems?.first(where: { $0.name == "scenario" })?.value
        return IslandDebugLinkTarget(action: action, scenarioId: scenarioId)
    }
}

struct IslandDebugHeartbeatRecord: Equatable, Sendable {
    var lastRenderTimestamp: Double?
    var lastRenderSurface: String?
    var lastRenderFrameTag: String?
    var renderCount: Int
    var lastIntentTimestamp: Double?
    var lastIntentAction: String?
}

/// Lightweight diagnostic heartbeat written by the widget extension and read by the host app
/// via the standalone debug App Group container. Fails silently if the container is unavailable.
enum IslandDebugHeartbeat {
    private static let kRenderTs = "islanddebug.render.ts"
    private static let kRenderSurface = "islanddebug.render.surface"
    private static let kRenderFrame = "islanddebug.render.frame"
    private static let kRenderCount = "islanddebug.render.count"
    private static let kIntentTs = "islanddebug.intent.ts"
    private static let kIntentAction = "islanddebug.intent.action"

    private static func defaults() -> UserDefaults? {
        UserDefaults(suiteName: IslandDebugConstants.appGroupId)
    }

    static func recordRender(surface: String, frameTag: String) {
        guard let ud = defaults() else { return }
        ud.set(Date().timeIntervalSince1970, forKey: kRenderTs)
        ud.set(surface, forKey: kRenderSurface)
        ud.set(frameTag, forKey: kRenderFrame)
        ud.set(ud.integer(forKey: kRenderCount) + 1, forKey: kRenderCount)
    }

    static func recordIntent(action: String) {
        guard let ud = defaults() else { return }
        ud.set(Date().timeIntervalSince1970, forKey: kIntentTs)
        ud.set(action, forKey: kIntentAction)
    }

    static func read() -> IslandDebugHeartbeatRecord {
        guard let ud = defaults() else {
            return IslandDebugHeartbeatRecord(
                lastRenderTimestamp: nil,
                lastRenderSurface: nil,
                lastRenderFrameTag: nil,
                renderCount: 0,
                lastIntentTimestamp: nil,
                lastIntentAction: nil
            )
        }
        let renderTs = ud.double(forKey: kRenderTs)
        let intentTs = ud.double(forKey: kIntentTs)
        return IslandDebugHeartbeatRecord(
            lastRenderTimestamp: renderTs > 0 ? renderTs : nil,
            lastRenderSurface: ud.string(forKey: kRenderSurface),
            lastRenderFrameTag: ud.string(forKey: kRenderFrame),
            renderCount: ud.integer(forKey: kRenderCount),
            lastIntentTimestamp: intentTs > 0 ? intentTs : nil,
            lastIntentAction: ud.string(forKey: kIntentAction)
        )
    }

    static func reset() {
        guard let ud = defaults() else { return }
        for key in [kRenderTs, kRenderSurface, kRenderFrame, kRenderCount, kIntentTs, kIntentAction] {
            ud.removeObject(forKey: key)
        }
    }
}
