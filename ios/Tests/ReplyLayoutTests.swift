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
}
