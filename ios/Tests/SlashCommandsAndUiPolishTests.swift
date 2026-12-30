import SwiftUI
import UIKit
import XCTest
@testable import Codeg

final class SlashCommandsAndUiPolishTests: XCTestCase {

    // MARK: - Slash & Skill Rich Token Parsing, Codec, Cursor Mapping, and Copy

    func testParsesKnownSlashAndDollarInvocationsAlongsideMentionsWithoutSwallowingUnknowns() {
        let known: Set<String> = ["/ego-browser", "/compact", "$deploy"]
        let agentMd = "[@Google Antigravity](codeg://agent/antigravity)"
        let raw = "/ego-browser 检查 \(agentMd) 再执行 $deploy，跳过 /unknown-cmd 与 /tmp/foo.txt"

        let segments = MentionParser.parse(raw, knownInvocations: known)
        XCTAssertEqual(segments.map(\.rawText).joined(), raw)

        let mentions = segments.compactMap { seg -> MentionToken? in
            if case .mention(let token) = seg { return token }
            return nil
        }
        XCTAssertEqual(mentions.count, 3)

        XCTAssertEqual(mentions[0].kind, .invocation(prefix: "/", slug: "ego-browser"))
        XCTAssertEqual(mentions[0].displayLabel, "ego-browser")
        XCTAssertEqual(mentions[0].rawMarkdown, "/ego-browser")

        XCTAssertEqual(mentions[1].kind, .agent(agentType: "antigravity"))
        XCTAssertEqual(mentions[1].displayLabel, "Google Antigravity")

        XCTAssertEqual(mentions[2].kind, .invocation(prefix: "$", slug: "deploy"))
        XCTAssertEqual(mentions[2].displayLabel, "deploy")
        XCTAssertEqual(mentions[2].rawMarkdown, "$deploy")
    }

    func testEditorRequiresTrailingBoundaryBeforeTokenizingSlashSoTypingStaysEditable() {
        let known: Set<String> = ["/goal", "/ego-browser"]

        let stillTyping = MentionParser.parse(
            "/goal",
            knownInvocations: known,
            requireTrailingBoundaryForInvocations: true
        )
        let typingInvocations = stillTyping.filter {
            if case .mention = $0 { return true }
            return false
        }
        XCTAssertTrue(typingInvocations.isEmpty, "Active trailing /goal without space should remain editable text")

        let committed = MentionParser.parse(
            "/goal ",
            knownInvocations: known,
            requireTrailingBoundaryForInvocations: true
        )
        let committedInvocations = committed.compactMap { seg -> MentionToken? in
            if case .mention(let token) = seg { return token }
            return nil
        }
        XCTAssertEqual(committedInvocations.count, 1)
        XCTAssertEqual(committedInvocations[0].rawMarkdown, "/goal")

        // In sent message bubbles (requireTrailingBoundaryForInvocations = false), bare /goal styles immediately.
        let inBubble = MentionParser.parse(
            "/goal",
            knownInvocations: known,
            requireTrailingBoundaryForInvocations: false
        )
        XCTAssertEqual(inBubble.count, 1)
        if case .mention(let tok) = inBubble[0] {
            XCTAssertEqual(tok.kind, .invocation(prefix: "/", slug: "goal"))
        } else {
            XCTFail("Expected styled invocation token in bubble mode")
        }
    }

