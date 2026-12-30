import XCTest

final class TranscriptTests: XCTestCase {
    @MainActor
    func testSideAnswerScrollAndExpand() {
        let app = XCUIApplication()
        app.launchArguments = ["-testTranscript", "-testSideAnswer"]
        app.launch()
        let expand = app.buttons["查看全文"]
        XCTAssertTrue(expand.waitForExistence(timeout: 15))
        expand.tap()
        let done = app.buttons["完成"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        let reader = app.scrollViews["chat.answer.reader"]
        let end = reader.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "ANSWER_END")).firstMatch
        for _ in 0..<6 where !end.isHittable { reader.swipeUp() }
        XCTAssertTrue(end.isHittable)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        let inline = app.scrollViews["chat.interactions"]
        inline.swipeUp()
        XCTAssertFalse(expand.isHittable)
    }

    @MainActor
    func testTailVisibleWithoutSwipeAfterOpenResizeSwitchAndFocus() {
        let app = XCUIApplication()
        app.launchArguments = ["-testTranscript"]
        app.launch()
        func verify(_ label: String) {
            let text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
            let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: text)
            XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 25), .completed, String(app.debugDescription.prefix(4000)))
            print("Visible transcript: \(label) \(text.frame)")
        }
        verify("TAILVISIBLE")
        app.buttons["Resize"].tap()
        verify("TAILVISIBLE")
        app.buttons["Resize"].tap()
        verify("TAILVISIBLE")
        app.buttons["Short"].tap()
        verify("SHORTVISIBLE")
        app.buttons["Long"].tap()
        verify("TAILVISIBLE")
        let composer = app.textViews.firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap()
        composer.typeText("test")
        print("Software keyboard visible: \(app.keyboards.firstMatch.exists)")
        verify("TAILVISIBLE")
    }
}
