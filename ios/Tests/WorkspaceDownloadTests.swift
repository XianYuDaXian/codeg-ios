import XCTest
@testable import Codeg

final class WorkspaceDownloadTests: XCTestCase {
    func testLinuxLinksPreserveRootAndCase() throws {
        let url = try XCTUnwrap(URL(string: "file:///home/demo/My%20App/子目录/Code%2520A.txt#L12"))
        let link = try XCTUnwrap(FileLinkTarget.parse(url))
        let file = try XCTUnwrap(link.resolveForServer(workspaceRoot: "/home/demo/My App/"))
        XCTAssertTrue(file.isInsideWorkspace)
        XCTAssertEqual(file.rootPath, "/home/demo/My App/")
        XCTAssertEqual(file.relPath, "子目录/Code%20A.txt")
        XCTAssertEqual(link.lineStart, 12)
        XCTAssertFalse(try XCTUnwrap(link.resolveForServer(workspaceRoot: "/home/demo/my app")).isInsideWorkspace)
        XCTAssertEqual(link.resolveForServer(workspaceRoot: "/")?.relPath, "home/demo/My App/子目录/Code%20A.txt")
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
