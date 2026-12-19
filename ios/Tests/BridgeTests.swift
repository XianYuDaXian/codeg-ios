import XCTest
import WebKit
@testable import Codeg

final class BridgeTests: XCTestCase {
    @MainActor
    func testChineseBridgeRoundTrip() async throws {
        let web = WKWebView()
        let text = "你好，语音输入 🎙️"
        let send = try XCTUnwrap(dispatchScript(type: "speech.final", id: "test", payload: ["text": text]))
        let result = try await web.evaluateJavaScript("""
        window.addEventListener('codeg:native', event => window.reply = event.detail.payload.text);
        \(send);
        window.reply
        """)
        XCTAssertEqual(result as? String, text)
    }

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
