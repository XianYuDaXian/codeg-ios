import ActivityKit
import XCTest
@testable import Codeg

final class IslandInteractionTests: XCTestCase {
    @MainActor
    func testInteractionsAcrossAgentsKeepRequestAndChoiceIndices() throws {
        for agent in ["grok", "codex", "agy"] {
            let chat = ChatSession(client: CodegClient(baseURL: "https://example.invalid", token: ""),
                                   serverId: UUID(), agentType: agent, agentDisplayName: agent,
                                   conversation: nil, folder: nil)
            var frames: [ActivitySignal] = []
            chat.onActivity = { frames.append($0) }
            let labels = ["全程流畅，收尾正常 (Recommended)", "有卡顿或延迟", "尾段选择题未显示", "中途消失过"]
            chat.apply(["type": "question_request", "question_id": "q/1", "questions": [
                ["id": "a", "question": "效果如何？", "options": labels.map { ["label": $0] }]
            ]])
            let question = try XCTUnwrap(frames.last)
            XCTAssertEqual(question.pendingRequestId, "q/1")
            XCTAssertTrue(CodegActivityLink.isSessionToken(question.turnId))
            XCTAssertEqual(question.detail?.choices, ["全程流畅，收尾正常", "有卡顿或延迟", "尾段选择题未显示", "中途消失过"])
            XCTAssertEqual(chat.pendingQuestion?.questions.first?.options.first?.label, labels[0])
            chat.apply(["type": "question_resolved", "question_id": "q/1"])
            chat.apply(["type": "permission_request", "request_id": "perm/2", "options": [
                ["kind": "allow_once", "option_id": "yes"], ["kind": "reject_once", "option_id": "no"]]])
            XCTAssertEqual(frames.last?.pendingAllowOptionId, "yes")
            XCTAssertEqual(frames.last?.pendingDenyOptionId, "no")
            chat.apply(["type": "permission_resolved", "request_id": "perm/2"])
            chat.apply(["type": "plan_approval_request", "approval_id": "plan/3", "plan_markdown": "检查"])
            XCTAssertEqual(frames.last?.pendingRequestId, "plan/3")
            XCTAssertEqual(frames.filter { $0.state == CodegActivityState.waiting && $0.forceRefresh }.count, 3)
        }
    }

    func testInteractionExpansionIgnoresProgressCooldownAndDeduplicates() {
        let state = CodegActivityState.waiting
        XCTAssertTrue(ActivityPreview.shouldAlertInteraction(state: state, request: "a", current: nil))
        let old = CodegActivityAttributes.ContentState(turnId: "t", activityState: state, updatedAt: 1,
                                                      phaseLabel: "智能体询问", pendingRequestId: "a")
        XCTAssertFalse(ActivityPreview.shouldAlertInteraction(state: state, request: "a", current: old))
        XCTAssertTrue(ActivityPreview.shouldAlertInteraction(state: state, request: "b", current: old))
        XCTAssertFalse(ActivityPreview.shouldAlertInteraction(state: "running", request: "b", current: old))
    }

