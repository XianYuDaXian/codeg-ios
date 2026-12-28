import XCTest
@testable import Codeg

@MainActor
final class AuxFileBrowserTests: XCTestCase {
    private let workspaceRoot = "/Users/demo/project"
    private let deepDebPath = "_artifacts/apelin/0.4.19/wiki.qaq.apelin_0.4.19_iphoneos-arm64e.deb"
    private let deepUnknownBinaryPath = "_artifacts/apelin/0.4.19/apelin_payload.custombin"

    private func makeFileEntry(name: String, path: String, kind: String = "file") throws -> WorkspaceFileEntry {
        let data = try JSONSerialization.data(withJSONObject: ["name": name, "path": path, "kind": kind])
        return try JSONDecoder().decode(WorkspaceFileEntry.self, from: data)
    }

    private func makeFilePreview(path: String, content: String) throws -> FilePreviewContent {
        let data = try JSONSerialization.data(withJSONObject: ["path": path, "content": content])
        return try JSONDecoder().decode(FilePreviewContent.self, from: data)
    }

    private func sampleEntries() throws -> [WorkspaceFileEntry] {
        [
            try makeFileEntry(name: "README.md", path: "README.md"),
            try makeFileEntry(name: "main.swift", path: "src/main.swift"),
            try makeFileEntry(name: "wiki.qaq.apelin_0.4.19_iphoneos-arm64e.deb", path: deepDebPath),
            try makeFileEntry(name: "apelin_payload.custombin", path: deepUnknownBinaryPath),
        ]
    }

    func testBinaryPackageExtensionsClassifyAsArchive() {
        for name in [
            "wiki.qaq.apelin_0.4.19_iphoneos-arm64e.deb",
            "app.ipa",
            "pkg.rpm",
            "installer.pkg",
            "android.apk",
            "bundle.aab",
            "libfoo.dylib",
            "firmware.bin",
            "archive.tar.xz",
        ] {
            XCTAssertEqual(WorkspacePreviewKind.classify(name), .archive, "Expected .archive for \(name)")
        }
        XCTAssertEqual(WorkspacePreviewKind.classify("README.md"), .text)
    }

    func testDeepDebPreviewStaysPinnedAcrossRefreshesAndPreservesExpandedTreeOnBack() async throws {
        let api = StubAuxFileBrowserAPI()
        api.filesToReturn = try sampleEntries()

        let store = AuxFileBrowserStore()
        await store.loadFiles(workspaceRoot: workspaceRoot, client: api)

        // User drills down into _artifacts -> _artifacts/apelin -> _artifacts/apelin/0.4.19
        store.toggleDirectory("_artifacts")
        store.toggleDirectory("_artifacts/apelin")
        store.toggleDirectory("_artifacts/apelin/0.4.19")
        let expectedExpanded: Set<String> = [
            "_artifacts",
            "_artifacts/apelin",
            "_artifacts/apelin/0.4.19",
        ]
        XCTAssertEqual(store.expandedDirPaths, expectedExpanded)
        XCTAssertTrue(store.cachedFlatRows.contains(where: { $0.relPath == deepDebPath }))

        // Open deep .deb file
        await store.openFilePreview(deepDebPath, workspaceRoot: workspaceRoot, client: api)
        XCTAssertEqual(api.readPreviewCallCount, 0, ".deb should be recognized as archive without calling readFilePreview")
        XCTAssertEqual(store.previewFilePath, deepDebPath)
        XCTAssertEqual(store.previewRootPath, workspaceRoot)
        XCTAssertEqual(store.previewFullPath, "\(workspaceRoot)/\(deepDebPath)")
        XCTAssertEqual(store.downloadRoot(workspaceRoot: workspaceRoot), workspaceRoot)
        XCTAssertNotNil(store.previewBinaryInfo)
        XCTAssertNil(store.previewError)

        // Background / forced file tree refreshes MUST NOT close the selected preview or collapse tree state
        await store.loadFiles(workspaceRoot: workspaceRoot, client: api, force: true)
        XCTAssertEqual(store.previewFilePath, deepDebPath)
        XCTAssertEqual(store.previewRootPath, workspaceRoot)
        XCTAssertEqual(store.previewFullPath, "\(workspaceRoot)/\(deepDebPath)")
        XCTAssertEqual(store.downloadRoot(workspaceRoot: workspaceRoot), workspaceRoot)
        XCTAssertNotNil(store.previewBinaryInfo)
        XCTAssertEqual(store.expandedDirPaths, expectedExpanded)

        // Explicit user return back to file tree preserves expanded directory state
        store.clearPreviewState()
        XCTAssertNil(store.previewFilePath)
        XCTAssertEqual(store.expandedDirPaths, expectedExpanded)
        XCTAssertTrue(store.cachedFlatRows.contains(where: { $0.relPath == deepDebPath }))
    }

