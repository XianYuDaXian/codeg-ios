import Foundation
import UIKit
import UniformTypeIdentifiers

/// Copies a share item into a staged payload before the provider deletes its temporary file.
enum ProviderLoad {
    static func load(_ provider: NSItemProvider) async -> Result<StagedPayload, Error> {
        var last: Error = FileFlowError(message: "没有可接收的内容")
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            do {
                return .success(try await loadFileURL(provider))
            } catch {
                last = error
            }
        }
        if let type = representationType(provider) {
            do {
                return .success(try await loadRepresentation(provider, type: type))
            } catch {
                last = error
            }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            do {
                let url = try await loadURL(provider)
                if url.isFileURL {
                    return .success(try await CodegStaging.stageFile(
                        url,
                        suggestedName: provider.suggestedName ?? url.lastPathComponent,
                        uti: nil
                    ))
                }
                return .success(try stageRemoteURL(url, suggested: provider.suggestedName))
            } catch {
                last = error
            }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.text.identifier) {
            do {
                let text = try await loadText(provider)
                return .success(try CodegStaging.stageText(text, name: provider.suggestedName ?? "文本", kind: .text))
            } catch {
                last = error
            }
        }
        return .failure(last)
    }

    private static func representationType(_ provider: NSItemProvider) -> String? {
        for identifier in provider.registeredTypeIdentifiers {
            guard let type = UTType(identifier) else { continue }
            if type.conforms(to: .fileURL) || type.conforms(to: .url) || type.conforms(to: .text) || type.conforms(to: .html) {
                continue
            }
            if type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .audio)
                || type.conforms(to: .data) || type.conforms(to: .content) {
                return identifier
            }
        }
        return nil
    }

    private static func loadFileURL(_ provider: NSItemProvider) async throws -> StagedPayload {
        let copied: BorrowedFile = try await withTimeout(seconds: 25) { done in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                if let error {
                    done(.failure(error))
                    return
                }
                guard let url = coerceURL(item) else {
                    done(.failure(FileFlowError(message: "无法读取文件地址")))
                    return
                }
                let accessing = url.startAccessingSecurityScopedResource()
                defer {
                    if accessing { url.stopAccessingSecurityScopedResource() }
                }
                do {
                    done(.success(try copyToTemporary(url)))
                } catch {
                    done(.failure(error))
                }
            }
        }
        defer { try? FileManager.default.removeItem(at: copied.url) }
        let uti = try? copied.url.resourceValues(forKeys: [.contentTypeKey]).contentType?.identifier
        return try await CodegStaging.stageFile(
            copied.url,
            suggestedName: provider.suggestedName ?? copied.name,
            uti: uti
        )
    }

    private static func loadRepresentation(_ provider: NSItemProvider, type: String) async throws -> StagedPayload {
        let copied: BorrowedFile = try await withTimeout(seconds: 45) { done in
            provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                if let error {
                    done(.failure(error))
                    return
                }
                guard let url else {
                    done(.failure(FileFlowError(message: "无法读取文件")))
                    return
                }
                do {
                    done(.success(try copyToTemporary(url)))
                } catch {
                    done(.failure(error))
                }
            }
        }
        defer { try? FileManager.default.removeItem(at: copied.url) }
        return try await CodegStaging.stageFile(
            copied.url,
            suggestedName: provider.suggestedName ?? copied.name,
            uti: type
        )
    }

    private static func loadURL(_ provider: NSItemProvider) async throws -> URL {
        try await withTimeout(seconds: 15) { done in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, error in
                if let error {
                    done(.failure(error))
                    return
                }
                guard let url = coerceURL(item) else {
                    done(.failure(FileFlowError(message: "无法读取链接")))
                    return
                }
                done(.success(url))
            }
        }
    }

    private static func loadText(_ provider: NSItemProvider) async throws -> String {
        let type = provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
            ? UTType.plainText.identifier
            : UTType.text.identifier
        return try await withTimeout(seconds: 15) { done in
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, error in
                if let error {
                    done(.failure(error))
                    return
                }
                if let text = item as? String {
                    done(.success(text))
                } else if let text = item as? NSAttributedString {
                    done(.success(text.string))
                } else if let data = item as? Data, let text = String(data: data, encoding: .utf8) {
                    done(.success(text))
                } else {
                    done(.failure(FileFlowError(message: "无法读取文本")))
                }
            }
        }
    }

    private static func stageRemoteURL(_ url: URL, suggested: String?) throws -> StagedPayload {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw FileFlowError(message: "不支持的链接")
        }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.user = nil
        components?.password = nil
        guard let clean = components?.url else {
            throw FileFlowError(message: "不支持的链接")
        }
        guard clean.absoluteString.utf8.count <= 8_000 else {
            throw FileFlowError(message: "链接过长")
        }
        return try CodegStaging.stageText(clean.absoluteString, name: suggested ?? clean.host ?? "link", kind: .url)
    }

    private struct BorrowedFile {
        var url: URL
        var name: String
    }

    private static func copyToTemporary(_ url: URL) throws -> BorrowedFile {
        let name = url.lastPathComponent.isEmpty ? "file" : url.lastPathComponent
        var dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("codeg-in-\(UUID().uuidString)")
        let ext = url.pathExtension
        if !ext.isEmpty {
            dest = dest.appendingPathExtension(ext)
        }
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: url, to: dest)
        return BorrowedFile(url: dest, name: name)
    }

    private static func coerceURL(_ item: NSSecureCoding?) -> URL? {
        if let url = item as? URL { return url }
        if let url = item as? NSURL { return url as URL }
        if let data = item as? Data { return URL(dataRepresentation: data, relativeTo: nil) }
        if let text = item as? String { return URL(string: text) }
        return nil
    }

    private static func withTimeout<T>(
        seconds: Double,
        _ work: (@escaping (Result<T, Error>) -> Void) -> Void
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let once = ProviderOnce()
            let timeout = Task {
                do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) } catch { return }
                once.run {
                    continuation.resume(throwing: FileFlowError(message: "读取超时"))
                }
            }
            work { result in
                timeout.cancel()
                once.run {
                    continuation.resume(with: result)
                }
            }
        }
    }
}

private final class ProviderOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        let should = !done
        done = true
        lock.unlock()
        if should { body() }
    }
}