    #if targetEnvironment(simulator)
    @MainActor
    func testTwoLiveActivitiesKeepDistinctSessions() async throws {
        let server = UUID()
        let suite = server.uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let coordinator = ActivityCoordinator(emit: { _, _, _ in }, defaults: defaults)
        coordinator.isLiveActivityEnabled = true
        defer {
            coordinator.reset()
            defaults.removePersistentDomain(forName: suite)
        }
        var clock = Int64(Date().timeIntervalSince1970 * 1000)
        func send(
            _ id: Int,
            _ text: String,
            state: String = "running",
            turnId: String = "turn-1",
            phaseLabel: String = "",
            pendingRequestId: String? = nil,
            newTurn: Bool = false
        ) async {
            clock += 10
            var payload: [String: Any] = [
                "serverId": suite, "sessionId": String(id), "turnId": turnId, "state": state,
                "summaryText": text, "sessionTitle": "Session \(id)", "phaseLabel": phaseLabel,
                "forceRefresh": true, "newTurn": newTurn,
                "updatedAt": NSNumber(value: clock)
            ]
            if let pendingRequestId {
                payload["pendingRequestId"] = pendingRequestId
            }
            coordinator.handle("activity.update", id: UUID().uuidString, payload: payload)
            await coordinator.flushPendingUpdates()
        }
        func score(for id: String) throws -> Double {
            let cards = Activity<CodegActivityAttributes>.activities.filter { $0.attributes.serverId == suite }
            return try XCTUnwrap(cards.first { $0.attributes.sessionId == id }).content.relevanceScore
        }

        func waitUntil(_ predicate: () -> Bool) async throws {
            // CoreSimulator WidgetCenter can stall for several seconds on CI runners.
            for _ in 0..<150 {
                if predicate() { return }
                try await Task.sleep(for: .milliseconds(100))
            }
        }

        coordinator.selectActivity(serverId: server, sessionId: "101")
        await send(101, "first", phaseLabel: "正在思考")
        coordinator.retainChat(serverId: server, id: 101)
        coordinator.selectActivity(serverId: server, sessionId: "202")
        await send(202, "second", phaseLabel: "正在思考")
        await send(101, "updated", phaseLabel: "正在执行工具")
        try await waitUntil {
            let cards = Activity<CodegActivityAttributes>.activities.filter { $0.attributes.serverId == suite }
            return cards.first { $0.attributes.sessionId == "101" }?.content.state.summaryText == "updated"
                && cards.first { $0.attributes.sessionId == "202" }?.content.state.summaryText == "second"
        }

        let cards = Activity<CodegActivityAttributes>.activities.filter { $0.attributes.serverId == suite }
        XCTAssertEqual(Set(cards.map { $0.attributes.sessionId }), ["101", "202"])
        XCTAssertEqual(cards.first { $0.attributes.sessionId == "101" }?.content.state.summaryText, "updated")
        XCTAssertEqual(cards.first { $0.attributes.sessionId == "202" }?.content.state.summaryText, "second")
        // Newly created 202 ranks above older 101 even after 101 emits routine tool updates.
        XCTAssertGreaterThan(try score(for: "202"), try score(for: "101"))

        // When later-created 202 finishes with a reply, it stays pinned on top instead of dropping below 101.
        let before202Complete = try score(for: "202")
        await send(202, "202 已完成回复", state: "completed", phaseLabel: "回复已完成")
        try await waitUntil { ((try? score(for: "202")) ?? 0) > before202Complete }
        XCTAssertGreaterThan(try score(for: "202"), try score(for: "101"))

        // When 101 requests user interaction, 101 floats to the top above completed 202.
        await send(101, "需要确认命令权限", state: "waiting", phaseLabel: "等待权限审批", pendingRequestId: "perm-1")
        try await waitUntil { ((try? score(for: "101")) ?? 0) > ((try? score(for: "202")) ?? .infinity) }
        XCTAssertGreaterThan(try score(for: "101"), try score(for: "202"))

        // When 202 starts a follow-up turn and begins replying, 202 floats back to the top.
        await send(202, "新的回复内容", state: "running", turnId: "turn-2", phaseLabel: "正在回复", newTurn: true)
        try await waitUntil { ((try? score(for: "202")) ?? 0) > ((try? score(for: "101")) ?? .infinity) }
        XCTAssertGreaterThan(try score(for: "202"), try score(for: "101"))
        print("Concurrent activities & ranking verified: \(cards.count)")
    }
    #endif

