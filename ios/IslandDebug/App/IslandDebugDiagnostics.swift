import ActivityKit
import Foundation
import WidgetKit

struct IslandDebugLogEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let level: String
    let message: String

    init(id: UUID = UUID(), timestamp: Date = Date(), level: String, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.message = message
    }

    var formattedTime: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f.string(from: timestamp)
    }
}

struct IslandDebugDiagnosticSnapshot: Equatable, Sendable {
    var collectedAt: Date
    var bundleId: String
    var appVersion: String
    var buildNumber: String
    var bundlePath: String
    var installLocationKind: String
    var deviceModel: String
    var osVersion: String
    var supportsLiveActivitiesPlist: Bool
    var supportsFrequentUpdatesPlist: Bool
    var areActivitiesEnabled: Bool
    var frequentPushesEnabled: Bool
    var activeActivityCount: Int
    var activeActivityId: String?
    var activeActivityState: String
    var widgetExtensionFound: Bool
    var widgetBundleId: String?
    var widgetBuildVersion: String?
    var widgetExtensionPoint: String?
    var widgetExecutableExists: Bool
    var widgetVersionMatchesHost: Bool
    var appGroupAvailable: Bool
    var heartbeat: IslandDebugHeartbeatRecord
    var widgetCenterStatus: String
    var lastErrorSummary: String?
    var hints: [String]
}

enum IslandDebugDiagnosticsCollector {
    static func collect(
        activeActivityId: String?,
        activeActivityState: String,
        lastErrorSummary: String?,
        widgetCenterStatus: String
    ) -> IslandDebugDiagnosticSnapshot {
        let main = Bundle.main
        let info = main.infoDictionary ?? [:]
        let bundleId = main.bundleIdentifier ?? "(unknown)"
        let appVersion = info["CFBundleShortVersionString"] as? String ?? "?"
        let buildNumber = info["CFBundleVersion"] as? String ?? "?"
        let bundlePath = main.bundlePath
        let supportsLA = (info["NSSupportsLiveActivities"] as? Bool) ?? false
        let supportsFrequent = (info["NSSupportsLiveActivitiesFrequentUpdates"] as? Bool) ?? false

        let auth = ActivityAuthorizationInfo()
        let activeCount = Activity<IslandDebugAttributes>.activities.count

        // Inspect embedded WidgetKit extension inside PlugIns/
        let appexURL = main.builtInPlugInsURL?.appendingPathComponent("CodegIslandDebugWidget.appex")
        let fm = FileManager.default
        var widgetFound = false
        var widgetBundleId: String?
        var widgetBuild: String?
        var widgetExtPoint: String?
        var widgetExecExists = false

        if let appexURL, fm.fileExists(atPath: appexURL.path) {
            widgetFound = true
            let plistURL = appexURL.appendingPathComponent("Info.plist")
            if let data = try? Data(contentsOf: plistURL),
               let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                widgetBundleId = dict["CFBundleIdentifier"] as? String
                widgetBuild = dict["CFBundleVersion"] as? String
                if let ext = dict["NSExtension"] as? [String: Any] {
                    widgetExtPoint = ext["NSExtensionPointIdentifier"] as? String
                }
                if let execName = dict["CFBundleExecutable"] as? String {
                    widgetExecExists = fm.isReadableFile(atPath: appexURL.appendingPathComponent(execName).path)
                }
            }
        }

        let appGroupAvailable = fm.containerURL(forSecurityApplicationGroupIdentifier: IslandDebugConstants.appGroupId) != nil
        let heartbeat = IslandDebugHeartbeat.read()
        let installKind = classifyInstallPath(bundlePath)
        let versionMatches = (widgetBuild != nil && widgetBuild == buildNumber)

