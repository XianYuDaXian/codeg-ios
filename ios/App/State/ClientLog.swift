import Foundation
import Combine
import UIKit

@MainActor
final class ClientLog: ObservableObject {
    static let shared = ClientLog()
    @Published private(set) var enabled: Bool
    @Published private(set) var testing = false
    var collecting: Bool { enabled || testing }
    private let defaults: UserDefaults
    private let storage: LogStorage
    private let key = "codeg.ios.clientLog"
    private var observers: [NSObjectProtocol] = []

    init(defaults: UserDefaults = .standard, folder: URL? = nil) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: key)
        storage = LogStorage(folder: folder ?? URL.cachesDirectory.appendingPathComponent("CodegDiagnostics"))
    }

    func observeLifecycle() {
        guard observers.isEmpty else { return }
        record("app", "launch")
        for (event, name) in [(UIApplication.didBecomeActiveNotification, "active"),
                              (UIApplication.willResignActiveNotification, "inactive"),
                              (UIApplication.didEnterBackgroundNotification, "background"),
                              (UIApplication.willEnterForegroundNotification, "foreground"),
                              (UIApplication.didReceiveMemoryWarningNotification, "memory warning")] {
            observers.append(NotificationCenter.default.addObserver(forName: event, object: nil, queue: .main) { _ in
                Task { @MainActor in ClientLog.shared.record("app", name) }
            })
        }
    }

    func setEnabled(_ value: Bool) {
        if !value { record("app", "logging stopped") }
        enabled = value
        defaults.set(value, forKey: key)
        if value { record("app", "logging started") }
    }

    func setTesting(_ value: Bool) {
        if !value { record("lab", "stop") }
        testing = value
        if value { record("lab", "start") }
    }

    // Only pass operation names and counters. Never pass request bodies, URLs or server error text.
    func record(_ category: String, _ event: @autoclosure () -> String) {
        guard collecting else { return }
        storage.append(category, event())
    }

    func contents() async -> String { await storage.snapshot() }
    func clear() async { await storage.clear() }
}

final class LogStorage: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.codeg.mobile.diagnostics", qos: .utility)
    private let folder: URL
    private let limit: Int
    private let clock: ISO8601DateFormatter = {
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return clock
    }()
    private var lastError: Int?
    private var current: URL { folder.appendingPathComponent("current.log") }
    private var previous: URL { folder.appendingPathComponent("previous.log") }

    init(folder: URL, limit: Int = 2_000_000) {
        self.folder = folder
        self.limit = limit
    }

    func append(_ category: String, _ event: String) {
        let now = Date()
        queue.async { [self] in
            let line = "\(clock.string(from: now)) [\(category)] \(event.prefix(300))\n"
            let data = Data(line.utf8)
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                if fm.fileExists(atPath: current.path) {
                    let size = try current.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    if size + data.count > limit {
                        if fm.fileExists(atPath: previous.path) { try fm.removeItem(at: previous) }
                        try fm.moveItem(at: current, to: previous)
                    }
                }
                if fm.fileExists(atPath: current.path) {
                    let file = try FileHandle(forWritingTo: current)
                    defer { try? file.close() }
                    try file.seekToEnd()
                    try file.write(contentsOf: data)
                } else {
                    try data.write(to: current, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
            } catch { lastError = (error as NSError).code }
        }
    }

    func snapshot() async -> String {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let text = [previous, current].compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
                continuation.resume(returning: text + (lastError.map { "日志写入错误：\($0)" } ?? ""))
            }
        }
    }

    func clear() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                lastError = nil
                for file in [previous, current] where FileManager.default.fileExists(atPath: file.path) {
                    do { try FileManager.default.removeItem(at: file) }
                    catch { lastError = (error as NSError).code }
                }
                continuation.resume()
            }
        }
    }
}
