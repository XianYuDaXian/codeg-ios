import XCTest

final class TranscriptTests: XCTestCase {
    @MainActor
    func testTailVisibleWithoutSwipeAfterOpenResizeSwitchAndFocus() {
        let app = XCUIApplication()
        app.launchArguments = ["-testTranscript"]
        app.launch()
        func verify(_ label: String) {
            let text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
            let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: text)
            XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 10), .completed, String(app.debugDescription.prefix(4000)))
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