        var snapshot = IslandDebugDiagnosticSnapshot(
            collectedAt: Date(),
            bundleId: bundleId,
            appVersion: appVersion,
            buildNumber: buildNumber,
            bundlePath: bundlePath,
            installLocationKind: installKind,
            deviceModel: hardwareModel(),
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            supportsLiveActivitiesPlist: supportsLA,
            supportsFrequentUpdatesPlist: supportsFrequent,
            areActivitiesEnabled: auth.areActivitiesEnabled,
            frequentPushesEnabled: auth.frequentPushesEnabled,
            activeActivityCount: activeCount,
            activeActivityId: activeActivityId,
            activeActivityState: activeActivityState,
            widgetExtensionFound: widgetFound,
            widgetBundleId: widgetBundleId,
            widgetBuildVersion: widgetBuild,
            widgetExtensionPoint: widgetExtPoint,
            widgetExecutableExists: widgetExecExists,
            widgetVersionMatchesHost: versionMatches,
            appGroupAvailable: appGroupAvailable,
            heartbeat: heartbeat,
            widgetCenterStatus: widgetCenterStatus,
            lastErrorSummary: lastErrorSummary,
            hints: []
        )
        snapshot.hints = buildHints(for: snapshot)
        return snapshot
    }

    static func probeWidgetCenter() async -> String {
        await withCheckedContinuation { continuation in
            WidgetCenter.shared.getCurrentConfigurations { result in
                switch result {
                case .success(let infos):
                    continuation.resume(returning: "正常（当前桌面小组件配置数：\(infos.count)）")
                case .failure(let error):
                    let ns = error as NSError
                    continuation.resume(returning: "查询失败（\(ns.domain) #\(ns.code)：\(ns.localizedDescription)）")
                }
            }
        }
    }

    static func classifyInstallPath(_ path: String) -> String {
        if path.contains(".jbroot-") && path.contains("/Applications/") {
            return "RootHide jbroot/Applications (.deb)"
        }
        if path.range(of: "/containers/Bundle/Application/", options: .caseInsensitive) != nil {
            return "标准用户容器 (TrollStore / IPA / Xcode)"
        }
        if path.hasPrefix("/Applications/") {
            return "系统 /Applications"
        }
        if path.contains("CoreSimulator") {
            return "iOS Simulator"
        }
        return "其他路径"
    }

    static func describeError(_ error: Error) -> String {
        let ns = error as NSError
        var parts = ["[\(type(of: error))] \(ns.domain) (code=\(ns.code)): \(ns.localizedDescription)"]
        if let reason = ns.localizedFailureReason, !reason.isEmpty {
            parts.append("reason=\(reason)")
        }
        return parts.joined(separator: " | ")
    }

    static func buildHints(for s: IslandDebugDiagnosticSnapshot) -> [String] {
        var hints: [String] = []
        if !s.supportsLiveActivitiesPlist {
            hints.append("主 App Info.plist 缺少 NSSupportsLiveActivities=true。")
        }
        if !s.areActivitiesEnabled {
            hints.append("系统返回 areActivitiesEnabled=false：请检查「设置 → Island Debug → 实时活动」是否开启；若设置里无此开关，说明系统未识别该路径的实时活动声明。")
        }
        if !s.widgetExtensionFound {
            hints.append("未找到内嵌扩展 PlugIns/CodegIslandDebugWidget.appex，请核实打包脚本输出。")
        } else {
            if s.widgetExtensionPoint != "com.apple.widgetkit-extension" {
                hints.append("扩展 NSExtensionPointIdentifier 不是 com.apple.widgetkit-extension。")
            }
            if !s.widgetExecutableExists {
                hints.append("扩展二进制缺失或不可读，检查 ldid 签名与包权限。")
            }
            if !s.widgetVersionMatchesHost {
                hints.append("主 App (build \(s.buildNumber)) 与扩展 (build \(s.widgetBuildVersion ?? "?")) 版本号不一致，可能导致 chronod 缓存异常。")
            }
        }
        if !s.appGroupAvailable {
            hints.append("独立 App Group (\(IslandDebugConstants.appGroupId)) 容器不可用：这不影响 Activity.request 调用，但无法读取扩展渲染心跳（可能因安装方式未保留 ldid entitlements）。")
        }
        if s.activeActivityCount > 0 && s.heartbeat.renderCount == 0 {
            if s.installLocationKind.contains("RootHide") {
                hints.append("Activity.request 已成功且活动存活，但尚未收到扩展渲染心跳：在 RootHide jbroot/Applications 下，chronod/pluginkit 可能未自动索引 .deb 内的 .appex。建议先检查锁屏/灵动岛是否显示；若完全不显示，可尝试 uicache + 注销桌面，或改用同构未签名 IPA 对比验证是否为安装容器限制。")
            } else {
                hints.append("活动已创建但未记录到扩展渲染心跳：请锁屏或回到桌面触发系统渲染后再点「刷新诊断」。")
            }
        }
        if let err = s.lastErrorSummary, !err.isEmpty {
            if err.lowercased().contains("visibility") || err.lowercased().contains("foreground") {
                hints.append("iOS 要求 Activity.request 必须在前台调用，请保持 App 在前台再点启动。")
            } else if err.lowercased().contains("disabled") || err.lowercased().contains("not enabled") {
                hints.append("系统拒绝创建实时活动：请检查设置中的实时活动开关，以及系统是否允许当前安装路径的 App 发起 Live Activity。")
            } else {
                hints.append("创建/更新实时活动报错，请复制下方完整诊断报告结合错误码排查。")
            }
        }
        if hints.isEmpty {
            hints.append("未检测到明显配置异常。启动后可上滑回桌面观察紧凑/最小态，长按灵动岛观察展开态与按钮回传，锁屏观察横幅样式。")
        }
        return hints
    }

    static func formatReport(
        snapshot s: IslandDebugDiagnosticSnapshot,
        logs: [IslandDebugLogEntry]
    ) -> String {
        var lines: [String] = []
        lines.append("=== Codeg Island Debug 诊断报告 ===")
        lines.append("Bundle ID: \(s.bundleId)")
        lines.append("Version: \(s.appVersion) (\(s.buildNumber))")
        lines.append("Device: \(s.deviceModel) | \(s.osVersion)")
        lines.append("Install Kind: \(s.installLocationKind)")
        lines.append("Bundle Path: \(s.bundlePath)")
        lines.append("Plist LiveActivities: \(s.supportsLiveActivitiesPlist) | FrequentUpdates: \(s.supportsFrequentUpdatesPlist)")
        lines.append("ActivityAuth: enabled=\(s.areActivitiesEnabled) frequentPushes=\(s.frequentPushesEnabled)")
        lines.append("Active Activities: count=\(s.activeActivityCount) id=\(s.activeActivityId ?? "none") state=\(s.activeActivityState)")
        lines.append("Widget Extension: found=\(s.widgetExtensionFound) id=\(s.widgetBundleId ?? "nil") build=\(s.widgetBuildVersion ?? "nil") point=\(s.widgetExtensionPoint ?? "nil") exec=\(s.widgetExecutableExists)")
        lines.append("App Group (\(IslandDebugConstants.appGroupId)): available=\(s.appGroupAvailable)")
        lines.append("Widget Heartbeat: count=\(s.heartbeat.renderCount) surface=\(s.heartbeat.lastRenderSurface ?? "none") frame=\(s.heartbeat.lastRenderFrameTag ?? "none")")
        lines.append("Last Intent Heartbeat: \(s.heartbeat.lastIntentAction ?? "none")")
        lines.append("WidgetCenter Probe: \(s.widgetCenterStatus)")
        if let err = s.lastErrorSummary {
            lines.append("Last Error: \(err)")
        }
        lines.append("--- 诊断建议 ---")
        for (idx, hint) in s.hints.enumerated() {
            lines.append("\(idx + 1). \(hint)")
        }
        lines.append("--- 最近事件日志 (\(logs.count)) ---")
        for entry in logs.prefix(30) {
            lines.append("[\(entry.formattedTime)] [\(entry.level)] \(entry.message)")
        }
        return lines.joined(separator: "\n")
    }

    private static func hardwareModel() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let mirror = Mirror(reflecting: systemInfo.machine)
        let identifier = mirror.children.reduce(into: "") { acc, element in
            guard let value = element.value as? Int8, value != 0 else { return }
            acc.append(String(UnicodeScalar(UInt8(value))))
        }
        return identifier.isEmpty ? "unknown" : identifier
    }
}
