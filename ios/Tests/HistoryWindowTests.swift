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

    @MainActor
    func testOverviewPrefetchReusesAuthenticatedTail() async throws {
        let client = CodegClient(baseURL: "https://example.invalid", token: "")
        let server = UUID()
        let key = HistoryWindow.key(server: server, conversation: 42)
        XCTAssertNotEqual(key, HistoryWindow.key(server: UUID(), conversation: 42))
        let detail = try CodegJSON.decode(DbConversationDetail.self, from: Data("""
        {"summary":{"id":42,"folderId":1,"agentType":"grok","messageCount":10},
         "turnsOffset":8,"turnsTotal":10,"turns":[{"id":"9","role":"user"},{"id":"10","role":"assistant"}]}
        """.utf8))
        client.historyCache.setObject(HistoryWindow(detail: detail, bytes: 200), forKey: key)
        let row = try await client.prefetchOverviewTail(server: server, id: 42, known: detail.summary)
        XCTAssertEqual(row, detail.summary)
        let chat = ChatSession(client: client, serverId: server, agentType: "grok", agentDisplayName: "Grok",
                               conversation: detail.summary, folder: nil)
        XCTAssertEqual(chat.turns.map(\.id), ["9", "10"])
        XCTAssertEqual(chat.historyOffset, 8)
        XCTAssertFalse(chat.isLoadingHistory)
    }

    func testRetryBudget() {
        var budget = ChatRetryBudget()
        XCTAssertEqual([budget.next(), budget.next(), budget.next()], [1, 2, 4])
        XCTAssertNil(budget.next())
        budget = ChatRetryBudget()
        XCTAssertEqual(budget.next(), 1)
    }

    func testVerifiedOverlapAndRollback() throws {
        func detail(_ start: Int, _ total: Int, _ hash: String, _ rows: String) throws -> DbConversationDetail {
            try CodegJSON.decode(DbConversationDetail.self, from: Data("""
            {"summary":{"id":42,"folderId":1,"agentType":"grok","messageCount":10},
             "turnsOffset":\(start),"turnsTotal":\(total),"prefixHash":"\(hash)","turns":[\(rows)]}
            """.utf8))
        }
        let first = #"{"id":"1","role":"user","timestamp":"2023-11-14T22:13:21Z"}"#
        let tail = (2...5).map { "{\"id\":\"\($0)\"}" }.joined(separator: ",")
        let cached = HistoryWindow(detail: try detail(0, 5, "cbf29ce484222325", first + "," + tail), bytes: 200)
        XCTAssertEqual(cached.refreshIndex, 1)
        let update = try detail(1, 6, "7060d8542023feb2", tail + #",{"id":"6"}"#)
        XCTAssertTrue(cached.accepts(update, at: 1))
        XCTAssertEqual(HistoryWindow(detail: update, bytes: 100, base: cached).turns.map(\.id), ["1", "2", "3", "4", "5", "6"])
        XCTAssertFalse(cached.accepts(try detail(1, 5, "ffffffffffffffff", tail), at: 1))
        XCTAssertFalse(cached.accepts(try detail(1, 1, "7060d8542023feb2", ""), at: 1))
    }

    func testQuestionAndSecretPresentation() {
        let input = #"{"questions":[{"question":"部署在哪里？"}]}"#
        let output = #"{"answers":[{"selected":["本机","测试服"]}],"declined":false}"#
        let result = QuestionPresentation.parse(name: "ask_user_question", input: input, output: output)
        XCTAssertEqual(result?.prompt, "部署在哪里？")
        XCTAssertEqual(result?.answer, "本机、测试服")
        XCTAssertEqual(QuestionPresentation.parse(name: "ask_user_question", input: input, output: #"{"declined":true}"#)?.answer, "已跳过")
        XCTAssertNil(QuestionPresentation.parse(name: "shell", input: input, output: output))
        XCTAssertEqual(QuestionPresentation.parse(name: "request_user_input", input: #"{"questions":[{"isSecret":true}]}"#, output: "raw")?.answer, "已隐藏私密回答")
    }

    func testStreamingChunksPreserveUnicodeAndBoundLayout() {
        let stream = StreamingChunks()
        let text = String(repeating: "中👩🏽‍💻abc", count: 2100) + "\n\n```swift\nlet a = 1\n```"
        for length in [500, 2000, 10000, text.count, 100] {
            let prefix = String(text.prefix(length))
            let chunks = stream.parts(prefix)
            XCTAssertEqual(chunks.joined(), prefix)
            XCTAssertTrue(chunks.allSatisfy { $0.count <= 1024 })
        }
        XCTAssertEqual(stream.parts("重写"), ["重写"])
    }
}
