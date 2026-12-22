import XCTest
@testable import Codeg

final class HistoryWindowTests: XCTestCase {
    private func turn(_ n: Int, _ role: String) throws -> MessageTurn {
        try CodegJSON.decode(MessageTurn.self, from: Data("""
        {"id":"t\(n)","role":"\(role)","timestamp":"2023-11-14T22:13:2\(n).000Z"}
        """.utf8))
    }

    func testRustWindowVectorsAndRewrite() throws {
        let sample = try [turn(1, "user"), turn(2, "assistant"), turn(3, "system")]
        let seed = "cbf29ce484222325"
        XCTAssertEqual(HistoryWindow.extend(seed, with: sample.prefix(1)), "7060d8542023feb2")
        XCTAssertEqual(HistoryWindow.extend(seed, with: sample[...]), "f171a62320fc10d3")
        XCTAssertNotEqual(HistoryWindow.extend(seed, with: sample.dropFirst()), "f171a62320fc10d3")
        XCTAssertNil(HistoryWindow.extend("bad-seed", with: sample[...]))
    }

    func testRetryBudget() {
        var budget = ChatRetryBudget()
        XCTAssertEqual([budget.next(), budget.next(), budget.next()], [1, 2, 4])
        XCTAssertNil(budget.next())
        budget = ChatRetryBudget()
        XCTAssertEqual(budget.next(), 1)
    }
}