    func testInvocationAttributedCodecPreservesRawTextCursorOffsetsAndPartialCopy() {
        let known: Set<String> = ["/ego-browser", "/compact"]
        let agentMd = "[@Grok](codeg://agent/grok)"
        let raw = "/ego-browser 请检查 \(agentMd) 并运行 /compact "

        let attr = MentionAttributedCodec.buildAttributedString(
            from: raw,
            font: UIFont.systemFont(ofSize: 15.5),
            textColor: .white,
            isDark: true,
            knownInvocations: known
        )

        XCTAssertEqual(MentionAttributedCodec.serialize(attr), raw)
        XCTAssertFalse(MentionAttributedCodec.hasUnconvertedMention(in: attr, knownInvocations: known))

        // Partial copy containing the first invocation chip + following text recovers raw "/ego-browser 请检查 "
        let selectedLength = 1 + " 请检查 ".utf16.count
        let slice = attr.attributedSubstring(from: NSRange(location: 0, length: selectedLength))
        XCTAssertEqual(MentionAttributedCodec.serialize(slice), "/ego-browser 请检查 ")

        // Cursor offset mapping round-trips across both slash chips and @ mentions
        let rawAfterSlash = ("/ego-browser" as NSString).length
        let dispAfterSlash = MentionAttributedCodec.displayOffset(
            forRawUTF16Offset: rawAfterSlash,
            in: raw,
            knownInvocations: known
        )
        XCTAssertEqual(dispAfterSlash, 1)
        XCTAssertEqual(
            MentionAttributedCodec.rawUTF16Offset(forDisplayOffset: dispAfterSlash, in: attr),
            rawAfterSlash
        )

        // Deleting the invocation attachment removes "/ego-browser" atomically
        let mutable = NSMutableAttributedString(attributedString: attr)
        mutable.deleteCharacters(in: NSRange(location: 0, length: 1))
        XCTAssertEqual(MentionAttributedCodec.serialize(mutable), " 请检查 \(agentMd) 并运行 /compact ")
    }

    func testActiveSlashDetectionAndReplacementSupportsSlashAndDollarAfterMentions() {
        let prefix = "[@Grok](codeg://agent/grok) "
        let raw = "\(prefix)/ego"
        let cursor = (raw as NSString).length

        let match = MentionParser.activeSlash(in: raw, cursorUTF16: cursor, allowDollarTrigger: false)
        XCTAssertNotNil(match)
        XCTAssertEqual(match?.trigger, "/")
        XCTAssertEqual(match?.query, "ego")

        let replaced = MentionParser.replacingActiveSlash(
            in: raw,
            cursorUTF16: cursor,
            allowDollarTrigger: false,
            with: "/ego-browser "
        )
        XCTAssertEqual(replaced.text, "\(prefix)/ego-browser ")
        XCTAssertEqual(replaced.cursorUTF16, (replaced.text as NSString).length)

        // Codex $skill trigger detection
        let codexRaw = "先跑 $dep"
        let dollarMatch = MentionParser.activeSlash(
            in: codexRaw,
            cursorUTF16: (codexRaw as NSString).length,
            allowDollarTrigger: true
        )
        XCTAssertEqual(dollarMatch?.trigger, "$")
        XCTAssertEqual(dollarMatch?.query, "dep")

        // File paths like /tmp/foo must not trigger slash menu
        let pathRaw = "检查 /tmp/foo"
        XCTAssertNil(
            MentionParser.activeSlash(
                in: pathRaw,
                cursorUTF16: (pathRaw as NSString).length,
                allowDollarTrigger: false
            )
        )
    }

    // MARK: - Built-in Command Catalog & Parameter Form Interception / Validation

