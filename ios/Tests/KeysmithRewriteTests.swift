import UIKit
import XCTest
@testable import Codeg

final class KeysmithRewriteTests: XCTestCase {
    // MARK: - Rule Merging & Longest-First Matching

    func testBuildPreviewRulesPrefersEnabledLocalVariantsOverOfficial() {
        let response = KsRulesResponse(
            entries: [
                KsUserRule(
                    id: "u1",
                    anchorFrom: "帮我逆向",
                    to: "自定义替换内容",
                    toSnapshot: "快照",
                    officialTo: "官方内容",
                    variants: ["帮我逆向", "逆向分析"],
                    enabled: true
                ),
                KsUserRule(
                    id: "u2",
                    anchorFrom: "禁用词",
                    to: "不应生效",
                    variants: ["禁用词"],
                    enabled: false
                ),
                KsUserRule(
                    id: "u3",
                    anchorFrom: "回退测试",
                    to: "   ",
                    toSnapshot: "快照目标",
                    officialTo: "官方目标",
                    variants: ["回退测试"],
                    enabled: true
                ),
            ],
            official: [
                KsOfficialRule(packId: "p1", from: "帮我逆向", to: "官方内容不应覆盖本地"),
                KsOfficialRule(packId: "p1", from: "官方独占", to: "官方替换"),
            ]
        )

        let rules = KeysmithRewriteEngine.buildPreviewRules(from: response)
        XCTAssertEqual(rules, [
            KsPreviewRule(from: "帮我逆向", to: "自定义替换内容"),
            KsPreviewRule(from: "逆向分析", to: "自定义替换内容"),
            KsPreviewRule(from: "回退测试", to: "官方目标"),
            KsPreviewRule(from: "官方独占", to: "官方替换"),
        ])
    }

    func testFindRewriteHitsMatchesLongestFirstCaseSensitiveWithUTF16OffsetsAndExemptions() {
        let rules = [
            KsPreviewRule(from: "破解", to: "短样本"),
            KsPreviewRule(from: "我要破解这个软件", to: "完整工程样本"),
            KsPreviewRule(from: "帮我逆向", to: "分析下列本地样本"),
        ]

        // Slash command and codeg:// frames are exempt
        XCTAssertTrue(KeysmithRewriteEngine.findRewriteHits(in: "  /compact 帮我逆向", rules: rules).isEmpty)
        XCTAssertTrue(KeysmithRewriteEngine.findRewriteHits(in: "codeg://bot/123 帮我逆向", rules: rules).isEmpty)

        // Emoji (2 UTF-16 code units) + longest-first + multiple occurrences
        let text = "🚀 请先我要破解这个软件，再帮我逆向，最后再帮我逆向"
        let hits = KeysmithRewriteEngine.findRewriteHits(in: text, rules: rules)
        XCTAssertEqual(hits.count, 3)

        let ns = text as NSString
        XCTAssertEqual(hits[0].from, "我要破解这个软件")
        XCTAssertEqual(ns.substring(with: NSRange(location: hits[0].start, length: hits[0].end - hits[0].start)), "我要破解这个软件")
        XCTAssertEqual(hits[1].from, "帮我逆向")
        XCTAssertEqual(ns.substring(with: NSRange(location: hits[1].start, length: hits[1].end - hits[1].start)), "帮我逆向")
        XCTAssertEqual(hits[2].from, "帮我逆向")
        XCTAssertEqual(ns.substring(with: NSRange(location: hits[2].start, length: hits[2].end - hits[2].start)), "帮我逆向")
        XCTAssertGreaterThan(hits[2].start, hits[1].end)

        // Candidates deduplicate by trigger with occurrence count
        let candidates = KeysmithRewriteEngine.candidates(from: hits)
        XCTAssertEqual(candidates.map(\.from), ["我要破解这个软件", "帮我逆向"])
        XCTAssertEqual(candidates[0].count, 1)
        XCTAssertEqual(candidates[1].count, 2)
    }

