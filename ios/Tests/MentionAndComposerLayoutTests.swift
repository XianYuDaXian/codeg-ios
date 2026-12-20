import XCTest
@testable import Codeg

final class MentionAndComposerLayoutTests: XCTestCase {
    // MARK: - Item 1: @ Assistants Roster Resolution & Routing URI

    func testRosterEntryDecodesPersonaUnwrittenAndFlags() throws {
        let json = """
        [
          {
            "id": 1,
            "kind": "primary",
            "uid": "10815e0e104844c79aac547f6cd5a15e",
            "name": "",
            "avatar": { "kind": "face", "color": "blue", "shape": "terminal" },
            "hidden": false,
            "has_brain": true,
            "work_agent_type": "grok",
            "created_at": "2026-12-01T00:00:00Z",
            "roster": { "sort_order": 10, "hidden": false, "muted": false, "unread_mark": false, "notify": true },
            "live": { "bot_id": 1, "work": "idle", "unread": 0, "connected": true },
            "persona": "# 人设\\n你是主人的个人助手",
            "persona_unwritten": false
          },
          {
            "id": 2,
            "kind": "worker",
            "uid": "worker-uid-2",
            "name": "审查员 [QA]",
            "avatar": { "kind": "emoji", "emoji": "🔎" },
            "hidden": false,
            "has_brain": false,
            "work_agent_type": "codex",
            "created_at": "2026-12-02T00:00:00Z",
            "roster": { "sort_order": 1, "hidden": false, "muted": false, "unread_mark": false, "notify": true },
            "live": { "bot_id": 2, "work": "idle", "unread": 0, "connected": false },
            "persona": "默认模板文案不应显示",
            "persona_unwritten": true
          }
        ]
        """
        let entries = try CodegJSON.plainDecoder.decode([PersonalAgentRosterEntry].self, from: Data(json.utf8))
        XCTAssertEqual(entries.count, 2)
        XCTAssertFalse(entries[0].personaUnwritten)
        XCTAssertTrue(entries[1].personaUnwritten)
        XCTAssertEqual(entries[0].uid, "10815e0e104844c79aac547f6cd5a15e")
        XCTAssertEqual(entries[1].workAgentType, "codex")
    }

    func testAssistantResolverFiltersSortsAndBuildsCodegBotURI() {
        let agents: [AcpAgentInfo] = [
            AcpAgentInfo(agentType: "grok", name: "Grok", enabled: true),
            AcpAgentInfo(agentType: "codex", name: "Codex", enabled: true),
            AcpAgentInfo(agentType: "disabled_agent", name: "Disabled", enabled: false),
        ]
        let roster: [PersonalAgentRosterEntry] = [
            // Worker with lower sort_order than primary -> should still sort AFTER primary
            PersonalAgentRosterEntry(
                id: 3, kind: "worker", uid: "u-worker-3", name: "代码审查 [A_B]",
                workAgentType: "codex",
                roster: PARosterFlags(sortOrder: 1, hidden: false),
                live: PABotLive(botId: 3),
                persona: "## 专注代码审查", personaUnwritten: false
            ),
            // Primary with higher sort_order and empty name -> should sort FIRST with fallback label "个人助手"
            PersonalAgentRosterEntry(
                id: 5, kind: "primary", uid: "u-primary-5", name: "   ",
                workAgentType: "grok",
                roster: PARosterFlags(sortOrder: 99, hidden: false),
                live: PABotLive(botId: 5),
                persona: "默认模板", personaUnwritten: true
            ),
            // Worker with unnamed label -> fallback "#1"
            PersonalAgentRosterEntry(
                id: 1, kind: "worker", uid: "u-worker-1", name: "",
                workAgentType: "grok",
                roster: PARosterFlags(sortOrder: 2, hidden: false),
                live: PABotLive(botId: 1),
                persona: "", personaUnwritten: false
            ),
            // Hidden in roster -> excluded
            PersonalAgentRosterEntry(
                id: 6, kind: "worker", uid: "u-hidden", name: "隐藏助手",
                workAgentType: "grok",
                roster: PARosterFlags(sortOrder: 0, hidden: true),
                live: PABotLive(botId: 6)
            ),
            // Disabled work_agent_type -> excluded
            PersonalAgentRosterEntry(
                id: 7, kind: "worker", uid: "u-disabled-agent", name: "停用智能体助手",
                workAgentType: "disabled_agent",
                roster: PARosterFlags(sortOrder: 0, hidden: false),
                live: PABotLive(botId: 7)
            ),
            // Missing uid -> excluded
            PersonalAgentRosterEntry(
                id: 8, kind: "worker", uid: nil, name: "无UID",
                workAgentType: "grok",
                roster: PARosterFlags(sortOrder: 0, hidden: false),
                live: PABotLive(botId: 8)
            ),
            // Self-excluded uid -> excluded when passed
            PersonalAgentRosterEntry(
                id: 9, kind: "worker", uid: "u-self", name: "当前助手",
                workAgentType: "grok",
                roster: PARosterFlags(sortOrder: 0, hidden: false),
                live: PABotLive(botId: 9)
            ),
        ]

        let resolved = MentionAssistantResolver.resolve(
            roster: roster,
            agents: agents,
            query: "",
            excludeAssistantUid: "u-self",
            agentDisplayName: { slug in agents.first(where: { $0.agentType == slug })?.name ?? slug }
        )

        XCTAssertEqual(resolved.map(\.uid), ["u-primary-5", "u-worker-3", "u-worker-1"])
        XCTAssertEqual(resolved[0].label, "个人助手")
        XCTAssertEqual(resolved[0].subtitle, "Grok") // persona_unwritten falls back to agent label
        XCTAssertEqual(resolved[0].uri, "codeg://bot/u-primary-5")
        XCTAssertEqual(resolved[0].markdownInsertion, "[@个人助手](codeg://bot/u-primary-5) ")

        XCTAssertEqual(resolved[1].label, "代码审查 [A_B]")
        XCTAssertEqual(resolved[1].subtitle, "专注代码审查") // stripped leading "## "
        XCTAssertEqual(resolved[1].uri, "codeg://bot/u-worker-3")
        // Escaped label round-trips cleanly through MentionParser
        let parsed = MentionParser.parse(resolved[1].markdownInsertion)
        guard case .mention(let token) = parsed.first else {
            return XCTFail("Expected escaped bot mention to parse cleanly: \(resolved[1].markdownInsertion)")
        }
        XCTAssertEqual(token.kind, .bot(uid: "u-worker-3"))
        XCTAssertEqual(token.displayLabel, "代码审查 [A_B]")

        XCTAssertEqual(resolved[2].label, "#1")
        XCTAssertEqual(resolved[2].subtitle, "Grok")

        // Search by agent slug finds matching workers
        let byAgent = MentionAssistantResolver.resolve(
            roster: roster,
            agents: agents,
            query: "codex",
            excludeAssistantUid: "u-self",
            agentDisplayName: { slug in agents.first(where: { $0.agentType == slug })?.name ?? slug }
        )
        XCTAssertEqual(byAgent.map(\.uid), ["u-worker-3"])
    }

