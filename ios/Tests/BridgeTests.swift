import XCTest
@testable import Codeg

final class BridgeTests: XCTestCase {
    func testVoiceWireFormatAndChunking() {
        XCTAssertEqual(AudioSelfCheck.failures(), [])
    }

    func testTrustedServerOriginIncludesPortAndScheme() throws {
        let base = "https://lan.example:8081"
        XCTAssertTrue(originsMatch(try XCTUnwrap(URL(string: base + "/workspace")), base))
        XCTAssertFalse(originsMatch(try XCTUnwrap(URL(string: "http://lan.example:8081")), base))
        XCTAssertFalse(originsMatch(try XCTUnwrap(URL(string: "https://lan.example:8082")), base))
    }
}
