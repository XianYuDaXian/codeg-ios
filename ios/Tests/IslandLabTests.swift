import XCTest
@testable import Codeg

final class IslandLabTests: XCTestCase {
    func testScriptReloadAndFrameIdentity() throws {
        let input = #"{"agent":"codex","title":"测试","style":{"fontSize":14,"iconSize":40},"steps":[{"action":"command","seconds":4,"text":"检查工作区"},{"action":"complete","seconds":3,"text":"完成"}]}"#
        let script = try IslandScript.parse(Data(input.utf8))
        let start = Date()
        let first = script.frame(0, start: start, revision: 2)
        let second = script.frame(1, start: start, revision: 2)
        XCTAssertEqual(first.sessionTitle, "2.1 · 测试")
        XCTAssertEqual(first.labStyle?.font, 14)
        XCTAssertEqual(first.labStyle?.icon, 24)
        XCTAssertEqual(first.commandDescription, "检查工作区")
        XCTAssertEqual(first.startedAt, second.startedAt)
        XCTAssertEqual(second.activityState, "completed")
        XCTAssertNil(second.connectionId)
        XCTAssertThrowsError(try IslandScript.parse(Data(input.replacingOccurrences(of: "command", with: "invalid").utf8)))
        XCTAssertThrowsError(try IslandScript.parse(Data(input.replacingOccurrences(of: ":4,", with: ":0,").utf8)))
        XCTAssertThrowsError(try IslandScript.parse(Data(repeating: 0, count: 65537)))
    }

    @MainActor func testLoggingSwitchAndTestOverride() async throws {
        let suite = UUID().uuidString
        let folder = URL.temporaryDirectory.appendingPathComponent(suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
        let log = ClientLog(defaults: defaults, folder: folder)
        log.record("app", "hidden")
        log.setTesting(true)
        log.record("lab", "visible")
        log.setTesting(false)
        XCTAssertFalse(log.collecting)
        log.setEnabled(true)
        log.record("app", "enabled")
        let text = await log.contents()
        XCTAssertTrue(text.contains("visible"))
        XCTAssertTrue(text.contains("enabled"))
        XCTAssertFalse(text.contains("hidden"))
        await log.clear()
        let cleared = await log.contents()
        XCTAssertTrue(cleared.isEmpty)
    }

    func testRotation() async {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = LogStorage(folder: folder, limit: 55)
        for event in ["oldest", "second", "latest"] { storage.append("test", event) }
        let text = await storage.snapshot()
        XCTAssertFalse(text.contains("oldest"))
        XCTAssertTrue(text.contains("second"))
        XCTAssertTrue(text.contains("latest"))
    }
}
