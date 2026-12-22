import Foundation

/// Records requests to build a lab view. WidgetKit decides whether to present it.
enum IslandLabReceipt: String, CaseIterable {
    case island, lock

    private var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.app.codeg.mobile")?
            .appendingPathComponent("lab-\(rawValue).txt")
    }

    func record(_ attributes: CodegActivityAttributes) {
        guard attributes.sessionId == "island-lab", let file,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return }
        let data = Data("\(attributes.serverId):\(build)".utf8)
        if (try? Data(contentsOf: file)) != data { try? data.write(to: file, options: .atomic) }
    }

    func version(for run: String) -> String? {
        guard let file, let text = try? String(contentsOf: file, encoding: .utf8),
              text.hasPrefix(run + ":") else { return nil }
        return Int(text.dropFirst(run.count + 1)).map { String($0) }
    }
}
