import XCTest
import UserNotifications
@testable import Codeg

final class NotificationFileTests: XCTestCase {
    @MainActor func testColdStartDefersTapAndResolvesLegacyPayloadOnce() throws {
        let relay = ActivityNotificationRelay()
        let server = UUID().uuidString
        let info: [AnyHashable: Any] = ["url": "bad", "serverId": server, "sessionId": "external-17", "turnId": "t2"]
        let url = try XCTUnwrap(ActivityNotificationRelay.destination(info))
        relay.receive(url)
        XCTAssertNil(relay.take(ready: false))
        let target = try XCTUnwrap(CodegActivityLink.parse(try XCTUnwrap(relay.take(ready: true))))
        XCTAssertEqual(target.serverId, server)
        XCTAssertEqual(target.sessionId, "external-17")
        XCTAssertNil(relay.take(ready: true))
        let invalidPayload: [AnyHashable: Any] = ["url": "https://example.com"]
        XCTAssertNil(ActivityNotificationRelay.destination(invalidPayload))
        for id in ["49", "pa:0", "pa:12"] {
            let link = try XCTUnwrap(CodegActivityLink.url(sessionId: id, serverId: server, turnId: nil))
            let payload: [AnyHashable: Any] = ["url": link.absoluteString]
            XCTAssertEqual(ActivityNotificationRelay.destination(payload), link)
        }
    }

    func testPlainAndInlinePaths() throws {
        let source = #"目录：`C:\Users\Demo\资料 图\`，中轴：`中轴校区-1.png` 至 `中轴校区-7.png`。"#
        let links = AssistantPaths.matches(in: source)
        XCTAssertEqual(links.map(\.path), ["C:/Users/Demo/资料 图/", "C:/Users/Demo/资料 图/中轴校区-1.png", "C:/Users/Demo/资料 图/中轴校区-7.png"])
        let path = #"报告：C:\Users\Demo\Downloads\石门中学灯湖中轴校区 26 秋教辅_缴费指引.pdf。"#
        XCTAssertEqual(AssistantPaths.matches(in: path).first?.path, "C:/Users/Demo/Downloads/石门中学灯湖中轴校区 26 秋教辅_缴费指引.pdf")
        let swift = try XCTUnwrap(AssistantPaths.matches(in: "见 src/main.swift#L10-L12，或 /tmp/a.mp4").first)
        XCTAssertEqual(swift.lineStart, 10)
        XCTAssertEqual(swift.lineEnd, 12)
        XCTAssertEqual(AssistantPaths.matches(in: "见 src/main.swift#L10-L12，或 /tmp/a.mp4").last?.path, "/tmp/a.mp4")
        XCTAssertEqual(AssistantPaths.matches(in: "`C:\\a b\\test.pdf` ").first?.path, "C:/a b/test.pdf")
        let target = try XCTUnwrap(FileLinkTarget.parse(URL(string: "file:///C:/a%20b/test.pdf")!))
        XCTAssertTrue(target.resolveForServer(workspaceRoot: "C:/a b")?.isInsideWorkspace == true)
    }

    func testInlineWebLinksAndCommands() {
        for address in ["http://127.0.0.1:8768/mobile/loader.user.js", "http://192.168.0.8:8768/mobile/", "https://example.org/a?x=1&y=2#top"] {
            let output = AssistantPaths.markdown("打开 `\(address)`。")
            XCTAssertEqual(output, "打开 <\(address)>。")
            XCTAssertEqual(AssistantPaths.markdown(output), output)
        }
        XCTAssertEqual(AssistantPaths.markdown("访问 educ.gdxh.com.cn，"), "访问 [educ.gdxh.com.cn](https://educ.gdxh.com.cn)，")
        for command in ["`python -B tools/test_mobile.py`", "`curl http://localhost:8768/a.js`", "`1.2.0`", "`[doc](src/a.md)`"] {
            XCTAssertEqual(AssistantPaths.markdown(command), command)
        }
    }