    func testServerBinaryPreviewErrorStaysPinnedAcrossAutoRefreshWithDownloadMetadata() async throws {
        let api = StubAuxFileBrowserAPI()
        api.filesToReturn = try sampleEntries()
        api.previewHandler = { _, _ in
            throw CodegAPIError(
                code: "invalid_input",
                message: "Binary files are not supported in preview",
                status: 400
            )
        }

        let store = AuxFileBrowserStore()
        await store.loadFiles(workspaceRoot: workspaceRoot, client: api)
        store.toggleDirectory("_artifacts")
        store.toggleDirectory("_artifacts/apelin")
        store.toggleDirectory("_artifacts/apelin/0.4.19")

        await store.openFilePreview(deepUnknownBinaryPath, workspaceRoot: workspaceRoot, client: api)

        XCTAssertEqual(store.previewFilePath, deepUnknownBinaryPath)
        XCTAssertEqual(store.previewRootPath, workspaceRoot)
        XCTAssertEqual(store.previewFullPath, "\(workspaceRoot)/\(deepUnknownBinaryPath)")
        XCTAssertEqual(store.downloadRoot(workspaceRoot: workspaceRoot), workspaceRoot)
        XCTAssertEqual(store.previewError, "Binary files are not supported in preview")
        XCTAssertTrue(store.previewErrorIsBinaryUnsupported)
        XCTAssertFalse(store.loadingPreview)

        // Forced reload while viewing failed binary preview MUST NOT auto-exit to root
        await store.loadFiles(workspaceRoot: workspaceRoot, client: api, force: true)
        XCTAssertEqual(store.previewFilePath, deepUnknownBinaryPath)
        XCTAssertEqual(store.previewError, "Binary files are not supported in preview")
        XCTAssertEqual(store.downloadRoot(workspaceRoot: workspaceRoot), workspaceRoot)
        XCTAssertEqual(
            store.expandedDirPaths,
            ["_artifacts", "_artifacts/apelin", "_artifacts/apelin/0.4.19"]
        )

        // User explicitly clicks Back -> tree remains expanded at deep directory
        store.clearPreviewState()
        XCTAssertNil(store.previewFilePath)
        XCTAssertEqual(
            store.expandedDirPaths,
            ["_artifacts", "_artifacts/apelin", "_artifacts/apelin/0.4.19"]
        )
        XCTAssertTrue(store.cachedFlatRows.contains(where: { $0.relPath == deepUnknownBinaryPath }))
    }

    func testRelativeMarkdownRecoversConversationFolder() async throws {
        let api = StubAuxFileBrowserAPI()
        let rel = "教育平台-自定义标签打印/docs/superpowers/specs/2026-12-28-mobile-print-design.md"
        let target = FileLinkTarget(rawURL: try XCTUnwrap(URL(string: "./doc.md")), path: "./" + rel, lineStart: 3, lineEnd: 7)
        let content = try makeFilePreview(path: rel, content: "# 移动端品种分发打印")
        api.previewHandler = { root, path in
            XCTAssertEqual(root, "C:/Users/Demo/Downloads")
            XCTAssertEqual(path, rel)
            return content
        }
        let store = AuxFileBrowserStore()
        await store.openFileLinkTarget(target, workspaceRoot: nil, client: api, preloadTree: false,
                                       recoverRoot: { "C:/Users/Demo/Downloads" })
        XCTAssertEqual(store.previewFileContent, "# 移动端品种分发打印")
        XCTAssertEqual(store.previewFullPath, "C:/Users/Demo/Downloads/" + rel)
        XCTAssertEqual(store.previewLineStart, 3)
        XCTAssertEqual(store.previewLineEnd, 7)
        XCTAssertNil(FilePreviewWorkspace.root(sessionPath: nil, folderID: nil, lookup: { _ in nil },
                                               conversationID: 5, draft: "C:/wrong"))
    }

