import XCTest
@testable import Codeg

final class ReplyLayoutTests: XCTestCase {
    func testFencesTablesAndUnicodeSurvivePaging() {
        let code = "````swift\n```\n\nlet text = 42\n\n````\n\n"
        let table = "|a|b|\n|---|---|\n|一|二|\n\n"
        let text = code + table + "~~~\nx\n\ny\n~~~\n\n" + "结尾👋🏾"
        let pages = ReplyLayout.sections(text, target: 5)
        XCTAssertEqual(pages.joined(), text)
        XCTAssertEqual(pages.first, code)
        XCTAssertEqual(pages[1], table)
        XCTAssertEqual(pages.count, 4)
    }

    func testLargeOutputPreviewIsBoundedAndKeepsOriginal() {
        let text = String(repeating: "👋🏾", count: 35000)
        XCTAssertEqual(ReplyLayout.preview(text)?.count, 1536)
        XCTAssertEqual(text.count, 35000)
        XCTAssertNil(ReplyLayout.preview("short"))
        XCTAssertEqual(ReplyLayout.preview("a\nb\nc", lines: 2), "a\nb")
    }

    func testReferenceLinksAreNotSplit() {
        let text = "[link][id]\n\n[id]: https://example.org"
        XCTAssertEqual(ReplyLayout.sections(text, target: 5), [text])
    }

    func testStreamingMarkdownSplitsSettledBlocksAndKeepsFencesIntact() {
        let settledHeading = "# 标题"
        let settledCode = "```swift\nlet x = 1\n\nlet y = 2\n```"
        let liveTail = "正在输出的 **加粗"
        let source = "\(settledHeading)\n\n\(settledCode)\n\n\(liveTail)"

        let blocks = StreamingMarkdownLayout.split(source)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks[0], .init(text: settledHeading, isComplete: true))
        XCTAssertEqual(blocks[1], .init(text: settledCode, isComplete: true))
        XCTAssertEqual(blocks[2], .init(text: liveTail, isComplete: false))

        // Growing the trailing block keeps earlier settled blocks byte-identical.
        let grown = StreamingMarkdownLayout.split(source + "文字")
        XCTAssertEqual(grown[0], blocks[0])
        XCTAssertEqual(grown[1], blocks[1])
        XCTAssertEqual(grown[2], .init(text: liveTail + "文字", isComplete: false))
    }

    func testStreamingMarkdownRepairsIncompleteSyntaxAndSpecBlocks() {
        XCTAssertEqual(
            StreamingMarkdownLayout.repairIncomplete("```swift\nlet a = 1"),
            "```swift\nlet a = 1\n```"
        )
        XCTAssertEqual(
            StreamingMarkdownLayout.repairIncomplete("~~~~js\nconst a = 1\n```\n"),
            "~~~~js\nconst a = 1\n```\n~~~~"
        )
        XCTAssertEqual(StreamingMarkdownLayout.repairIncomplete("正在写 **重要内容"), "正在写 **重要内容**")
        XCTAssertEqual(StreamingMarkdownLayout.repairIncomplete("删除 ~~旧逻辑"), "删除 ~~旧逻辑~~")
        XCTAssertEqual(StreamingMarkdownLayout.repairIncomplete("调用 `foo"), "调用 `foo`")
        XCTAssertEqual(StreamingMarkdownLayout.repairIncomplete("查看 [文档](https://example.com/a"), "查看 [文档](https://example.com/a)")
        // Do not close a bare opener or half-typed fence marker.
        XCTAssertEqual(StreamingMarkdownLayout.repairIncomplete("``"), "``")
        XCTAssertEqual(StreamingMarkdownLayout.repairIncomplete("文本 **"), "文本 **")

        let streamingSpec = "说明\n\n```spec\n{\"type\":\"Card\""
        XCTAssertEqual(
            StreamingMarkdownLayout.splitSpecAware(streamingSpec, isStreaming: true),
            [.markdown("说明", isComplete: true), .pendingSpec]
        )
        let closedSpec = streamingSpec + "}\n```\n\n后续段落"
        XCTAssertEqual(
            StreamingMarkdownLayout.splitSpecAware(closedSpec, isStreaming: true),
            [
                .markdown("说明", isComplete: true),
                .spec("{\"type\":\"Card\"}"),
                .markdown("后续段落", isComplete: false),
            ]
        )
    }
}