    func testRelevanceRankerPromotesNewSessionsUserInteractionsAndNewReplies() {
        var ranker = ActivityRelevanceRanker()
        func makeState(
            turn: String = "t1",
            state: String = "running",
            phase: String = "正在思考",
            summary: String = "",
            requestId: String? = nil,
            steps: [IslandStep]? = nil
        ) -> CodegActivityAttributes.ContentState {
            var s = CodegActivityAttributes.ContentState(
                turnId: turn,
                activityState: state,
                updatedAt: 1,
                phaseLabel: phase,
                summaryText: summary,
                pendingRequestId: requestId
            )
            if let steps {
                s.detail = IslandDetail(steps: steps)
            }
            return s
        }

        // 1. Session A created first, Session B created second -> B ranks above A.
        let a0 = ranker.score(for: "s|a", state: makeState(steps: [IslandStep(id: 0, label: "思考", text: "分析")]))
        let b0 = ranker.score(for: "s|b", state: makeState(steps: [IslandStep(id: 0, label: "思考", text: "准备")]))
        XCTAssertGreaterThan(b0, a0)

        // 2. Routine tool/thinking steps on A do not steal top from newer B.
        let aTool = ranker.score(for: "s|a", state: makeState(phase: "正在执行工具", steps: [
            IslandStep(id: 0, label: "思考", text: "分析"),
            IslandStep(id: 1, label: "读取", text: "App.swift")
        ]))
        XCTAssertEqual(aTool, a0)
        XCTAssertGreaterThan(b0, aTool)

        // 3. B completes with a reply -> B promotes and stays above still-running A (never buried underneath A).
        let bDone = ranker.score(for: "s|b", state: makeState(state: "completed", phase: "回复已完成", summary: "B 的最终回答"))
        XCTAssertGreaterThan(bDone, b0)
        XCTAssertGreaterThan(bDone, aTool)

        // 4. A enters waiting for user interaction -> A floats to top above completed B.
        let aWait = ranker.score(for: "s|a", state: makeState(state: "waiting", phase: "智能体询问", requestId: "q-1"))
        XCTAssertGreaterThan(aWait, bDone)
        // Duplicate delivery of the same pending request keeps score stable.
        XCTAssertEqual(ranker.score(for: "s|a", state: makeState(state: "waiting", phase: "智能体询问", requestId: "q-1")), aWait)

        // 5. User answers A (waiting -> running tools), then B starts a new turn -> B floats to top.
        let aResumed = ranker.score(for: "s|a", state: makeState(phase: "正在思考", steps: [IslandStep(id: 2, label: "思考", text: "继续")]))
        XCTAssertEqual(aResumed, aWait)
        let bTurn2 = ranker.score(for: "s|b", state: makeState(turn: "t2", phase: "正在思考"), newTurn: true)
        XCTAssertGreaterThan(bTurn2, aResumed)

        // 6. A begins streaming a new reply -> A floats to top once (no thrash on subsequent delta chunks),
        //    and promotes again if two-phase completion delivers empty summary first and final text second.
        let aReply1 = ranker.score(for: "s|a", state: makeState(phase: "正在回复", summary: "片段1", steps: [
            IslandStep(id: 3, label: "回复", text: "片段1")
        ]))
        XCTAssertGreaterThan(aReply1, bTurn2)
        let aReply2 = ranker.score(for: "s|a", state: makeState(phase: "正在回复", summary: "片段1片段2", steps: [
            IslandStep(id: 3, label: "回复", text: "片段1片段2")
        ]))
        XCTAssertEqual(aReply2, aReply1)

        let bReply = ranker.score(for: "s|b", state: makeState(turn: "t2", phase: "正在回复", summary: "B 回复", steps: [
            IslandStep(id: 0, label: "回复", text: "B 回复")
        ]))
        XCTAssertGreaterThan(bReply, aReply2)

        let aDoneEmpty = ranker.score(for: "s|a", state: makeState(state: "completed", phase: "回复已完成", summary: ""))
        XCTAssertGreaterThan(aDoneEmpty, bReply)
        let bWait = ranker.score(for: "s|b", state: makeState(turn: "t2", state: "waiting", phase: "等待权限审批", requestId: "p-2"))
        XCTAssertGreaterThan(bWait, aDoneEmpty)
        let aDoneFinal = ranker.score(for: "s|a", state: makeState(state: "completed", phase: "回复已完成", summary: "A 的最终回答"))
        XCTAssertGreaterThan(aDoneFinal, bWait)
    }

    func testConcurrentLockScreenActivitiesSurviveSelectionAndReleaseIndependently() {
        var focus = ActivityFocus()
        XCTAssertTrue(focus.select("server|1"))
        focus.retain("server|1")
        XCTAssertTrue(focus.select("server|2"))
        XCTAssertTrue(focus.accepts("server|1"))
        XCTAssertTrue(focus.accepts("server|2"))
        XCTAssertFalse(focus.accepts("other|1"))
        focus.retain("server|2")
        XCTAssertTrue(focus.select(nil))
        focus.release("server|1")
        XCTAssertFalse(focus.accepts("server|1"))
        XCTAssertTrue(focus.accepts("server|2"))
        XCTAssertTrue(focus.select("server|2"))
        focus.release("server|2")
        XCTAssertTrue(focus.accepts("server|2"))
    }

    func testCompletedAnswerNeverFallsBackToReasoning() {
        let thought = LiveBlock(id: "t", kind: .thinking("private"))
        let answer = LiveBlock(id: "a", kind: .text("这是最终回复。\n第二行"))
        XCTAssertEqual(ActivityPreview.finalReply([thought, answer, thought]), "这是最终回复。 第二行")
        XCTAssertTrue(ActivityPreview.finalReply([thought]).isEmpty)
        XCTAssertTrue(ActivityPreview.finalReply([]).isEmpty)
    }