    func testNoNestedLinksOrCodeChanges() throws {
        let raw = "[foo.pdf](https://example.org/foo.pdf) https://example.org/file.png /goal v1.2.3\n```swift\nlet f = \"/tmp/demo.pdf\"\n```"
        XCTAssertEqual(AssistantPaths.markdown(raw), raw)
        let md = AssistantPaths.markdown("文件 `报告.pdf`，视频 demo.mp4")
        XCTAssertEqual(md.components(separatedBy: "codeg-path://").count, 3)
        XCTAssertEqual(AssistantPaths.markdown(md), md)
        let linked = AssistantPaths.markdown("见 `C:\\a b\\test.pdf`")
        let linkRange = linked.range(of: #"codeg-path:///[^)]+"#, options: .regularExpression)
        let linkURL = try XCTUnwrap(linkRange.flatMap { URL(string: String(linked[$0])) })
        XCTAssertEqual(AssistantPaths.parse(linkURL)?.path, "C:/a b/test.pdf")
    }

    func testMarkdownFileLinksAndRelativePaths() throws {
        let md = AssistantPaths.markdown("下载 [Codeg-unsigned.ipa](C:\\Users\\Demo\\build\\Codeg-unsigned.ipa)")
        XCTAssertFalse(md.contains("[["))
        let absURL = try XCTUnwrap(md.range(of: #"codeg-path:///[^)]+"#, options: .regularExpression).flatMap { URL(string: String(md[$0])) })
        XCTAssertEqual(AssistantPaths.parse(absURL)?.path, "C:/Users/Demo/build/Codeg-unsigned.ipa")
        XCTAssertEqual(AssistantPaths.markdown(md), md)

        let relMD = AssistantPaths.markdown("见 [main.swift](src/main.swift#L10-L12)")
        let relURL = try XCTUnwrap(relMD.range(of: #"codeg-path://relative[^)]+"#, options: .regularExpression).flatMap { URL(string: String(relMD[$0])) })
        let relTarget = try XCTUnwrap(AssistantPaths.parse(relURL))
        XCTAssertEqual(relTarget.path, "src/main.swift")
        XCTAssertEqual(relTarget.lineStart, 10)
        XCTAssertEqual(relTarget.lineEnd, 12)
        XCTAssertEqual(relTarget.resolveForServer(workspaceRoot: "C:/repo")?.relPath, "src/main.swift")
        XCTAssertEqual(relTarget.resolveForServer(workspaceRoot: "C:/repo")?.isInsideWorkspace, true)

        let bare = AssistantPaths.markdown("见 src/main.swift#L3")
        let bareURL = try XCTUnwrap(bare.range(of: #"codeg-path://relative[^)]+"#, options: .regularExpression).flatMap { URL(string: String(bare[$0])) })
        XCTAssertEqual(AssistantPaths.parse(bareURL)?.path, "src/main.swift")
        XCTAssertEqual(AssistantPaths.parse(bareURL)?.lineStart, 3)

        let fileMD = AssistantPaths.markdown("见 [a.md](file:///C:/My%20Project/a.md)")
        let fileURL = try XCTUnwrap(fileMD.range(of: #"codeg-path:///[^)]+"#, options: .regularExpression).flatMap { URL(string: String(fileMD[$0])) })
        XCTAssertEqual(AssistantPaths.parse(fileURL)?.path, "C:/My Project/a.md")

        let outside = try XCTUnwrap(FileLinkTarget.parse(URL(string: "file:///C:/Users/Demo/other/a.md")!))
        let resolved = try XCTUnwrap(outside.resolveForServer(workspaceRoot: "C:/Users/Demo/repo"))
        XCTAssertFalse(resolved.isInsideWorkspace)
        XCTAssertEqual(resolved.rootPath, "C:/Users/Demo/other/")
        XCTAssertEqual(resolved.relPath, "a.md")

        let dotdot = try XCTUnwrap(FileLinkTarget.parse(URL(string: "file:///C:/Users/Demo/repo/other/sub/../a.md")!))
        let dotResolved = try XCTUnwrap(dotdot.resolveForServer(workspaceRoot: "C:/Users/Demo/repo/sub"))
        XCTAssertFalse(dotResolved.isInsideWorkspace)
        XCTAssertEqual(dotResolved.rootPath, "C:/Users/Demo/repo/other/")
        XCTAssertEqual(dotResolved.relPath, "a.md")
    }

    func testPreviewTypes() {
        for name in ["readme.md", "test.py", "test.tsx", "app.yml", "data.csv", "Dockerfile", "config.json", "a.txt"] { XCTAssertEqual(WorkspacePreviewKind.classify(name), .text) }
        for name in ["photo.HEIC", "img.png", "a.webp", "a.jpg"] { XCTAssertEqual(WorkspacePreviewKind.classify(name), .image) }
        for name in ["demo.mp4", "a.MOV", "a.m4v", "music.m4a"] { XCTAssertEqual(WorkspacePreviewKind.classify(name), .media) }
        XCTAssertEqual(WorkspacePreviewKind.classify("book.pdf"), .pdf)
        XCTAssertEqual(WorkspacePreviewKind.classify("doc.docx"), .document)
        XCTAssertEqual(WorkspacePreviewKind.classify("file.zip"), .archive)
    }
}
