import UIKit
import XCTest
@testable import Codeg

final class MentionRichTextTests: XCTestCase {
    func testParsesAgentFileBotSessionAndCommitMentionsLosslessly() {
        let raw = "[@Google Antigravity](codeg://agent/antigravity) 请检查 [config.toml](file:///C%3A/Users/xianyu/codeg/.cargo/config.toml) 并同步 [@主助手](codeg://bot/10815e0e) 和 [背景保活会话](codeg://session/42)"
        let segments = MentionParser.parse(raw)

        XCTAssertEqual(segments.map(\.rawText).joined(), raw)

        let mentions = segments.compactMap { segment -> MentionToken? in
            if case .mention(let token) = segment { return token }
            return nil
        }
        XCTAssertEqual(mentions.count, 4)

        XCTAssertEqual(mentions[0].kind, .agent(agentType: "antigravity"))
        XCTAssertEqual(mentions[0].displayLabel, "Google Antigravity")
        XCTAssertEqual(mentions[0].rawMarkdown, "[@Google Antigravity](codeg://agent/antigravity)")
        XCTAssertEqual(MentionStyle.agentAssetName(for: "antigravity"), "agent-antigravity")

        XCTAssertEqual(mentions[1].kind, .file(uri: "file:///C%3A/Users/xianyu/codeg/.cargo/config.toml"))
        XCTAssertEqual(mentions[1].displayLabel, "config.toml")
        XCTAssertEqual(mentions[1].rawMarkdown, "[config.toml](file:///C%3A/Users/xianyu/codeg/.cargo/config.toml)")

        XCTAssertEqual(mentions[2].kind, .bot(uid: "10815e0e"))
        XCTAssertEqual(mentions[2].displayLabel, "主助手")

        XCTAssertEqual(mentions[3].kind, .session(id: "42"))
        XCTAssertEqual(mentions[3].displayLabel, "背景保活会话")
    }

    func testDesktopEscapedFileAndAssistant() throws {
        let raw = #"[file\_\[1\]\.txt](<file:///tmp/file [1] (copy).txt>) [@小助手](codeg://assistant/42)"#
        let parts = MentionParser.parse(raw)
        XCTAssertEqual(parts.map(\.rawText).joined(), raw)
        guard case .mention(let file) = parts.first, case .mention(let bot) = parts.last else {
            return XCTFail("Expected desktop file and assistant references")
        }
        XCTAssertEqual(file.displayLabel, "file_[1].txt")
        XCTAssertEqual(file.uri, "file:///tmp/file [1] (copy).txt")
        XCTAssertEqual(bot.kind, .bot(uid: "42"))
    }

    func testIgnoresImagesWebLinksAndMalformedMarkdown() {
        let raw = "![图](file:///a.png) [官网](https://example.com) arr[0] [未闭合](file:///a [config.toml](file:///C%3A/a/config.toml)"
        let segments = MentionParser.parse(raw)

        XCTAssertEqual(segments.map(\.rawText).joined(), raw)
        let mentions = segments.compactMap { segment -> MentionToken? in
            if case .mention(let token) = segment { return token }
            return nil
        }
        XCTAssertEqual(mentions.count, 1)
        XCTAssertEqual(mentions[0].displayLabel, "config.toml")
        XCTAssertEqual(mentions[0].uri, "file:///C%3A/a/config.toml")
    }

    func testAttributedCodecPreservesRawMarkdownAtomicDeletionAndPartialCopy() {
        let agentMd = "[@Google Antigravity](codeg://agent/antigravity)"
        let fileMd = "[config.toml](file:///C%3A/Users/xianyu/codeg/.cargo/config.toml)"
        let raw = "\(agentMd) 请修复 \(fileMd) 谢谢"

        let attr = MentionAttributedCodec.buildAttributedString(
            from: raw,
            font: UIFont.systemFont(ofSize: 15.5),
            textColor: .white,
            isDark: true
        )

        // Expected display layout: [att0] + " 请修复 " (5) + [att1] + " 谢谢" (3) = 10 UTF-16 units.
        XCTAssertEqual(attr.length, 10)
        XCTAssertEqual(MentionAttributedCodec.serialize(attr), raw)
        XCTAssertFalse(MentionAttributedCodec.hasUnconvertedMention(in: attr))

        // Partial selection covering mention 0 + " 请修复 " serializes back to raw markdown with URI.
        let copied = attr.attributedSubstring(from: NSRange(location: 0, length: 6))
        XCTAssertEqual(MentionAttributedCodec.serialize(copied), "\(agentMd) 请修复 ")

        // Deleting a single attachment unit removes the entire file mention atomically.
        let mutable = NSMutableAttributedString(attributedString: attr)
        mutable.deleteCharacters(in: NSRange(location: 6, length: 1))
        XCTAssertEqual(MentionAttributedCodec.serialize(mutable), "\(agentMd) 请修复  谢谢")
    }