    func testInterceptBeforeSendOpensFormForBareParameterizedBuiltinsOnly() {
        let grokSkill = AvailableCommandInfo(
            name: "ego-browser",
            description: "Local browser skill",
            inputHint: nil,
            skill: true,
            skillPath: "/skills/ego-browser"
        )

        // Bare parameterized built-in opens form
        if case .openForm(let spec, _) = SlashCommandCatalog.interceptBeforeSend(
            rawText: "/goal",
            agentType: "grok",
            availableCommands: [grokSkill]
        ) {
            XCTAssertEqual(spec.agentType, "grok")
            XCTAssertEqual(spec.commandName, "goal")
            XCTAssertTrue(spec.usesGrokGoalApi)
        } else {
            XCTFail("Expected bare /goal on Grok to open parameter form")
        }

        if case .openForm(let spec, _) = SlashCommandCatalog.interceptBeforeSend(
            rawText: "/feedback",
            agentType: "grok"
        ) {
            XCTAssertEqual(spec.commandName, "feedback")
        } else {
            XCTFail("Expected bare /feedback on Grok to open parameter form")
        }

        if case .openForm(let spec, _) = SlashCommandCatalog.interceptBeforeSend(
            rawText: "/loop",
            agentType: "grok"
        ) {
            XCTAssertEqual(spec.commandName, "loop")
        } else {
            XCTFail("Expected bare /loop on Grok to open parameter form")
        }

        if case .openForm(let spec, _) = SlashCommandCatalog.interceptBeforeSend(
            rawText: "/review-branch",
            agentType: "codex"
        ) {
            XCTAssertEqual(spec.commandName, "review-branch")
        } else {
            XCTFail("Expected bare /review-branch on Codex to open parameter form")
        }

        if case .openForm(let spec, _) = SlashCommandCatalog.interceptBeforeSend(
            rawText: "/schedule",
            agentType: "antigravity"
        ) {
            XCTAssertEqual(spec.commandName, "schedule")
        } else {
            XCTFail("Expected bare /schedule on Antigravity to open parameter form")
        }

        // Direct args MUST pass through verbatim
        XCTAssertEqual(
            SlashCommandCatalog.interceptBeforeSend(rawText: "/goal status", agentType: "grok"),
            .sendAsIs
        )
        XCTAssertEqual(
            SlashCommandCatalog.interceptBeforeSend(rawText: "/goal Fix tests --budget 200000", agentType: "grok"),
            .sendAsIs
        )

        // Instant zero-arg built-ins, user skills, and unknown commands MUST NOT be intercepted
        XCTAssertEqual(
            SlashCommandCatalog.interceptBeforeSend(rawText: "/context", agentType: "grok"),
            .sendAsIs
        )
        XCTAssertEqual(
            SlashCommandCatalog.interceptBeforeSend(rawText: "/session-info", agentType: "grok"),
            .sendAsIs
        )
        XCTAssertEqual(
            SlashCommandCatalog.interceptBeforeSend(
                rawText: "/ego-browser",
                agentType: "grok",
                availableCommands: [grokSkill]
            ),
            .sendAsIs
        )
        XCTAssertEqual(
            SlashCommandCatalog.interceptBeforeSend(rawText: "/nonexistent-command", agentType: "grok"),
            .sendAsIs
        )
    }

    func testGrokGoalFormValidationRejectsInvalidInputsAndBuildsStructuredPayload() throws {
        let spec = try XCTUnwrap(SlashCommandCatalog.formSpec(forCommand: "goal", agentType: "grok", isSkill: false))

        // Valid objective + budget
        let ok = SlashCommandCatalog.buildSubmission(
            spec: spec,
            values: ["objective": "修复所有单测并验证通过", "budget": "250000"]
        )
        XCTAssertEqual(ok, .valid(.grokGoal(actionKind: "set", objective: "修复所有单测并验证通过", tokenBudget: 250_000)))

        // Empty objective rejected
        if case .invalid = SlashCommandCatalog.buildSubmission(spec: spec, values: ["objective": "  "]) {
            // expected
        } else {
            XCTFail("Empty objective should be invalid")
        }

        // Multiline objective rejected
        if case .invalid = SlashCommandCatalog.buildSubmission(spec: spec, values: ["objective": "line1\nline2"]) {
            // expected
        } else {
            XCTFail("Multiline Grok goal objective should be invalid")
        }

        // Reserved subcommand word as objective rejected
        if case .invalid = SlashCommandCatalog.buildSubmission(spec: spec, values: ["objective": "status"]) {
            // expected
        } else {
            XCTFail("Reserved subcommand word should be rejected in objective field")
        }

        // Inline --budget flag rejected
        if case .invalid = SlashCommandCatalog.buildSubmission(spec: spec, values: ["objective": "Fix --budget 100"]) {
            // expected
        } else {
            XCTFail("Inline --budget in objective should be rejected")
        }

        // Non-positive budget rejected
        if case .invalid = SlashCommandCatalog.buildSubmission(spec: spec, values: ["objective": "Fix", "budget": "0"]) {
            // expected
        } else {
            XCTFail("Zero token budget should be rejected")
        }
    }

