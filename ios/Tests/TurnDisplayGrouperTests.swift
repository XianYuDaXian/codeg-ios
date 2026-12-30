import XCTest
@testable import Codeg

final class TurnDisplayGrouperTests: XCTestCase {
    func testConsecutiveAssistantTurnsCollapseIntoOneContinuousGroup() {
        let turns = [
            MessageTurn(id: "u1", role: "user", blocks: [.text("修复 bug")], timestamp: "2026-12-25T08:55:00Z"),
            MessageTurn(
                id: "a1",
                role: "assistant",
                blocks: [
                    .toolUse(id: "t1", name: "shell", inputPreview: "{\"cmd\":\"ls\"}", status: "completed"),
                    .toolResult(id: "t1", outputPreview: "ok", isError: false),
                ],
                timestamp: "2026-12-25T08:55:10Z",
                model: "gpt-5",
                durationMs: 1200,
                completedAt: "2026-12-25T08:55:11Z",
                usage: TurnUsage(inputTokens: 100, outputTokens: 20)
            ),
            MessageTurn(
                id: "a2",
                role: "assistant",
                blocks: [.thinking("checking agy.go")],
                timestamp: "2026-12-25T08:55:12Z",
                durationMs: 2000,
                completedAt: "2026-12-25T08:55:14Z"
            ),
            MessageTurn(
                id: "a3",
                role: "assistant",
                blocks: [
                    .toolUse(id: "t2", name: "edit", inputPreview: "{}", status: "completed"),
                    .toolResult(id: "t2", outputPreview: "done", isError: false),
                    .text("已经修复完成。"),
                ],
                timestamp: "2026-12-25T08:55:15Z",
                model: "gpt-5",
                durationMs: 3000,
                completedAt: "2026-12-25T08:56:00Z",
                sourceTurnId: "src-a3",
                usage: TurnUsage(inputTokens: 200, outputTokens: 80, cacheReadInputTokens: 50)
            ),
        ]

        let display = TurnDisplayGrouper.group(turns)
        XCTAssertEqual(display.count, 2)
        XCTAssertEqual(display[0].id, "u1")
        XCTAssertEqual(display[1].id, "a1")
        XCTAssertEqual(display[1].memberIds, ["a1", "a2", "a3"])
        XCTAssertEqual(display[1].turn.actionTurnId, "src-a3")
        XCTAssertEqual(display[1].turn.durationMs, 6200)
        XCTAssertEqual(display[1].turn.completedAt, "2026-12-25T08:56:00Z")
        XCTAssertEqual(display[1].turn.usage, TurnUsage(inputTokens: 300, outputTokens: 100, cacheReadInputTokens: 50))

        let prepared = PreparedAssistant(display[1].turn.blocks)
        XCTAssertEqual(prepared.groups.count, 1)
        XCTAssertEqual(prepared.groups[0].steps.count, 3)
        XCTAssertEqual(prepared.groups[0].finalOutputs.count, 1)
    }

    func testUserInterjectionSplitsAssistantGroups() {
        let turns = [
            MessageTurn(id: "u1", role: "user", blocks: [.text("开始")]),
            MessageTurn(id: "a1", role: "assistant", blocks: [.toolUse(id: "t1", name: "shell", inputPreview: nil, status: "completed")]),
            MessageTurn(id: "a2", role: "assistant", blocks: [.toolUse(id: "t2", name: "shell", inputPreview: nil, status: "completed")]),
            MessageTurn(id: "u2", role: "user", blocks: [.text("插话：先别改这里")]),
            MessageTurn(id: "a3", role: "assistant", blocks: [.toolUse(id: "t3", name: "shell", inputPreview: nil, status: "completed")]),
            MessageTurn(id: "a4", role: "assistant", blocks: [.text("好的")]),
        ]

        let display = TurnDisplayGrouper.group(turns)
        XCTAssertEqual(display.map(\.id), ["u1", "a1", "u2", "a3"])
        XCTAssertEqual(display[1].memberIds, ["a1", "a2"])
        XCTAssertEqual(display[3].memberIds, ["a3", "a4"])
    }

    func testQuestionToolKeepsStepsBeforeAndAfterInOrder() {
        let qInput = #"{"questions":[{"question":"要部署吗？"}]}"#
        let qOutput = #"{"answers":[{"selected":["部署"]}],"declined":false}"#
        let turns = [
            MessageTurn(id: "a1", role: "assistant", blocks: [
                .toolUse(id: "t1", name: "read_file", inputPreview: nil, status: "completed"),
                .toolResult(id: "t1", outputPreview: "ok", isError: false),
            ]),
            MessageTurn(id: "a2", role: "assistant", blocks: [
                .toolUse(id: "q1", name: "ask_user_question", inputPreview: qInput, status: "completed"),
            ]),
            MessageTurn(id: "a3", role: "assistant", blocks: [
                .toolResult(id: "q1", outputPreview: qOutput, isError: false),
                .toolUse(id: "t2", name: "shell", inputPreview: nil, status: "completed"),
                .toolResult(id: "t2", outputPreview: "deployed", isError: false),
                .text("已部署。"),
            ]),
        ]

        let display = TurnDisplayGrouper.group(turns)
        XCTAssertEqual(display.count, 1)
        let prepared = PreparedAssistant(display[0].turn.blocks)
        XCTAssertEqual(prepared.groups.count, 1)
        XCTAssertEqual(prepared.groups[0].steps.count, 3)
        guard prepared.groups[0].steps.count == 3,
              case .toolGroup(let before) = prepared.groups[0].steps[0].body,
              case .question(let card) = prepared.groups[0].steps[1].body,
              case .toolGroup(let after) = prepared.groups[0].steps[2].body,
              case .text(let reply) = prepared.groups[0].finalOutputs.first?.body else {
            return XCTFail("Question must stay between its adjacent tools")
        }
        XCTAssertEqual(before.first?.toolCallId, "t1")
        XCTAssertEqual(after.first?.toolCallId, "t2")
        XCTAssertEqual(card.prompt, "要部署吗？")
        XCTAssertEqual(card.answer, "部署")
        XCTAssertEqual(reply, "已部署。")
    }