    func testFileLinkBackgroundTreePreloadDoesNotDismissActivePreview() async throws {
        let api = StubAuxFileBrowserAPI()
        api.filesToReturn = try sampleEntries()
        api.previewHandler = { _, _ in
            throw CodegAPIError(
                code: "invalid_input",
                message: "Binary files are not supported in preview",
                status: 400
            )
        }

        let listGate = AsyncGate()
        api.listHandler = { _ in
            await listGate.wait()
            return api.filesToReturn
        }

        let store = AuxFileBrowserStore()
        let url = try XCTUnwrap(URL(string: "file://\(workspaceRoot)/\(deepUnknownBinaryPath)"))
        let target = try XCTUnwrap(FileLinkTarget.parse(url))

        await store.openFileLinkTarget(target, workspaceRoot: workspaceRoot, client: api, preloadTree: true)
        XCTAssertEqual(store.previewFilePath, deepUnknownBinaryPath)
        XCTAssertEqual(store.previewError, "Binary files are not supported in preview")

        // Release delayed background `loadFiles()` triggered by `openFileLinkTarget`
        listGate.open()
        for _ in 0..<40 where store.allWorkspaceFiles.isEmpty {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(store.allWorkspaceFiles.count, 4)
        XCTAssertEqual(store.previewFilePath, deepUnknownBinaryPath, "Background tree preload must NEVER clear active preview")
        XCTAssertEqual(store.previewError, "Binary files are not supported in preview")
        XCTAssertEqual(store.downloadRoot(workspaceRoot: workspaceRoot), workspaceRoot)
    }

    func testConcurrentLoadFilesDeduplicatesAndIgnoresStaleCompletion() async throws {
        let api = StubAuxFileBrowserAPI()
        let oldEntries = [try makeFileEntry(name: "old.txt", path: "old.txt")]
        let newEntries = try sampleEntries()

        let firstGate = AsyncGate()
        let secondGate = AsyncGate()
        var callIndex = 0
        api.listHandler = { _ in
            callIndex += 1
            let current = callIndex
            if current == 1 {
                await firstGate.wait()
                return oldEntries
            } else {
                await secondGate.wait()
                return newEntries
            }
        }

        let store = AuxFileBrowserStore()

        // Two overlapping non-forced loads -> second deduplicates while first is in flight
        let load1 = Task { await store.loadFiles(workspaceRoot: workspaceRoot, client: api, force: false) }
        try? await Task.sleep(nanoseconds: 20_000_000)
        let load1Dup = Task { await store.loadFiles(workspaceRoot: workspaceRoot, client: api, force: false) }
        await load1Dup.value
        XCTAssertEqual(api.listCallCount, 1)

        // User opens a preview while load1 is still in flight, then triggers a forced refresh (load2)
        await store.openFilePreview(deepDebPath, workspaceRoot: workspaceRoot, client: api)
        let load2 = Task { await store.loadFiles(workspaceRoot: workspaceRoot, client: api, force: true) }
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(api.listCallCount, 2)

        // Newer load2 completes first
        secondGate.open()
        await load2.value
        XCTAssertEqual(store.allWorkspaceFiles.count, newEntries.count)
        XCTAssertEqual(store.previewFilePath, deepDebPath)

        // Older load1 finishes later -> must be ignored and must not overwrite list or dismiss preview
        firstGate.open()
        await load1.value
        XCTAssertEqual(store.allWorkspaceFiles.count, newEntries.count)
        XCTAssertEqual(store.previewFilePath, deepDebPath)
        XCTAssertFalse(store.loadingFiles)
    }

    func testStaleAsyncPreviewCompletionCannotClobberNewerFileOrDismissedState() async throws {
        let api = StubAuxFileBrowserAPI()
        let slowGate = AsyncGate()
        let fastContent = try makeFilePreview(path: "README.md", content: "# Fresh README")

        api.previewHandler = { _, path in
            if path == "src/main.swift" {
                await slowGate.wait()
                throw CodegAPIError(code: "io", message: "stale failure", status: 500)
            }
            return fastContent
        }

        let store = AuxFileBrowserStore()

        // Start slow preview for File A
        let slowTask = Task {
            await store.openFilePreview("src/main.swift", workspaceRoot: workspaceRoot, client: api)
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(store.previewFilePath, "src/main.swift")

        // Switch to fast File B before File A completes
        await store.openFilePreview("README.md", workspaceRoot: workspaceRoot, client: api)
        XCTAssertEqual(store.previewFilePath, "README.md")
        XCTAssertEqual(store.previewFileContent, "# Fresh README")
        XCTAssertNil(store.previewError)

        // Slow File A now fails -> stale error must NOT overwrite File B
        slowGate.open()
        await slowTask.value
        XCTAssertEqual(store.previewFilePath, "README.md")
        XCTAssertEqual(store.previewFileContent, "# Fresh README")
        XCTAssertNil(store.previewError)
        XCTAssertFalse(store.loadingPreview)

        // Now start slow File A again, then user explicitly taps Back before it finishes
        let secondGate = AsyncGate()
        api.previewHandler = { _, _ in
            await secondGate.wait()
            return try self.makeFilePreview(path: "src/main.swift", content: "late content")
        }
        let cancelledTask = Task {
            await store.openFilePreview("src/main.swift", workspaceRoot: workspaceRoot, client: api)
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        store.clearPreviewState()
        XCTAssertNil(store.previewFilePath)

        secondGate.open()
        await cancelledTask.value
        XCTAssertNil(store.previewFilePath, "Stale completion after explicit Back must not reopen preview")
        XCTAssertNil(store.previewFileContent)
        XCTAssertNil(store.previewError)
    }

    func testRevealInFileTreeExpandsAncestorsKeepsSiblingsAndSetsPendingRevealRow() async throws {
        let api = StubAuxFileBrowserAPI()
        api.filesToReturn = try sampleEntries()

        let store = AuxFileBrowserStore()
        await store.loadFiles(workspaceRoot: workspaceRoot, client: api)
        store.toggleDirectory("src")

        await store.openFilePreview(deepDebPath, workspaceRoot: workspaceRoot, client: api)
        XCTAssertEqual(store.previewFilePath, deepDebPath)

        store.revealInFileTree(relPath: deepDebPath, workspaceRoot: workspaceRoot, client: api)

        XCTAssertNil(store.previewFilePath)
        XCTAssertEqual(store.pendingRevealRowId, deepDebPath)
        XCTAssertEqual(
            store.expandedDirPaths,
            ["src", "_artifacts", "_artifacts/apelin", "_artifacts/apelin/0.4.19"]
        )
        XCTAssertTrue(store.cachedFlatRows.contains(where: { $0.relPath == deepDebPath }))
        XCTAssertTrue(store.cachedFlatRows.contains(where: { $0.relPath == "src/main.swift" }))
    }

    func testUnresolvedFileLinkResetsStalePayloadAndDisablesDownloadRoot() async throws {
        let api = StubAuxFileBrowserAPI()
        let readme = try makeFilePreview(path: "README.md", content: "hello")
        api.previewHandler = { _, _ in readme }

        let store = AuxFileBrowserStore()
        await store.openFilePreview("README.md", workspaceRoot: workspaceRoot, client: api)
        XCTAssertEqual(store.previewFileContent, "hello")

        let relTarget = try XCTUnwrap(FileLinkTarget.make(rawURL: URL(string: "codeg-path://relative?p=notes.txt")!, rawPath: "notes.txt", fragment: nil))
        await store.openFileLinkTarget(relTarget, workspaceRoot: nil, client: api)

        XCTAssertEqual(store.previewFilePath, "notes.txt")
        XCTAssertNil(store.previewFileContent, "Stale content from prior file must be cleared")
        XCTAssertNil(store.previewRootPath)
        XCTAssertNil(store.downloadRoot(workspaceRoot: nil))
        XCTAssertNotNil(store.previewBinaryInfo)
    }
}

@MainActor
private final class StubAuxFileBrowserAPI: AuxFileBrowserAPI {
    var filesToReturn: [WorkspaceFileEntry] = []
    var listCallCount = 0
    var readPreviewCallCount = 0
    var listHandler: ((String) async throws -> [WorkspaceFileEntry])?
    var previewHandler: ((String, String) async throws -> FilePreviewContent)?
    var homeDirectory: String = "/Users/demo"

    func listWorkspaceFiles(path: String) async throws -> [WorkspaceFileEntry] {
        listCallCount += 1
        if let listHandler {
            return try await listHandler(path)
        }
        return filesToReturn
    }

    func readFilePreview(rootPath: String, path: String) async throws -> FilePreviewContent {
        readPreviewCallCount += 1
        if let previewHandler {
            return try await previewHandler(rootPath, path)
        }
        let data = try JSONSerialization.data(withJSONObject: ["path": path, "content": ""])
        return try JSONDecoder().decode(FilePreviewContent.self, from: data)
    }

    func readWorkspaceFileBase64(rootPath: String, path: String, maxBytes: Int?) async throws -> String {
        ""
    }

    func downloadWorkspaceFile(rootPath: String, path: String) async throws -> Data {
        Data()
    }

    func getHomeDirectory() async throws -> String {
        homeDirectory
    }
}

@MainActor
private final class AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }
}