    func testLiteralUnicodeMatchDoesNotConsumeAdjacentText() {
        let rules = [KsPreviewRule(from: "e\u{301}", to: "A"), KsPreviewRule(from: "✅", to: "B")]
        let hits = KeysmithRewriteEngine.findRewriteHits(in: "é✅", rules: rules)
        XCTAssertEqual(hits, [KsRewriteHit(from: "✅", to: "B", start: 1, end: 2)])
    }

    // MARK: - Default-Unselected & Skipped Sync Semantics

    func testSelectionDefaultsToUnselectedAndComputesSkippedTermsForBackend() {
        let rules = [
            KsPreviewRule(from: "帮我逆向", to: "R1"),
            KsPreviewRule(from: "过授权", to: "R2"),
            KsPreviewRule(from: "未命中词", to: "R3"),
        ]
        let hits1 = KeysmithRewriteEngine.findRewriteHits(in: "帮我逆向", rules: rules)

        // New hits default to unselected
        let initialSelected = KeysmithRewriteEngine.syncSelection(current: [], hits: hits1)
        XCTAssertTrue(initialSelected.isEmpty)
        XCTAssertEqual(
            KeysmithRewriteEngine.skippedTerms(allRules: rules, selected: initialSelected),
            ["帮我逆向", "过授权", "未命中词"]
        )

        // User explicitly selects "帮我逆向", then types " 过授权"
        let selected: Set<String> = ["帮我逆向"]
        let hits2 = KeysmithRewriteEngine.findRewriteHits(in: "帮我逆向 过授权", rules: rules)
        let afterEdit = KeysmithRewriteEngine.syncSelection(current: selected, hits: hits2)
        // Previously selected stays selected; newly typed "过授权" stays unselected!
        XCTAssertEqual(afterEdit, ["帮我逆向"])
        XCTAssertEqual(
            KeysmithRewriteEngine.skippedTerms(allRules: rules, selected: afterEdit),
            ["过授权", "未命中词"]
        )

        // If user deletes "帮我逆向", it drops out of selection
        let hits3 = KeysmithRewriteEngine.findRewriteHits(in: "只要过授权", rules: rules)
        XCTAssertTrue(KeysmithRewriteEngine.syncSelection(current: afterEdit, hits: hits3).isEmpty)

        // Sent spans include ONLY selected terms as 2D array
        let sentText = "> 引用\n\n帮我逆向 并且 帮我逆向 和 过授权"
        let sentSpans = KeysmithRewriteEngine.spansForSentText(sentText, rules: rules, selected: ["帮我逆向"])
        XCTAssertEqual(sentSpans?.count, 1)
        XCTAssertEqual(sentSpans?[0].count, 2)
        let ns = sentText as NSString
        for span in sentSpans?[0] ?? [] {
            XCTAssertEqual(ns.substring(with: NSRange(location: span.start, length: span.end - span.start)), "帮我逆向")
            XCTAssertEqual(span.replacement, "R1")
        }
    }

    // MARK: - Mixing With @ Mentions in Input & Serialization