    // MARK: - Item 3: Dynamic Layout Budget Under Keyboard + Long Text + Attachments

    func testSuggestionLayoutProtectsListHeightUnderKeyboardAndAttachments() {
        // Inactive suggestion preserves full composer budget
        let inactive = ComposerSuggestionLayout.compute(
            viewportHeight: 360,
            suggestionActive: false,
            hasAttachments: true,
            hasQuote: false,
            hasBackgroundTasks: false
        )
        XCTAssertEqual(inactive.maxInputHeight, ComposerSuggestionLayout.defaultMaxInputHeight)
        XCTAssertFalse(inactive.compactAttachments)

        // Typical iPhone with keyboard up (~360pt viewport), 3 image attachments, and long multi-line text
        let tight = ComposerSuggestionLayout.compute(
            viewportHeight: 360,
            suggestionActive: true,
            hasAttachments: true,
            hasQuote: false,
            hasBackgroundTasks: false
        )
        XCTAssertTrue(tight.compactAttachments)
        XCTAssertTrue(tight.hideSecondaryRows)
        XCTAssertFalse(tight.hideAttachments)
        XCTAssertGreaterThanOrEqual(tight.panelListMinHeight, 100)
        XCTAssertGreaterThanOrEqual(tight.panelListMaxHeight, tight.panelListMinHeight)
        XCTAssertGreaterThanOrEqual(tight.maxInputHeight, ComposerSuggestionLayout.minInputHeight)
        XCTAssertLessThan(tight.maxInputHeight, ComposerSuggestionLayout.defaultMaxInputHeight)

        // Very compact screen (iPhone SE with keyboard + attachments + quote)
        let se = ComposerSuggestionLayout.compute(
            viewportHeight: 290,
            suggestionActive: true,
            hasAttachments: true,
            hasQuote: true,
            hasBackgroundTasks: false
        )
        XCTAssertTrue(se.compactAttachments)
        XCTAssertTrue(se.hideSecondaryRows)
        XCTAssertTrue(se.hideAttachments)
        XCTAssertLessThanOrEqual(se.maxInputHeight + se.panelListMaxHeight + 98 + 42 + 10, 290)
        XCTAssertGreaterThanOrEqual(se.panelListMinHeight, 84)
        XCTAssertGreaterThanOrEqual(se.maxInputHeight, ComposerSuggestionLayout.minInputHeight)

        // Tall screen / keyboard down keeps full attachments & input height
        let tall = ComposerSuggestionLayout.compute(
            viewportHeight: 760,
            suggestionActive: true,
            hasAttachments: true,
            hasQuote: false,
            hasBackgroundTasks: false
        )
        XCTAssertFalse(tall.compactAttachments)
        XCTAssertFalse(tall.hideSecondaryRows)
        XCTAssertEqual(tall.maxInputHeight, ComposerSuggestionLayout.defaultMaxInputHeight)
        XCTAssertEqual(tall.panelListMaxHeight, 220)
    }
}