    // MARK: - Composer Scrollbar Metrics (Long Text & Suggestion-Compressed Height)

    @MainActor
    func testComposerKeepsScrollOffsetWhenLayingOutLongRichText() {
        let raw = "/ego-browser " + String(repeating: "请检查这段文字并保留滚动位置。\n", count: 36)
        let editor = PasteableTextView(
            text: .constant(raw), isFocused: .constant(false), measuredHeight: .constant(100),
            maxHeight: 100, placeholder: "", textColor: .label, placeholderColor: .placeholderText,
            tintColor: .systemBlue, knownInvocations: ["/ego-browser"], onPastePayloads: { _ in }
        )
        let coordinator = editor.makeCoordinator()
        let view = CodegComposerTextView(frame: CGRect(x: 0, y: 0, width: 270, height: 100), textContainer: nil)
        view.delegate = coordinator
        view.onBoundsChanged = { [weak view] in
            if let view { coordinator.handleBoundsLayoutChange(view) }
        }
        view.attributedText = MentionAttributedCodec.buildAttributedString(
            from: raw,
            font: UIFont.systemFont(ofSize: 15.5), textColor: .label, isDark: false,
            knownInvocations: ["/ego-browser"]
        )
        view.layoutIfNeeded()
        // The representable synchronizes the scroll range after assigning attributed text.
        coordinator.recalcHeight(view)
        XCTAssertTrue(view.panGestureRecognizer.isEnabled)
        XCTAssertGreaterThan(view.contentSize.height, view.bounds.height + 120)
        view.setContentOffset(CGPoint(x: 0, y: 120), animated: false)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        XCTAssertEqual(view.contentOffset.y, 120, accuracy: 1)
        view.restoreClampedContentOffset(.zero)
        XCTAssertEqual(view.contentOffset.y, 0, accuracy: 1)
    }

    func testComposerScrollMetricsTracksOverflowAndThumbPosition() {
        let short = ComposerScrollMetrics(contentHeight: 40, visibleHeight: 40, contentOffsetY: 0)
        XCTAssertFalse(short.isOverflowing)
        XCTAssertNil(short.thumbMetrics(trackHeight: 40))

        // Overflowing composer (e.g., compressed to 88pt while @ or / panel is open)
        let top = ComposerScrollMetrics(contentHeight: 264, visibleHeight: 88, contentOffsetY: 0)
        XCTAssertTrue(top.isOverflowing)
        let topThumb = top.thumbMetrics(trackHeight: 80)
        XCTAssertNotNil(topThumb)
        XCTAssertEqual(topThumb?.offsetY ?? -1, 0, accuracy: 0.01)

        let bottom = ComposerScrollMetrics(contentHeight: 264, visibleHeight: 88, contentOffsetY: 176)
        let bottomThumb = bottom.thumbMetrics(trackHeight: 80)
        XCTAssertNotNil(bottomThumb)
        XCTAssertGreaterThan(bottomThumb?.offsetY ?? 0, 0)
        if let bt = bottomThumb {
            XCTAssertEqual(bt.offsetY + bt.height, 80, accuracy: 0.5)
        }
    }

    // MARK: - User Bubble Height-Based Collapse Layout