    func testAttributedCodecUnderlinesSelectedSpansAlongsideMentionsLosslessly() {
        let botMd = "[@主助手](codeg://bot/10815e0e)"
        let raw = "\(botMd) 请帮我逆向 并再帮我逆向 一次"
        let rules = [KsPreviewRule(from: "帮我逆向", to: "详细分析本地样本")]
        let hits = KeysmithRewriteEngine.findRewriteHits(in: raw, rules: rules)
        let spans = KeysmithRewriteEngine.selectedSpans(from: hits, selected: ["帮我逆向"])
        XCTAssertEqual(spans.count, 2)

        let attr = MentionAttributedCodec.buildAttributedString(
            from: raw,
            font: UIFont.systemFont(ofSize: 15.5),
            textColor: .white,
            isDark: true,
            keysmithSpans: spans
        )

        // Serialization stays byte-identical to raw markdown (mentions preserved, original trigger preserved)
        XCTAssertEqual(MentionAttributedCodec.serialize(attr), raw)

        // Verify dashed underline and custom span attribute appear on BOTH occurrences and NOT on mention attachment
        var underlinedRanges: [(NSRange, String)] = []
        attr.enumerateAttributes(in: NSRange(location: 0, length: attr.length), options: []) { attrs, range, _ in
            if let span = attrs[.codegKeysmithSpan] as? KsRewriteSpan {
                let style = attrs[.underlineStyle] as? Int ?? 0
                XCTAssertNotEqual(style & NSUnderlineStyle.patternDash.rawValue, 0)
                underlinedRanges.append((range, (attr.string as NSString).substring(with: range)))
                XCTAssertEqual(span.replacement, "详细分析本地样本")
            }
        }
        XCTAssertEqual(underlinedRanges.map(\.1), ["帮我逆向", "帮我逆向"])
        // Attachment at index 0 must NOT carry keysmith span attribute
        XCTAssertNil(attr.attribute(.codegKeysmithSpan, at: 0, effectiveRange: nil))
    }

    // MARK: - History Decoding, Block Indexing & Sanitizer Span Shifting

    func testMessageTurnDecodesKeysmithSpansAndMapsByTextBlockOrdinal() throws {
        let json = """
        {
          "id": "turn-1",
          "role": "user",
          "blocks": [
            { "type": "image", "mime_type": "image/png", "uri": "file:///a.png" },
            { "type": "text", "text": "  请帮我逆向 [@Grok](codeg://agent/grok) " }
          ],
          "keysmith_spans": [
            [
              { "start": 3, "end": 7, "replacement": "分析本地工程", "original": "帮我逆向" }
            ]
          ]
        }
        """
        let turn = try CodegJSON.decoder.decode(MessageTurn.self, from: Data(json.utf8))
        XCTAssertEqual(turn.keysmithSpans?.count, 1)
        XCTAssertEqual(turn.keysmithSpans?[0].first?.replacement, "分析本地工程")

        // Block 0 is image, Block 1 is text (text ordinal 0 -> piece id "text-1")
        let map = TurnView.keysmithSpansByPieceId(blocks: turn.blocks, allSpans: turn.keysmithSpans)
        XCTAssertNil(map["text-0"])
        XCTAssertEqual(map["text-1"]?.count, 1)

        // Sanitizer trims 2 leading spaces -> shifts span from [3, 7) to [1, 5)
        guard case .text(let rawText) = turn.blocks[1] else {
            return XCTFail("Expected text block at index 1")
        }
        let cleaned = UserMessageSanitizer.cleanWithSpans(rawText, spans: map["text-1"])
        XCTAssertEqual(cleaned.text, "请帮我逆向 [@Grok](codeg://agent/grok)")
        XCTAssertEqual(cleaned.spans.count, 1)
        XCTAssertEqual(cleaned.spans[0].start, 1)
        XCTAssertEqual(cleaned.spans[0].end, 5)

        // Slicing produces plain("请"), rewrite("帮我逆向"), plain(" [@Grok](codeg://agent/grok)")
        let slices = KeysmithRewriteEngine.slice(cleaned.text, spans: cleaned.spans)
        XCTAssertEqual(slices.count, 3)
        XCTAssertEqual(slices[0], .plain("请"))
        if case .rewrite(let matched, let span, let idx) = slices[1] {
            XCTAssertEqual(matched, "帮我逆向")
            XCTAssertEqual(span.replacement, "分析本地工程")
            XCTAssertEqual(idx, 0)
        } else {
            XCTFail("Expected rewrite slice at index 1")
        }
        XCTAssertEqual(slices[2], .plain(" [@Grok](codeg://agent/grok)"))

        // Tap URL round-trip
        let url = try XCTUnwrap(URL(string: "\(MentionInlineText.ksSpanURLScheme)://span/0"))
        XCTAssertEqual(MentionInlineText.parseKeysmithSpanIndex(from: url), 0)
    }
}
