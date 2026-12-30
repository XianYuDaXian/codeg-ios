import AVKit
import Combine
import Foundation
import UIKit

@MainActor
protocol AuxFileBrowserAPI: AnyObject {
    func listWorkspaceFiles(path: String) async throws -> [WorkspaceFileEntry]
    func readFilePreview(rootPath: String, path: String) async throws -> FilePreviewContent
    func readWorkspaceFileBase64(rootPath: String, path: String, maxBytes: Int?) async throws -> String
    func downloadWorkspaceFile(rootPath: String, path: String) async throws -> Data
    func getHomeDirectory() async throws -> String
}

extension CodegClient: AuxFileBrowserAPI {}

struct WorkspaceTreeNode: Sendable, Equatable {
    let name: String
    let relPath: String
    let isDir: Bool
}

struct FlatTreeRow: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let relPath: String
    let isDir: Bool
    let depth: Int
    let childCount: Int
}

/// Manages workspace file-tree browsing and file preview state for `AuxiliaryPanelView`.
///
/// Key invariants:
/// - Background or forced `loadFiles(...)` refreshes NEVER dismiss the currently selected file preview
///   and NEVER collapse `expandedDirPaths`.
/// - Preview failures (including server-reported `"Binary files are not supported in preview"`) keep
///   `previewFilePath`, `previewRootPath`, `previewFullPath`, and download metadata intact until the user
///   explicitly returns to the file tree, reveals the file in the tree, or switches to another file.
/// - Monotonic generation counters ensure stale async preview or file-list completions cannot overwrite
///   newer user selections or re-open a dismissed preview.
@MainActor
final class AuxFileBrowserStore: ObservableObject {
    // Workspace file tree state
    @Published private(set) var allWorkspaceFiles: [WorkspaceFileEntry] = []
    @Published private(set) var dirChildrenCache: [String: [WorkspaceTreeNode]] = [:]
    @Published private(set) var cachedFlatRows: [FlatTreeRow] = []
    @Published var expandedDirPaths: Set<String> = [] {
        didSet {
            guard oldValue != expandedDirPaths, !suppressTreeRebuild else { return }
            rebuildFlatRows()
        }
    }
    @Published var fileSearch: String = "" {
        didSet {
            guard oldValue != fileSearch, !suppressTreeRebuild else { return }
            rebuildFlatRows()
        }
    }
    @Published private(set) var loadingFiles: Bool = false
    @Published var pendingRevealRowId: String? = nil

    // Selected file preview state
    @Published private(set) var previewFilePath: String? = nil
    @Published private(set) var previewRootPath: String? = nil
    @Published private(set) var previewFullPath: String? = nil
    @Published private(set) var previewInsideWorkspace: Bool = true
    @Published private(set) var previewLineStart: Int? = nil
    @Published private(set) var previewLineEnd: Int? = nil
    @Published private(set) var previewFileContent: String? = nil
    @Published private(set) var previewImage: UIImage? = nil
    @Published private(set) var previewPDFData: Data? = nil
    @Published private(set) var previewBinaryInfo: String? = nil
    @Published private(set) var previewKind: WorkspacePreviewKind = .text
    @Published private(set) var previewLocalURL: URL? = nil
    @Published var previewPlayer: AVPlayer? = nil
    @Published private(set) var previewError: String? = nil
    @Published private(set) var previewErrorIsBinaryUnsupported: Bool = false
    @Published var markdownShowSource: Bool = false
    @Published private(set) var loadingPreview: Bool = false

    private(set) var loadedWorkspaceRoot: String? = nil
    private var filesLoadGeneration: UInt64 = 0
    private var previewGeneration: UInt64 = 0
    private var suppressTreeRebuild = false

    // MARK: - Path & Classification Helpers

