import XCTest

final class IslandHomeTests: XCTestCase {
    @MainActor
    func testTapCompactActivityFromHome() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments = ["-testIslandLab"]
        app.launch()
        let start = app.buttons["运行演示"]
        let stop = app.buttons["停止测试"]
        XCTAssertTrue(start.waitForExistence(timeout: 12))
        start.tap()
        guard stop.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        let size = app.frame.size
        // CI uses an iPhone 16. The pill is centered 37 points from the top.
        guard size.width == 393, size.height == 852 else { throw XCTSkip("Requires iPhone 16 simulator") }
        XCUIDevice.shared.press(.home)
        // The process can switch between suspended and running during the Home animation.
        let backgroundStates: [XCUIApplication.State] = [.runningBackground, .runningBackgroundSuspended]
        let deadline = Date().addingTimeInterval(12)
        var state = app.state
        while !backgroundStates.contains(state), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            state = app.state
        }
        print("Home transition: \(state.rawValue)")
        guard backgroundStates.contains(state) else { return XCTFail("Home transition failed: \(state.rawValue)") }
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let pill = home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 37 / size.height))
        // Step 2 is still inside the initial background grace period. Require a later frame.
        sleep(21)
        for _ in 0..<3 {
            sleep(1)
            pill.tap()
            if app.wait(for: .runningForeground, timeout: 2) { break }
        }
        guard app.state == .runningForeground else {
            add(XCTAttachment(screenshot: XCUIScreen.main.screenshot()))
            print(home.debugDescription.prefix(2500))
            app.activate()
            return XCTFail("Compact activity did not open Codeg: \(app.debugDescription.prefix(5000))")
        }
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        let background = app.descendants(matching: .any).matching(identifier: "lab.backgroundFrame").firstMatch
        guard background.waitForExistence(timeout: 4) else { return XCTFail(app.debugDescription) }
        let label = background.label
        print("Background ActivityKit readback: \(label)")
        XCTAssertTrue((4...9).contains { label.hasPrefix("1.\($0)") }, app.debugDescription)
        stop.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        #else
        throw XCTSkip("Simulator only")
        #endif
    }
}
