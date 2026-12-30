import Foundation

enum InboxKind: String, Codable {
    case file
    case text
    case url
}

struct ImportedAttachment: Codable, Equatable {
    var path: String
    var name: String
    var size: Int64
    var mimeType: String?
}

struct InboxItem: Codable, Equatable {
    var v: Int
    var id: String
    var name: String
    var size: Int64
    var serverId: String?
    var sessionId: String?
    var kind: InboxKind
    var uti: String?
    var mime: String?
    var text: String?
    var oversize: Bool
    var sha256: String?
    var createdAt: TimeInterval
    var attachment: ImportedAttachment?
}

/// Atomic inbox under the App Group. A partial directory is invisible to readers.
enum InboxStore {
    static func list() -> [InboxItem] {
        guard let root = try? itemsRoot() else { return [] }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return [] }
        var items: [InboxItem] = []
        for name in names where CodegNames.isItemID(name) {
            let manifest = root.appendingPathComponent(name, isDirectory: true)
                .appendingPathComponent("manifest.json")
            guard let data = try? Data(contentsOf: manifest),
                  let item = try? JSONDecoder().decode(InboxItem.self, from: data),
                  CodegNames.sameID(item.id, name)
            else { continue }
            items.append(item)
        }
        return items.sorted { $0.createdAt > $1.createdAt }
    }

    static func item(_ id: String) -> InboxItem? {
        guard CodegNames.isItemID(id), let url = manifestURL(id) else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(InboxItem.self, from: data)
    }

    static func blobURL(_ id: String) -> URL? {
        guard CodegNames.isItemID(id), let dir = itemDirectory(id) else { return nil }
        let url = dir.appendingPathComponent("blob")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    static func isManagedFile(_ url: URL) -> Bool {
        guard let root = try? itemsRoot() else { return false }
        let file = url.resolvingSymlinksInPath().standardizedFileURL.path
        var base = root.resolvingSymlinksInPath().standardizedFileURL.path
        if !base.hasSuffix("/") { base += "/" }
        return file.hasPrefix(base)
    }

    static func containsHash(_ hash: String) -> Bool {
        list().contains { $0.sha256 == hash }
    }

    @discardableResult
    static func commit(_ staged: StagedPayload, serverId: String?, sessionId: String?, keepStaged: Bool = false) throws -> InboxItem {
        if list().count >= CodegShared.maxInboxItems {
            throw FileFlowError(message: "收件箱已满，请先处理已保存的文件")
        }
        let id = UUID().uuidString.lowercased()
        guard CodegNames.isItemID(id) else {
            throw FileFlowError(message: "无法分配收件箱编号")
        }
        let partial = try partialDirectory(id)
        if FileManager.default.fileExists(atPath: partial.path) {
            try FileManager.default.removeItem(at: partial)
        }
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        var storedSize = staged.size
        if staged.kind == .file, staged.oversize == false {
            guard let source = staged.fileURL else {
                throw FileFlowError(message: "文件内容丢失")
            }
            let blob = partial.appendingPathComponent("blob")
            try FileManager.default.copyItem(at: source, to: blob)
            try CodegDisk.rejectSymlink(blob)
            let actual = try byteSize(blob)
            if actual == 0 {
                try? FileManager.default.removeItem(at: partial)
                throw FileFlowError(message: "空文件已跳过")
            }
            if actual > CodegShared.maxAttachmentBytes {
                try? FileManager.default.removeItem(at: partial)
                throw FileFlowError(message: "文件超过 20MB 上限")
            }
            storedSize = actual
        }
        let item = InboxItem(
            v: 1,
            id: id,
            name: staged.name,
            size: storedSize,
            serverId: serverId.flatMap { CodegNames.isServerID($0) ? $0 : nil },
            sessionId: sessionId.flatMap { CodegNames.isSessionID($0) ? $0 : nil },
            kind: staged.kind,
            uti: staged.uti,
            mime: staged.mime,
            text: staged.text,
            oversize: staged.oversize,
            sha256: staged.sha256,
            createdAt: Date().timeIntervalSince1970,
            attachment: nil
        )
        try writeManifest(item, directory: partial)
        let published = try itemDirectoryCreating(id)
        if FileManager.default.fileExists(atPath: published.path) {
            try? FileManager.default.removeItem(at: partial)
            throw FileFlowError(message: "收件箱写入冲突")
        }
        try FileManager.default.moveItem(at: partial, to: published)
        if let parent = try? itemsRoot() {
            CodegDisk.syncDirectory(parent)
        }
        guard verify(id) else {
            try? remove(id)
            throw FileFlowError(message: "保存后校验失败")
        }
        if !keepStaged, let source = staged.fileURL {
            try? FileManager.default.removeItem(at: source)
        }
        return item
    }

    static func verify(_ id: String) -> Bool {
        guard let item = item(id) else { return false }
        switch item.kind {
        case .text, .url:
            guard let text = item.text, !text.isEmpty else { return false }
            return Int64(text.utf8.count) == item.size
        case .file:
            if item.oversize { return item.size > CodegShared.maxAttachmentBytes }
            guard let blob = blobURL(id), let size = try? byteSize(blob) else { return false }
            return size == item.size && size > 0 && size <= CodegShared.maxAttachmentBytes
        }
    }

    static func claim(id: String, serverId: String, sessionId: String?) throws -> InboxItem {
        guard var item = item(id) else {
            throw FileFlowError(message: "找不到该文件")
        }
        guard CodegNames.isServerID(serverId) else {
            throw FileFlowError(message: "服务器无效")
        }
        if let existing = item.serverId, !CodegNames.sameID(existing, serverId) {
            throw FileFlowError(message: "该文件属于另一台服务器")
        }
        item.serverId = serverId
        if let sessionId, CodegNames.isSessionID(sessionId) {
            item.sessionId = sessionId
        }
        try rewrite(item)
        return item
    }

    static func saveReceipt(id: String, attachment: ImportedAttachment) throws -> InboxItem {
        guard var item = item(id) else {
            throw FileFlowError(message: "找不到该文件")
        }
        item.attachment = attachment
        try rewrite(item)
        return item
    }

    static func remove(_ id: String) throws {
        guard CodegNames.isItemID(id), let dir = itemDirectory(id) else {
            throw FileFlowError(message: "找不到该文件")
        }
        guard FileManager.default.fileExists(atPath: dir.path) else {
            throw FileFlowError(message: "找不到该文件")
        }
        try CodegDisk.rejectSymlink(dir)
        try FileManager.default.removeItem(at: dir)
    }

    static func sweepPartials(olderThan seconds: TimeInterval = 3600) {
        guard let root = try? CodegShared.supportURL() else { return }
        let partial = root.appendingPathComponent("inbox-partial", isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(
            at: partial,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-seconds)
        for url in names {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < cutoff {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private static func rewrite(_ item: InboxItem) throws {
        guard let dir = itemDirectory(item.id) else {
            throw FileFlowError(message: "找不到该文件")
        }
        try CodegDisk.rejectSymlink(dir)
        try writeManifest(item, directory: dir)
    }

    private static func writeManifest(_ item: InboxItem, directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try CodegDisk.durableWrite(try encoder.encode(item), to: directory.appendingPathComponent("manifest.json"))
    }

    private static func itemsRoot() throws -> URL {
        let root = try CodegShared.supportURL().appendingPathComponent("inbox-items", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try CodegDisk.rejectSymlink(root)
        return root
    }

    private static func partialRoot() throws -> URL {
        let root = try CodegShared.supportURL().appendingPathComponent("inbox-partial", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try CodegDisk.rejectSymlink(root)
        return root
    }

    private static func itemDirectory(_ id: String) -> URL? {
        guard CodegNames.isItemID(id), let root = try? itemsRoot() else { return nil }
        return root.appendingPathComponent(id, isDirectory: true)
    }

    private static func itemDirectoryCreating(_ id: String) throws -> URL {
        guard let url = itemDirectory(id) else {
            throw FileFlowError(message: "收件箱路径无效")
        }
        return url
    }

    private static func partialDirectory(_ id: String) throws -> URL {
        guard CodegNames.isItemID(id) else {
            throw FileFlowError(message: "收件箱路径无效")
        }
        return try partialRoot().appendingPathComponent(id, isDirectory: true)
    }

    private static func manifestURL(_ id: String) -> URL? {
        itemDirectory(id)?.appendingPathComponent("manifest.json")
    }

    private static func byteSize(_ url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey])
        if values.isSymbolicLink == true {
            throw FileFlowError(message: "共享目录被符号链接替换")
        }
        guard let size = values.fileSize else {
            throw FileFlowError(message: "无法读取文件大小")
        }
        return Int64(size)
    }
}
