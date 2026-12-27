import CryptoKit
import Darwin
import Foundation
import UniformTypeIdentifiers

/// App Group container shared by the Codeg app and the share extension.
enum CodegShared {
    static let appGroupID = "group.app.codeg.mobile"
    /// Matches `UPLOAD_MAX_BYTES` in `web/handlers/files.rs`.
    static let maxAttachmentBytes: Int64 = 20 * 1024 * 1024
    static let maxTextBytes = 1_000_000
    static let maxShareItems = 40
    static let maxInboxItems = 200

    static func containerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }

    static func supportURL() throws -> URL {
        guard let root = containerURL() else {
            throw FileFlowError(message: "共享容器不可用")
        }
        let dir = root
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Codeg", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try CodegDisk.rejectSymlink(dir)
        return dir
    }
}

struct FileFlowError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

enum CodegNames {
    static func fileName(_ raw: String, fallback: String = "file") -> String {
        let base = (raw as NSString).lastPathComponent
        var cleaned = ""
        for scalar in base.unicodeScalars {
            if scalar.value < 32 || scalar == "/" || scalar == "\\" || scalar == ":" {
                cleaned.append("_")
            } else {
                cleaned.unicodeScalars.append(scalar)
            }
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasSuffix(".") || cleaned.hasSuffix(" ") {
            cleaned.removeLast()
        }
        if cleaned.isEmpty || cleaned.allSatisfy({ $0 == "." || $0 == "_" }) {
            cleaned = fallback
        }
        if cleaned.count > 120 {
            cleaned = String(cleaned.prefix(120))
            while cleaned.hasSuffix(".") { cleaned.removeLast() }
        }
        return cleaned
    }

    static func isItemID(_ id: String) -> Bool {
        guard UUID(uuidString: id) != nil else { return false }
        return !id.contains("/") && !id.contains("\\") && !id.contains("..")
    }

    static func isServerID(_ id: String) -> Bool {
        UUID(uuidString: id) != nil
    }

    static func sameID(_ lhs: String, _ rhs: String) -> Bool {
        lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }

    /// Session ids are opaque. Reject path and header characters only.
    static func isSessionID(_ id: String) -> Bool {
        guard (1 ... 200).contains(id.count) else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            if scalar.value < 32 || scalar.value == 127 { return false }
            switch Character(scalar) {
            case "/", "\\", "?", "#", "%":
                return false
            default:
                return true
            }
        }
    }
}

struct CodegOrigin: Equatable {
    var scheme: String
    var host: String
    var port: Int
    var basePath: String

    var canonical: String {
        scheme + "://" + host + ":" + String(port) + basePath
    }

    static func parse(_ raw: String) throws -> CodegOrigin {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("@"), !trimmed.contains("\\"),
              !trimmed.contains("\n"), !trimmed.contains("\r")
        else {
            throw FileFlowError(message: "服务器地址无效")
        }
        guard let components = URLComponents(string: trimmed),
              components.user == nil, components.password == nil, components.fragment == nil,
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              !host.isEmpty, !host.contains(" ")
        else {
            throw FileFlowError(message: "服务器地址无效")
        }
        var path = components.percentEncodedPath
        if path.hasSuffix("/") { path.removeLast() }
        let decoded = components.path
        if path.contains("//") || decoded.contains("..") || path.contains("..") {
            throw FileFlowError(message: "服务器地址无效")
        }
        let port = components.port ?? (scheme == "https" ? 443 : 80)
        guard (1 ... 65535).contains(port) else {
            throw FileFlowError(message: "服务器地址无效")
        }
        return CodegOrigin(scheme: scheme, host: host, port: port, basePath: path)
    }

    func endpoint(_ suffix: String) -> URL? {
        guard suffix.hasPrefix("/api/"), !suffix.contains(".."),
              !suffix.contains("?"), !suffix.contains("#"), !suffix.contains("\\")
        else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        components.path = basePath + suffix
        return components.url
    }

    func matches(_ url: URL) -> Bool {
        guard let other = try? CodegOrigin.parse(url.absoluteString) else { return false }
        return other == self
    }

    /// Same origin and path. Query and fragment are never accepted.
    static func sameResource(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let left = URLComponents(url: lhs, resolvingAgainstBaseURL: false),
              let right = URLComponents(url: rhs, resolvingAgainstBaseURL: false),
              left.query == nil, left.fragment == nil, right.query == nil, right.fragment == nil,
              let lOrigin = try? CodegOrigin.parse(lhs.absoluteString),
              let rOrigin = try? CodegOrigin.parse(rhs.absoluteString)
        else { return false }
        return lOrigin == rOrigin && normalize(left.path) == normalize(right.path)
    }

    private static func normalize(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}

enum CodegDisk {
    static func rejectSymlink(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
        if values.isSymbolicLink == true {
            throw FileFlowError(message: "共享目录被符号链接替换")
        }
    }

    static func durableWrite(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try rejectSymlink(directory)
        let tmp = directory.appendingPathComponent(url.lastPathComponent + ".tmp")
        if FileManager.default.fileExists(atPath: tmp.path) {
            try FileManager.default.removeItem(at: tmp)
        }
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        let handle = try FileHandle(forWritingTo: tmp)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: url)
        }
        syncDirectory(directory)
    }

    static func syncDirectory(_ url: URL) {
        let fd = Darwin.open(url.path, O_RDONLY)
        if fd >= 0 {
            _ = fsync(fd)
            Darwin.close(fd)
        }
    }

    static func coordinatedWrite<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: [], error: &coordinationError) { writeURL in
            result = Result { try body(writeURL) }
        }
        if let coordinationError { throw coordinationError }
        switch result {
        case .success(let value):
            return value
        case .failure(let error):
            throw error
        case nil:
            throw FileFlowError(message: "无法写入共享目录")
        }
    }
}