    func testHistoryOnlyUsesAnswerAfterLastTool() {
        let work: [ContentBlock] = [.text("稍等，我先读取文件"), .toolResult(id: "t", outputPreview: "输出", isError: false)]
        XCTAssertEqual(ActivityPreview.persistedReply(work + [.thinking("思考")]), "")
        XCTAssertEqual(ActivityPreview.persistedReply(work + [.text("结果"), .thinking("思考")]), "结果")
        let tool = LiveBlock(id: "tool", kind: .toolCall(ToolCallInfo(id: "1", title: "Read", rawInput: #"{"file_path":"App.swift"}"#)))
        XCTAssertEqual(ActivityPreview.detail(for: [tool])?.phase, "读取")
        XCTAssertTrue(ActivityPreview.finalReply([.init(id: "a", kind: .text("处理中")), tool]).isEmpty)
    }

    func testProgressKeepsRecentLinesWithinBudget() {
        XCTAssertEqual(ActivityPreview.latestLine("旧内容\n读取配置\n\n正在核对", limit: 40), "旧内容 读取配置 正在核对")
        XCTAssertEqual(ActivityPreview.latestLine("旧内容\n正在核对", limit: 2), "核对")
    }

    func testActivitySwitchOwnsBackgroundDeliveryEvenWhenLocked() {
        for state in ["waiting", "completed", "failed", "cancelled"] {
            for locked in [false, true] {
                for delivered in [false, true] {
                    XCTAssertEqual(ActivityNotificationRouter.route(state: state, isAppForeground: false,
                        isDeviceLocked: locked, liveActivityEnabled: true, deliveredViaLiveActivity: delivered), .none)
                }
            }
        }
    }

    func testOnlyPendingPermissionAndChoicesAreInteractive() throws {
        var state = CodegActivityAttributes.ContentState(turnId: "t", activityState: "waiting", updatedAt: 1,
            phaseLabel: "等待权限审批", pendingRequestId: "req", pendingAllowOptionId: "allow", pendingDenyOptionId: "deny",
            connectionId: "c")
        state.detail = IslandDetail(allowAlways: "always")
        XCTAssertEqual(state.actions, [.permission("拒绝", "deny"), .permission("一直允许", "always"), .permission("允许这一次", "allow")])
        state.phaseLabel = "智能体询问"
        state.detail = IslandDetail(choices: ["甲", "乙", "丙", "丁"])
        XCTAssertEqual(state.actions, [.choice("甲", 0), .choice("乙", 1), .choice("丙", 2), .choice("丁", 3)])
        state.detail?.openInApp = true
        XCTAssertTrue(state.actions.isEmpty)
        state.detail?.openInApp = false
        for phase in ["running", "completed", "failed", "cancelled"] {
            state.activityState = phase
            XCTAssertTrue(state.actions.isEmpty)
        }
        state.activityState = "completed"
        state.summaryText = "最终回答"
        XCTAssertEqual(state.displayText, "最终回答")
        let attrs = CodegActivityAttributes(sessionId: "123", serverId: UUID().uuidString)
        let target = try XCTUnwrap(CodegActivityLink.parse(try XCTUnwrap(attrs.destination(for: state))))
        XCTAssertEqual(target.sessionId, attrs.sessionId)
        XCTAssertEqual(target.serverId, attrs.serverId)
        XCTAssertNil(target.action)
    }

    func testTimelineRollsByStepAndNeverLeaksShellInput() throws {
        var blocks = (0..<8).map { LiveBlock(id: String($0), kind: .thinking("第\($0)步")) }
        let before = ActivityPreview.steps(in: blocks)
        XCTAssertEqual(before.count, 6)
        blocks.append(.init(id: "t", kind: .toolCall(ToolCallInfo(id: "t", title: "Bash",
            rawInput: #"{"command":"PRIVATE_SHELL_DATA","description":"核对安装包"}"#))))
        let after = ActivityPreview.steps(in: blocks)
        XCTAssertEqual(Array(before.dropFirst()), Array(after.dropLast()))
        XCTAssertEqual(after.last?.text, "核对安装包")
        XCTAssertEqual(after.last?.label, "命令")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(after), as: UTF8.self).contains("PRIVATE_SHELL_DATA"))
        blocks.append(.init(id: "r", kind: .text("开始")))
        let original = ActivityPreview.steps(in: blocks)
        blocks[blocks.count - 1].kind = .text(String(repeating: "输出", count: 5000) + "最新")
        let changed = ActivityPreview.steps(in: blocks)
        XCTAssertEqual(original.map(\.id), changed.map(\.id))
        XCTAssertTrue(changed.last?.text.hasSuffix("最新") == true)
        XCTAssertLessThan(try JSONEncoder().encode(changed).count, 1800)
    }

    func testLabTimelineAndCompactHeight() {
        let script = IslandScript.demo
        let index = script.steps.count - 2
        let frame = script.frame(index, start: Date(), revision: 1)
        XCTAssertEqual(frame.detail?.steps?.last?.text, script.steps[index].text)
        XCTAssertNil(script.frame(index + 1, start: Date(), revision: 1).detail?.steps)
        XCTAssertEqual(IslandStep.capacity(height: 114, fontSize: 13), 6)
        XCTAssertEqual(IslandStep.capacity(height: 80, fontSize: 13), 4)
        XCTAssertGreaterThan(IslandStep.opacity(age: 0), IslandStep.opacity(age: 4))
    }
}