    func testQuestionSnapshotKeepsInputOrderAndSelections() throws {
        let input = #"{"arguments":{"questions":[{"id":"build","question":"打包吗？","options":[{"label":"直接打包 258 (Recommended)","description":"生成安装包"},"暂存"]},{"id":"type","question":"格式？","multi_select":true,"options":["IPA","DEB"]}]}}"#
        let output = #"{"kind":"json","value":{"result":{"Ok":{"structuredContent":{"answers":[{"id":"type","selected":["IPA","DEB"]},{"id":"build","selected":["直接打包 258 (Recommended)"]}]}}}}}"#
        let card = try XCTUnwrap(QuestionPresentation.parse(name: "mcp__codeg-mcp__ask_user_question", input: input, output: output))
        XCTAssertEqual(card.questions.map(\.spec.question), ["打包吗？", "格式？"])
        XCTAssertEqual(card.questions.first?.spec.options.first?.description, "生成安装包")
        XCTAssertEqual(card.questions.first?.selected, ["直接打包 258 (Recommended)"])
        XCTAssertEqual(card.questions.last?.selected, ["IPA", "DEB"])
        XCTAssertTrue(card.questions.last?.spec.multiSelect == true)
        XCTAssertNil(QuestionPresentation.parse(name: "Search ask_user_question", input: #"{"pattern":"ask_user_question"}"#, output: "found 10 matches"))
        let pieces = [TurnPiece(id: "1", body: .thinking("before")), TurnPiece(id: "2", body: .question(card)),
                      TurnPiece(id: "3", body: .thinking("after")), TurnPiece(id: "4", body: .text("done"))]
        let split = TurnView.splitTurnPieces(pieces)
        XCTAssertEqual(split.steps.map(\.id), ["1", "2", "3"])
        XCTAssertEqual(split.finalOutputs.map(\.id), ["4"])
    }

    func testQuestionTextFallbackAndPrivateAnswers() throws {
        let input = #"{"questions":[{"id":"a","question":"打包吗？","options":["继续","取消"]}]}"#
        let body = #"User has answered your questions: "打包吗？"="继续". You can now continue with the user's answers in mind."#
        XCTAssertEqual(QuestionPresentation.parse(name: "ask_user_question", input: input, output: "{}", content: body)?.answer, "继续")
        let secret = #"{"questions":[{"id":"k","question":"密钥","is_secret":true},{"id":"a","question":"打包吗？"}]}"#
        let result = #"{"answers":{"a":{"answers":["继续"]},"k":{"answers":["sensitive"]}}}"#
        let card = try XCTUnwrap(QuestionPresentation.parse(name: "request_user_input", input: secret, output: result))
        XCTAssertTrue(card.questions.first?.selected.isEmpty == true)
        XCTAssertFalse(String(describing: card).contains("sensitive"))
        XCTAssertEqual(card.questions.last?.selected, ["继续"])
    }

    func testInterruptedToolAndTurnErrorSplitStepsIntoSeparateGroups() {
        let blocks: [ContentBlock] = [
            .toolUse(id: "t1", name: "shell", inputPreview: nil, status: "completed"),
            .toolResult(id: "t1", outputPreview: "ok", isError: false),
            .toolUse(id: "t2", name: "shell", inputPreview: nil, status: "in_progress"),
            .turnError("用户已中止"),
            .toolUse(id: "t3", name: "shell", inputPreview: nil, status: "completed"),
            .toolResult(id: "t3", outputPreview: "retried", isError: false),
            .text("重试成功"),
        ]

        let prepared = PreparedAssistant(blocks)
        XCTAssertEqual(prepared.groups.count, 2)
        guard case .toolGroup(let firstTools) = prepared.groups[0].steps.first?.body,
              case .error(let errMsg) = prepared.groups[0].finalOutputs.first?.body else {
            return XCTFail("Expected interrupted tools and error in first segment")
        }
        XCTAssertEqual(firstTools.count, 2)
        XCTAssertTrue(firstTools[1].isCancelled)
        XCTAssertEqual(errMsg, "用户已中止")

        guard case .toolGroup(let secondTools) = prepared.groups[1].steps.first?.body,
              case .text(let reply) = prepared.groups[1].finalOutputs.first?.body else {
            return XCTFail("Expected resumed tools and final reply in second segment")
        }
        XCTAssertEqual(secondTools.count, 1)
        XCTAssertEqual(reply, "重试成功")
    }
}