struct StagedPayload {
    var name: String
    var size: Int64
    var sha256: String?
    var uti: String?
    var mime: String?
    var oversize: Bool
    var fileURL: URL?
    var text: String?
    var kind: InboxKind
}

enum CodegStaging {
    static func stageFile(_ url: URL, suggestedName: String?, uti: String?) async throws -> StagedPayload {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        try await waitUntilLocal(url)
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey])
        if values.isSymbolicLink == true {
            throw FileFlowError(message: "不接收符号链接")
        }
        if values.isDirectory == true {
            throw FileFlowError(message: "不能导入文件夹")
        }
        var name = CodegNames.fileName(suggestedName ?? url.lastPathComponent)
        let preferredExtension = uti.flatMap { UTType($0)?.preferredFilenameExtension }
        let ext = url.pathExtension.isEmpty ? (preferredExtension ?? "") : url.pathExtension
        if (name as NSString).pathExtension.isEmpty, !ext.isEmpty {
            name = CodegNames.fileName(String(name.prefix(100)) + "." + ext)
        }
        if let known = values.fileSize, known == 0 {
            throw FileFlowError(message: "空文件已跳过")
        }
        if let known = values.fileSize, Int64(known) > CodegShared.maxAttachmentBytes {
            return StagedPayload(
                name: name,
                size: Int64(known),
                sha256: nil,
                uti: uti,
                mime: mime(for: uti, name: name),
                oversize: true,
                fileURL: nil,
                text: nil,
                kind: .file
            )
        }
        var dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("codeg-stage-\(UUID().uuidString)", isDirectory: false)
        let suffix = (name as NSString).pathExtension
        if !suffix.isEmpty { dest.appendPathExtension(suffix) }
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        do {
            let hashed = try coordinatedCopy(from: url, to: dest)
            return StagedPayload(
                name: name,
                size: hashed.size,
                sha256: hashed.sha256,
                uti: uti,
                mime: mime(for: uti, name: name),
                oversize: false,
                fileURL: dest,
                text: nil,
                kind: .file
            )
        } catch let error as OversizeMarker {
            try? FileManager.default.removeItem(at: dest)
            return StagedPayload(
                name: name,
                size: error.size,
                sha256: nil,
                uti: uti,
                mime: mime(for: uti, name: name),
                oversize: true,
                fileURL: nil,
                text: nil,
                kind: .file
            )
        } catch {
            try? FileManager.default.removeItem(at: dest)
            throw error
        }
    }

    static func stageText(_ text: String, name: String, kind: InboxKind) throws -> StagedPayload {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FileFlowError(message: "空内容已跳过")
        }
        let bytes = trimmed.utf8.count
        guard bytes <= CodegShared.maxTextBytes else {
            throw FileFlowError(message: "文本过长")
        }
        return StagedPayload(
            name: CodegNames.fileName(name, fallback: kind == .url ? "link" : "text"),
            size: Int64(bytes),
            sha256: nil,
            uti: kind == .url ? UTType.url.identifier : UTType.plainText.identifier,
            mime: kind == .url ? "text/uri-list" : "text/plain",
            oversize: false,
            fileURL: nil,
            text: trimmed,
            kind: kind
        )
    }

    private struct OversizeMarker: Error {
        var size: Int64
    }

    private static func waitUntilLocal(_ url: URL) async throws {
        let status = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            .ubiquitousItemDownloadingStatus
        guard let status, status != .current else { return }
        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
        } catch {
            throw FileFlowError(message: "iCloud 文件尚未下载到本机")
        }
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 250_000_000)
            let now = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
                .ubiquitousItemDownloadingStatus
            if now == nil || now == .current { return }
        }
        throw FileFlowError(message: "iCloud 文件尚未下载到本机")
    }

    private static func coordinatedCopy(from src: URL, to dest: URL) throws -> (size: Int64, sha256: String) {
        var coordinationError: NSError?
        var result: Result<(Int64, String), Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: src, options: .withoutChanges, error: &coordinationError) { readURL in
            result = Result { try streamCopy(from: readURL, to: dest) }
        }
        if let coordinationError { throw coordinationError }
        switch result {
        case .success(let value):
            return value
        case .failure(let error):
            throw error
        case nil:
            throw FileFlowError(message: "无法读取文件")
        }
    }

    private static func streamCopy(from src: URL, to dest: URL) throws -> (Int64, String) {
        let input = try FileHandle(forReadingFrom: src)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: dest)
        var hasher = SHA256()
        var total: Int64 = 0
        while true {
            let chunk = try input.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            total += Int64(chunk.count)
            if total > CodegShared.maxAttachmentBytes {
                try? output.close()
                throw OversizeMarker(size: max(total, fileByteSize(src) ?? total))
            }
            hasher.update(data: chunk)
            try output.write(contentsOf: chunk)
        }
        try output.synchronize()
        try output.close()
        if total == 0 {
            throw FileFlowError(message: "空文件已跳过")
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (total, digest)
    }

    private static func fileByteSize(_ url: URL) -> Int64? {
        guard let number = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        return Int64(number)
    }

    private static func mime(for uti: String?, name: String) -> String? {
        if let uti, let type = UTType(uti), let mime = type.preferredMIMEType {
            return mime
        }
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return nil }
        return type.preferredMIMEType
    }
}