    func testCursorOffsetMappingHandlesMultipleMentionsChineseAndEmoji() {
        let agentMd = "[@Google Antigravity](codeg://agent/antigravity)"
        let fileMd = "[config.toml](file:///C%3A/Users/xianyu/codeg/.cargo/config.toml)"
        let raw = "🚀 \(agentMd) 中文 \(fileMd)!"
        let attr = MentionAttributedCodec.buildAttributedString(
            from: raw,
            font: UIFont.systemFont(ofSize: 15.5),
            textColor: .white,
            isDark: true
        )

        let rawPrefixToAgent = ("🚀 " as NSString).length
        let rawAfterAgent = rawPrefixToAgent + (agentMd as NSString).length
        let rawToFile = rawAfterAgent + (" 中文 " as NSString).length
        let rawAfterFile = rawToFile + (fileMd as NSString).length
        let rawEnd = (raw as NSString).length

        XCTAssertEqual(MentionAttributedCodec.displayOffset(forRawUTF16Offset: 0, in: raw), 0)
        XCTAssertEqual(MentionAttributedCodec.displayOffset(forRawUTF16Offset: rawPrefixToAgent, in: raw), 3)
        XCTAssertEqual(MentionAttributedCodec.displayOffset(forRawUTF16Offset: rawAfterAgent, in: raw), 4)
        XCTAssertEqual(MentionAttributedCodec.displayOffset(forRawUTF16Offset: rawToFile, in: raw), 8)
        XCTAssertEqual(MentionAttributedCodec.displayOffset(forRawUTF16Offset: rawAfterFile, in: raw), 9)
        XCTAssertEqual(MentionAttributedCodec.displayOffset(forRawUTF16Offset: rawEnd, in: raw), 10)

        XCTAssertEqual(MentionAttributedCodec.rawUTF16Offset(forDisplayOffset: 0, in: attr), 0)
        XCTAssertEqual(MentionAttributedCodec.rawUTF16Offset(forDisplayOffset: 3, in: attr), rawPrefixToAgent)
        XCTAssertEqual(MentionAttributedCodec.rawUTF16Offset(forDisplayOffset: 4, in: attr), rawAfterAgent)
        XCTAssertEqual(MentionAttributedCodec.rawUTF16Offset(forDisplayOffset: 8, in: attr), rawToFile)
        XCTAssertEqual(MentionAttributedCodec.rawUTF16Offset(forDisplayOffset: 9, in: attr), rawAfterFile)
        XCTAssertEqual(MentionAttributedCodec.rawUTF16Offset(forDisplayOffset: 10, in: attr), rawEnd)
    }

    func testActiveMentionDetectionAndCursorInsertionAroundExistingMentions() {
        let agentMd = "[@Google Antigravity](codeg://agent/antigravity)"
        let fileMd = "[config.toml](file:///C%3A/Users/xianyu/codeg/.cargo/config.toml)"

        // Existing agent mention contains `@` inside `[@Google ...]` and must not trigger mention panel.
        XCTAssertNil(MentionParser.activeMention(in: agentMd, cursorUTF16: (agentMd as NSString).length))
        XCTAssertNil(MentionParser.activeMention(in: "user@example.com", cursorUTF16: 16))

        // Typing `@con` after an existing mention triggers and replaces only `@con`.
        let trailing = "\(agentMd) @con"
        let trailingMatch = MentionParser.activeMention(in: trailing, cursorUTF16: (trailing as NSString).length)
        XCTAssertEqual(trailingMatch?.query, "con")
        let replacedTrailing = MentionParser.replacingActiveMention(
            in: trailing,
            cursorUTF16: (trailing as NSString).length,
            with: "\(fileMd) "
        )
        XCTAssertEqual(replacedTrailing.text, "\(agentMd) \(fileMd) ")
        XCTAssertEqual(replacedTrailing.cursorUTF16, (replacedTrailing.text as NSString).length)

        // Typing `@ant` BEFORE an existing mention triggers and replaces only `@ant`, keeping the second mention.
        let leading = "@ant \(fileMd)"
        let leadingMatch = MentionParser.activeMention(in: leading, cursorUTF16: 4)
        XCTAssertEqual(leadingMatch?.query, "ant")
        let replacedLeading = MentionParser.replacingActiveMention(
            in: leading,
            cursorUTF16: 4,
            with: "\(agentMd) "
        )
        XCTAssertEqual(replacedLeading.text, "\(agentMd)  \(fileMd)")
        XCTAssertEqual(replacedLeading.cursorUTF16, ("\(agentMd) " as NSString).length)
    }

    @MainActor
    func testComposerTextViewSerializesSelectionAndDetectsUnconvertedPaste() {
        let tv = CodegComposerTextView()
        let raw = "[@Google Antigravity](codeg://agent/antigravity) 你好 [config.toml](file:///C%3A/a/config.toml)"
        tv.attributedText = MentionAttributedCodec.buildAttributedString(
            from: raw,
            font: tv.baseFont,
            textColor: .white,
            isDark: true
        )
        XCTAssertEqual(tv.serializedText(), raw)

        tv.selectedRange = NSRange(location: 0, length: 4) // [agent] + " 你好"
        XCTAssertEqual(tv.serializedSelection(), "[@Google Antigravity](codeg://agent/antigravity) 你好")

        let pasted = NSMutableAttributedString(string: "粘贴 [config.toml](file:///C%3A/a/config.toml)")
        XCTAssertTrue(MentionAttributedCodec.hasUnconvertedMention(in: pasted))
    }
}