    func testUserBubbleCollapseLayoutUsesRenderedHeightNotCharacterCount() {
        let shortBubble = UserBubbleCollapseLayout(fullContentHeight: 120)
        XCTAssertFalse(shortBubble.shouldCollapse)
        XCTAssertEqual(shortBubble.visibleContentHeight(expanded: false), 120)

        // Multiline Chinese message with < 420 chars still overflows 176pt height
        let tallBubble = UserBubbleCollapseLayout(fullContentHeight: 310)
        XCTAssertTrue(tallBubble.shouldCollapse)
        XCTAssertEqual(
            tallBubble.visibleContentHeight(expanded: false),
            UserBubbleCollapseLayout.defaultCollapsedMaxHeight
        )
        XCTAssertEqual(tallBubble.visibleContentHeight(expanded: true), 310)
    }

    func testSubagentCardsGroupReceiptAndSortByActivity() throws {
        let old = SubagentItem(id: "conv-292", source: .childConversation(conversationId: 292),
            title: "Old", agentName: "Antigravity", prompt: nil, status: "completed", thinkingText: "",
            outputText: "", toolCalls: [], childConversationId: 292, activityDate: Date(timeIntervalSince1970: 10))
        let child = SubagentItem(id: "conv-333", source: .childConversation(conversationId: 333),
            title: "ETA", agentName: "Antigravity", prompt: nil, status: "in_progress", thinkingText: "",
            outputText: "", toolCalls: [], childConversationId: 333, parentToolUseId: "call-1", activityDate: Date(timeIntervalSince1970: 20))
        let content = #"Delegation successful."# + "\n" + #"{"child_conversation_id":333,"status":"running"}"#
        let raw = String(decoding: try JSONSerialization.data(withJSONObject: ["content": content, "kind": "text"]), as: UTF8.self)
        var launch = SubagentItem(id: "tool-call-1", source: .inlineTool(toolCallId: "call-1"),
            title: "Delegate", agentName: "Antigravity", prompt: "task", status: "completed", thinkingText: "",
            outputText: raw, toolCalls: [], childConversationId: nil)
        let pending = try XCTUnwrap(SubagentItem.resolved([launch]).first)
        XCTAssertEqual(pending.childConversationId, 333)
        XCTAssertTrue(pending.isRunning)
        XCTAssertTrue(pending.outputText.isEmpty)
        let cards = SubagentItem.newestFirst(SubagentItem.resolved([child, launch, old]))
        XCTAssertEqual(cards.map(\.id), ["conv-333", "conv-292"])
        XCTAssertEqual(cards.map(\.statusLabel), ["正在进行", "已完成"])
        XCTAssertEqual(cards.first?.prompt, "task")
        launch.outputText = ""
        XCTAssertEqual(SubagentItem.resolved([launch, child]), [cards[0]])
        XCTAssertEqual(SubagentItem.normalizedStatus("pending_review"), "pending_review")
    }

    // MARK: - Unidirectional Right-Peeking Photo Stack Geometry

    func testPhotoStackCardMetricsFansUnidirectionallyToTheRightWithoutClipping() {
        let c0 = PhotoStackCardMetrics.metrics(for: 0)
        let c1 = PhotoStackCardMetrics.metrics(for: 1)
        let c2 = PhotoStackCardMetrics.metrics(for: 2)

        // Cover card stays upright at origin
        XCTAssertEqual(c0.angleDegrees, 0)
        XCTAssertEqual(c0.xOffset, 0)
        XCTAssertEqual(c0.scale, 1.0)

        // Rear cards fan strictly rightward and rotate strictly clockwise (never alternating left/right)
        XCTAssertGreaterThan(c1.xOffset, c0.xOffset)
        XCTAssertGreaterThan(c2.xOffset, c1.xOffset)
        XCTAssertGreaterThan(c1.angleDegrees, 0)
        XCTAssertGreaterThan(c2.angleDegrees, c1.angleDegrees)

        // Container width reserves enough horizontal headroom so rear cards are never clipped
        let size3 = PhotoStackCardMetrics.containerSize(visibleCount: 3)
        XCTAssertGreaterThan(size3.width, PhotoStackCardMetrics.cardWidth + c2.xOffset)
        XCTAssertGreaterThan(size3.height, PhotoStackCardMetrics.cardHeight)
    }
}
