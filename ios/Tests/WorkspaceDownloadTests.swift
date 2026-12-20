import XCTest
@testable import Codeg

final class WorkspaceDownloadTests: XCTestCase {
    @MainActor func testWorkspaceTransfer() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkspaceTransferProtocol.self]
        let client = CodegClient(baseURL: "https://example.invalid", token: "fixture", configuration: config)
        let file = try await client.downloadWorkspaceFile(rootPath: "/C:/demo", path: "C:\\demo\\test.bin")
        XCTAssertEqual(file, Data([0, 255, 128]))
        let zip = try await client.downloadWorkspaceDir(rootPath: "/home/demo", path: "/home/demo/目录")
        XCTAssertEqual(zip, Data([80, 75, 3, 4]))
        let fallback = try await client.downloadWorkspaceFile(rootPath: "/home/demo", path: "legacy.txt")
        XCTAssertEqual(fallback, Data("ok".utf8))
        do {
            _ = try await client.downloadWorkspaceFile(rootPath: "/home/demo", path: "missing")
            XCTFail("a missing file must not trigger the legacy endpoint")
        } catch let error as CodegAPIError {
            XCTAssertEqual(error.code, "not_found")
        }
    }

    func testLinuxLinksPreserveRootAndCase() throws {
        let url = try XCTUnwrap(URL(string: "file:///home/demo/My%20App/子目录/Code%2520A.txt#L12"))
        let link = try XCTUnwrap(FileLinkTarget.parse(url))
        let file = try XCTUnwrap(link.resolveForServer(workspaceRoot: "/home/demo/My App/"))
        XCTAssertTrue(file.isInsideWorkspace)
        XCTAssertEqual(file.rootPath, "/home/demo/My App/")
        XCTAssertEqual(file.relPath, "子目录/Code%20A.txt")
        XCTAssertEqual(link.lineStart, 12)
        XCTAssertFalse(try XCTUnwrap(link.resolveForServer(workspaceRoot: "/home/demo/my app")).isInsideWorkspace)
        let encoded = try XCTUnwrap(FileLinkTarget.parse(try XCTUnwrap(URL(string: "/home/demo/My%20App/%E5%AD%90%E7%9B%AE%E5%BD%95/Code%2520A.txt"))))
        XCTAssertEqual(encoded.resolveForServer(workspaceRoot: "/")?.relPath, "home/demo/My App/子目录/Code%20A.txt")
        XCTAssertEqual(encoded.resolveForServer(workspaceRoot: "/home/demo/My App")?.relPath, "子目录/Code%20A.txt")
    }

    @MainActor func testWindowsAndLinuxDownloads() async throws {
        for raw in ["/C:/Project/dist/file.pdf", "file:///C:/Project/dist/file.pdf", "C:/Project/dist/file.pdf"] {
            let link = try XCTUnwrap(FileLinkTarget.parse(try XCTUnwrap(URL(string: raw))))
            let result = try XCTUnwrap(link.resolveForServer(workspaceRoot: "c:\\project"))
            XCTAssertTrue(result.isInsideWorkspace)
            XCTAssertEqual(result.relPath, "dist/file.pdf")
        }
        let win = try CodegClient.downloadPaths(rootPath: "/C:/Project", path: "C:\\Project\\dist\\图 片.png")
        XCTAssertEqual(win.root, "C:/Project")
        XCTAssertEqual(win.relative, "dist/图 片.png")
        XCTAssertEqual(try CodegClient.downloadPaths(rootPath: "/", path: "/etc/example").relative, "etc/example")
        XCTAssertEqual(try CodegClient.downloadPaths(rootPath: "/srv/data", path: "./文档/a b").relative, "文档/a b")
        XCTAssertThrowsError(try CodegClient.downloadPaths(rootPath: "/srv/data", path: "/srv/Data/other"))
        XCTAssertThrowsError(try CodegClient.downloadPaths(rootPath: "/srv/data", path: "../other"))
    }
}

private final class WorkspaceTransferProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 2048)
            while stream.hasBytesAvailable {
                let n = stream.read(&bytes, maxLength: 2048)
                if n <= 0 { break }
                body.append(contentsOf: bytes.prefix(n))
            }
        }
        let params = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let url = request.url!
        let result: (Int, Data)
        switch (url.path, params?["rootPath"] as? String ?? "", params?["path"] as? String ?? "") {
        case ("/api/download_workspace_file", "C:/demo", "test.bin"): result = (200, Data([0, 255, 128]))
        case ("/api/download_workspace_dir", "/home/demo", "目录"): result = (200, Data([80, 75, 3, 4]))
        case ("/api/download_workspace_file", "/home/demo", "legacy.txt"): result = (404, Data())
        case ("/api/read_workspace_file_base64", "/home/demo", "legacy.txt"): result = (200, Data("\"b2s=\"".utf8))
        case ("/api/download_workspace_file", "/home/demo", "missing"):
            result = (404, Data(#"{"code":"not_found","message":"File does not exist"}"#.utf8))
        default: result = (400, Data())
        }
        let response = HTTPURLResponse(url: url, statusCode: result.0, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: result.1)
        client?.urlProtocolDidFinishLoading(self)
    }
}