    static func normalizeRelPath(_ path: String) -> String {
        path
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func ancestorDirectories(of relPath: String) -> [String] {
        let norm = normalizeRelPath(relPath)
        let comps = norm.split(separator: "/").map(String.init)
        guard comps.count > 1 else { return [] }
        var result: [String] = []
        var cur = ""
        for i in 0..<(comps.count - 1) {
            cur = cur.isEmpty ? comps[i] : "\(cur)/\(comps[i])"
            result.append(cur)
        }
        return result
    }

    static func fileExtension(_ path: String) -> String {
        (path as NSString).pathExtension.lowercased()
    }

    static func isBinaryPreviewError(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("binary files are not supported")
            || lower.contains("binary file")
            || lower.contains("not valid utf-8")
            || lower.contains("invalid utf-8")
    }

    func downloadRoot(workspaceRoot: String?) -> String? {
        if let previewRootPath, !previewRootPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return previewRootPath
        }
        if previewInsideWorkspace,
           let workspaceRoot,
           !workspaceRoot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return workspaceRoot
        }
        return nil
    }

    // MARK: - File Tree Manipulation

    func toggleDirectory(_ relPath: String) {
        if expandedDirPaths.contains(relPath) {
            expandedDirPaths.remove(relPath)
        } else {
            expandedDirPaths.insert(relPath)
        }
    }

    func collapseAllDirectories() {
        expandedDirPaths.removeAll()
    }

    func rebuildFlatRows() {
        let needle = fileSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !needle.isEmpty {
            cachedFlatRows = allWorkspaceFiles
                .filter { $0.path.lowercased().contains(needle) || $0.name.lowercased().contains(needle) }
                .prefix(200)
                .map { entry in
                    FlatTreeRow(
                        id: entry.path,
                        name: entry.path,
                        relPath: entry.path,
                        isDir: entry.kind == "dir" || entry.kind == "directory",
                        depth: 0,
                        childCount: 0
                    )
                }
            return
        }

        var rows: [FlatTreeRow] = []
        func walk(parent: String, depth: Int) {
            guard let kids = dirChildrenCache[parent] else { return }
            for item in kids {
                let subCount = item.isDir ? (dirChildrenCache[item.relPath]?.count ?? 0) : 0
                rows.append(FlatTreeRow(
                    id: item.relPath,
                    name: item.name,
                    relPath: item.relPath,
                    isDir: item.isDir,
                    depth: depth,
                    childCount: subCount
                ))
                if item.isDir && expandedDirPaths.contains(item.relPath) {
                    walk(parent: item.relPath, depth: depth + 1)
                }
            }
        }
        walk(parent: "", depth: 0)
        cachedFlatRows = rows
    }

    private static func buildFileTreeCache(from files: [WorkspaceFileEntry]) async -> [String: [WorkspaceTreeNode]] {
        await Task.detached(priority: .userInitiated) {
            var childrenByParent: [String: [WorkspaceTreeNode]] = [:]
            var knownDirs: Set<String> = [""]

            func registerNode(relPath: String, isDir: Bool) {
                let norm = relPath
                    .replacingOccurrences(of: "\\", with: "/")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                guard !norm.isEmpty else { return }
                let comps = norm.split(separator: "/").map(String.init)
                var cur = ""
                for i in 0..<(comps.count - 1) {
                    let parent = cur
                    cur = cur.isEmpty ? comps[i] : "\(cur)/\(comps[i])"
                    if !knownDirs.contains(cur) {
                        knownDirs.insert(cur)
                        childrenByParent[parent, default: []].append(WorkspaceTreeNode(name: comps[i], relPath: cur, isDir: true))
                    }
                }
                let parent = comps.count > 1 ? comps.dropLast().joined(separator: "/") : ""
                let leaf = comps.last ?? norm
                if isDir {
                    if !knownDirs.contains(norm) {
                        knownDirs.insert(norm)
                        childrenByParent[parent, default: []].append(WorkspaceTreeNode(name: leaf, relPath: norm, isDir: true))
                    }
                } else {
                    childrenByParent[parent, default: []].append(WorkspaceTreeNode(name: leaf, relPath: norm, isDir: false))
                }
            }

            for entry in files {
                let isDir = entry.kind == "dir" || entry.kind == "directory"
                registerNode(relPath: entry.path, isDir: isDir)
            }
            for (k, list) in childrenByParent {
                childrenByParent[k] = list.sorted { a, b in
                    if a.isDir != b.isDir { return a.isDir }
                    return a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
            }
            return childrenByParent
        }.value
    }

    // MARK: - Loading Files (Never Dismisses Preview)

    func loadFiles(workspaceRoot: String?, client: AuxFileBrowserAPI?, force: Bool = false) async {
        guard let rawRoot = workspaceRoot?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawRoot.isEmpty,
              let client else { return }

        let rootChanged = loadedWorkspaceRoot != nil && loadedWorkspaceRoot != rawRoot
        if !force && !rootChanged {
            if loadingFiles || (loadedWorkspaceRoot == rawRoot && !allWorkspaceFiles.isEmpty) {
                return
            }
        }

        if rootChanged {
            suppressTreeRebuild = true
            allWorkspaceFiles = []
            dirChildrenCache = [:]
            cachedFlatRows = []
            expandedDirPaths = []
            loadedWorkspaceRoot = rawRoot
            suppressTreeRebuild = false
        }

        filesLoadGeneration &+= 1
        let generation = filesLoadGeneration
        loadingFiles = true
        defer {
            if generation == filesLoadGeneration {
                loadingFiles = false
            }
        }

        guard let list = try? await client.listWorkspaceFiles(path: rawRoot) else {
            return
        }
        guard generation == filesLoadGeneration else { return }

        let built = await Self.buildFileTreeCache(from: list)
        guard generation == filesLoadGeneration else { return }

        loadedWorkspaceRoot = rawRoot
        allWorkspaceFiles = list
        dirChildrenCache = built
        rebuildFlatRows()
    }

    // MARK: - File Preview Lifecycle

    func openFileLinkTarget(
        _ target: FileLinkTarget,
        workspaceRoot: String?,
        client: AuxFileBrowserAPI?,
        preloadTree: Bool = true,
        recoverRoot: (() async throws -> String?)? = nil
    ) async {
        var workspaceRoot = workspaceRoot
        var target = target
        let rawPath = target.path
        if rawPath == "~" || rawPath.hasPrefix("~/") || rawPath.hasPrefix("~\\") {
            guard let client else { return }
            previewGeneration &+= 1
            let generation = previewGeneration
            resetPreviewPayload()
            previewFilePath = target.fileName
            previewRootPath = nil
            previewFullPath = target.path
            previewInsideWorkspace = false
            previewLineStart = target.lineStart
            previewLineEnd = target.lineEnd
            loadingPreview = true
            do {
                let home = FileLinkTarget.normalizePath(try await client.getHomeDirectory())
                guard generation == previewGeneration, !Task.isCancelled else { return }
                let rest = rawPath == "~" ? "" : String(rawPath.dropFirst(2)).replacingOccurrences(of: "\\", with: "/")
                let expanded = home.hasSuffix("/") ? home + rest : home + "/" + rest
                target = FileLinkTarget(rawURL: target.rawURL, path: expanded, lineStart: target.lineStart, lineEnd: target.lineEnd)
            } catch is CancellationError {
                return
            } catch {
                guard generation == previewGeneration, !Task.isCancelled else { return }
                loadingPreview = false
                previewBinaryInfo = "无法解析主目录路径：\(error.localizedDescription)"
                return
            }
        }

        if workspaceRoot == nil, target.resolveForServer(workspaceRoot: nil) == nil, let recoverRoot {
            previewGeneration &+= 1
            let generation = previewGeneration
            resetPreviewPayload()
            previewFilePath = target.fileName
            previewFullPath = target.path
            previewRootPath = nil
            previewInsideWorkspace = false
            previewLineStart = target.lineStart
            previewLineEnd = target.lineEnd
            loadingPreview = true
            defer { if generation == previewGeneration { loadingPreview = false } }
            do {
                workspaceRoot = try await recoverRoot()
                guard generation == previewGeneration, !Task.isCancelled else { return }
            } catch {
                guard generation == previewGeneration, !Task.isCancelled else { return }
                previewBinaryInfo = "无法获取会话工作目录：\(error.localizedDescription)"
                return
            }
        }
        guard let resolved = target.resolveForServer(workspaceRoot: workspaceRoot) else {
            previewGeneration &+= 1
            resetPreviewPayload()
            previewFilePath = target.fileName
            previewRootPath = nil
            previewFullPath = target.path
            previewInsideWorkspace = false
            previewLineStart = target.lineStart
            previewLineEnd = target.lineEnd
            loadingPreview = false
            previewBinaryInfo = "此路径需要绑定工作区目录或使用完整绝对路径才能预览。"
            return
        }

        await openFilePreview(
            resolved.relPath,
            workspaceRoot: workspaceRoot,
            client: client,
            overrideRoot: resolved.rootPath,
            fullPath: nil,
            insideWorkspace: resolved.isInsideWorkspace,
            lineStart: target.lineStart,
            lineEnd: target.lineEnd
        )

        // Preload workspace tree in background so "在文件树定位" is instant.
        // Because `loadFiles` never clears preview state, this will not interrupt the active preview.
        if preloadTree && resolved.isInsideWorkspace && allWorkspaceFiles.isEmpty {
            Task { [weak self] in
                await self?.loadFiles(workspaceRoot: workspaceRoot, client: client)
            }
        }
    }

    func openFilePreview(
        _ relPath: String,
        workspaceRoot: String?,
        client: AuxFileBrowserAPI?,
        overrideRoot: String? = nil,
        fullPath: String? = nil,
        insideWorkspace: Bool = true,
        lineStart: Int? = nil,
        lineEnd: Int? = nil
    ) async {
        guard let rawRoot = overrideRoot ?? workspaceRoot,
              !rawRoot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let client else { return }

        let root = rawRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedRel = Self.normalizeRelPath(relPath)
        let effectiveRel = normalizedRel.isEmpty ? relPath : normalizedRel

        previewGeneration &+= 1
        let generation = previewGeneration

        resetPreviewPayload()
        previewFilePath = effectiveRel
        previewRootPath = root
        previewFullPath = fullPath ?? (root.hasSuffix("/") ? "\(root)\(effectiveRel)" : "\(root)/\(effectiveRel)")
        previewInsideWorkspace = insideWorkspace
        previewLineStart = lineStart
        previewLineEnd = lineEnd
        markdownShowSource = lineStart != nil

        let kind = WorkspacePreviewKind.classify(effectiveRel)
        previewKind = kind
        loadingPreview = true
        defer {
            if generation == previewGeneration {
                loadingPreview = false
            }
        }

        if kind == .archive {
            let ext = Self.fileExtension(effectiveRel)
            let extSuffix = ext.isEmpty ? "" : "（.\(ext)）"
            previewBinaryInfo = "该文件为压缩或二进制格式\(extSuffix)，不支持直接预览。"
            return
        }

        do {
            if kind == .image {
                let b64 = try await client.readWorkspaceFileBase64(rootPath: root, path: effectiveRel, maxBytes: 12_000_000)
                guard generation == previewGeneration, !Task.isCancelled else { return }
                if let data = Data(base64Encoded: b64), let img = UIImage(data: data) {
                    previewImage = img
                } else {
                    previewError = "图片格式不受支持或数据损坏"
                }
            } else if kind == .pdf {
                let b64 = try await client.readWorkspaceFileBase64(rootPath: root, path: effectiveRel, maxBytes: 16_000_000)
                guard generation == previewGeneration, !Task.isCancelled else { return }
                if let data = Data(base64Encoded: b64) {
                    previewPDFData = data
                } else {
                    previewError = "PDF 数据解码失败"
                }
            } else if kind == .media {
                let data = try await client.downloadWorkspaceFile(rootPath: root, path: effectiveRel)
                guard generation == previewGeneration, !Task.isCancelled else { return }
                let destination = FileManager.default.temporaryDirectory
                    .appendingPathComponent("codeg-preview-\(UUID().uuidString)-\((effectiveRel as NSString).lastPathComponent)")
                try data.write(to: destination, options: .atomic)
                guard generation == previewGeneration, !Task.isCancelled else { return }
                previewLocalURL = destination
                previewPlayer = AVPlayer(url: destination)
            } else if kind == .document {
                // Office/iWork files are binary: QuickLook renders them directly instead of a text read.
                let data = try await client.downloadWorkspaceFile(rootPath: root, path: effectiveRel)
                guard generation == previewGeneration, !Task.isCancelled else { return }
                let destination = FileManager.default.temporaryDirectory
                    .appendingPathComponent("codeg-preview-\(UUID().uuidString)-\((effectiveRel as NSString).lastPathComponent)")
                try data.write(to: destination, options: .atomic)
                guard generation == previewGeneration, !Task.isCancelled else { return }
                previewLocalURL = destination
            } else {
                let preview = try await client.readFilePreview(rootPath: root, path: effectiveRel)
                guard generation == previewGeneration, !Task.isCancelled else { return }
                previewFileContent = preview.content
            }
        } catch is CancellationError {
            return
        } catch {
            guard generation == previewGeneration, !Task.isCancelled else { return }
            let message = error.localizedDescription
            previewError = message
            previewErrorIsBinaryUnsupported = Self.isBinaryPreviewError(message)
        }
    }

    func retryCurrentPreview(workspaceRoot: String?, client: AuxFileBrowserAPI?) async {
        guard let relPath = previewFilePath else { return }
        await openFilePreview(
            relPath,
            workspaceRoot: workspaceRoot,
            client: client,
            overrideRoot: previewRootPath,
            fullPath: previewFullPath,
            insideWorkspace: previewInsideWorkspace,
            lineStart: previewLineStart,
            lineEnd: previewLineEnd
        )
    }

    /// Explicit user action: exit preview and return to the file tree while preserving `expandedDirPaths`.
    func clearPreviewState() {
        previewGeneration &+= 1
        previewFilePath = nil
        previewRootPath = nil
        previewFullPath = nil
        previewInsideWorkspace = true
        previewLineStart = nil
        previewLineEnd = nil
        loadingPreview = false
        resetPreviewPayload()
    }

    func pausePreviewMedia() {
        previewPlayer?.pause()
    }

    /// Explicit user action: expand all ancestor directories of `relPath`, exit preview, and reveal the row in the tree.
    func revealInFileTree(relPath: String, workspaceRoot: String?, client: AuxFileBrowserAPI?) {
        let norm = Self.normalizeRelPath(relPath)
        guard !norm.isEmpty else {
            clearPreviewState()
            return
        }
        suppressTreeRebuild = true
        for ancestor in Self.ancestorDirectories(of: norm) {
            expandedDirPaths.insert(ancestor)
        }
        suppressTreeRebuild = false

        pendingRevealRowId = norm
        clearPreviewState()
        rebuildFlatRows()

        let parent = (norm as NSString).deletingLastPathComponent
        let parentKey = parent == "." ? "" : parent
        let loaded = dirChildrenCache[parentKey]?.contains(where: { $0.relPath == norm }) == true
        if allWorkspaceFiles.isEmpty || !loaded {
            Task { [weak self] in
                await self?.loadFiles(workspaceRoot: workspaceRoot, client: client, force: !loaded)
            }
        }
    }

    private func resetPreviewPayload() {
        previewFileContent = nil
        previewImage = nil
        previewPDFData = nil
        previewBinaryInfo = nil
        previewKind = .text
        previewLocalURL = nil
        previewPlayer?.pause()
        previewPlayer = nil
        previewError = nil
        previewErrorIsBinaryUnsupported = false
    }
}

enum FilePreviewWorkspace {
    static func root(sessionPath: String?, folderID: Int?, lookup: (Int) -> String?,
                     conversationID: Int?, draft: String?) -> String? {
        func clean(_ value: String?) -> String? {
            guard let path = value?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { return nil }
            return path
        }
        if let path = clean(sessionPath) { return path }
        if let folderID { return clean(lookup(folderID)) }
        return conversationID == nil ? clean(draft) : nil
    }
}
