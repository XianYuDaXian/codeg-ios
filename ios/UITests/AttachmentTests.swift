import XCTest

final class AttachmentTests: XCTestCase {
    @MainActor
    func testScrollPreviewDragDeleteAndConfirmClear() {
        let app = XCUIApplication()
        app.launchArguments = ["-testTranscript", "-testAttachments"]
        app.launch()
        let clear = app.buttons["draft.clear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 12))
        let first = app.buttons["预览或编辑图片 image-1.jpg"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        first.tap()
        let remove = app.buttons["draft.deletePhoto"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.doubleTap()
        center.press(forDuration: 0.12, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)))
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        XCTAssertTrue(first.isHittable)
        let strip = app.scrollViews["draft.strip"]
        strip.swipeLeft()
        strip.swipeLeft()
        let last = app.buttons["预览或编辑图片 image-12.jpg"]
        XCTAssertTrue(last.isHittable)
        XCTAssertTrue(clear.isHittable)
        last.tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        XCTAssertFalse(last.exists)
        XCTAssertTrue(clear.isHittable)
        clear.tap()
        app.buttons["取消"].tap()
        XCTAssertTrue(clear.exists)
        clear.tap()
        app.buttons["清空附件"].tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.textViews.firstMatch.exists)
        let photo = app.buttons["预览图片 只读"]
        photo.tap()
        let hint = app.staticTexts["双指捏合或双击缩放 · 上下拖动退出"]
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        XCTAssertFalse(remove.exists)
        center.doubleTap()
        center.press(forDuration: 0.12, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
        XCTAssertTrue(hint.waitForNonExistence(timeout: 5))
        XCTAssertTrue(photo.isHittable)
    }
}
