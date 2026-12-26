import XCTest
@testable import Codeg

final class UpstreamVoiceTests: XCTestCase {
    func testDecodesUpstreamVoiceStatusAndSettingsWithSnakeCaseDecoder() throws {
        let statusJSON = Data("""
        {
          "engine": "cloud",
          "ready": true,
          "problem": null,
          "engineInstalled": true
        }
        """.utf8)
        let settingsJSON = Data("""
        {
          "enabled": true,
          "engine": "cloud",
          "local": { "modelId": "sensevoice", "gpu": true, "idleMinutes": 15 },
          "cloud": { "providerId": "p1", "model": "doubao" },
          "language": "zh",
          "removeFillers": true,
          "terms": [
            { "word": "worktree", "heard": ["work tree", "word tree"] },
            { "word": "Codeg", "heard": [] }
          ],
          "polish": {
            "enabled": true,
            "agent": { "agent_type": "grok" },
            "instructions": "保持简洁",
            "consentedAgent": "grok"
          }
        }
        """.utf8)

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase

        let status = try decoder.decode(VoiceServerStatus.self, from: statusJSON)
        XCTAssertEqual(status.engine, "cloud")
        XCTAssertTrue(status.ready)
        XCTAssertTrue(status.engineInstalled)

        let settings = try decoder.decode(VoiceServerSettings.self, from: settingsJSON)
        XCTAssertTrue(settings.enabled)
        XCTAssertEqual(settings.engine, "cloud")
        XCTAssertEqual(settings.language, "zh")
        XCTAssertTrue(settings.removeFillers)
        XCTAssertEqual(settings.terms.count, 2)
        XCTAssertTrue(settings.isPolishReady)

        // Polish without consentedAgent is not ready.
        let unconsentedJSON = Data("""
        {
          "enabled": true,
          "polish": { "enabled": true, "agent": { "agent_type": "grok" }, "instructions": "", "consentedAgent": null }
        }
        """.utf8)
        let unconsented = try decoder.decode(VoiceServerSettings.self, from: unconsentedJSON)
        XCTAssertFalse(unconsented.isPolishReady)
    }

    @MainActor
    func testSpeechPreviewReachesReviewWhileCapturingAndLateFramesAreIgnored() {
        let voice = VoiceUIState()
        let review = DictationReview()
        let host = AudioCoordinator { type, _, payload in
            if type == Bridge.speechMode { voice.liveTranscription = payload["live"] as? Bool }
            if type == Bridge.speechPreview { voice.speechTranscript = payload["text"] as? String ?? "" }
        }
        let previous = AudioBridge.engine
        AudioBridge.engine = { _, _, _ in }
        defer { AudioBridge.engine = previous }
        voice.isRecording = true
        review.begin(voice.recordingID)
        host.handle(Bridge.speechStart, id: "hold", payload: ["serverId": "fixture"])
        host.noteSpeechMode(true, requestId: "hold")
        host.noteSpeechPreview("你是", requestId: "hold")
        XCTAssertEqual(voice.liveTranscription, true)
        XCTAssertTrue(host.isCapturing)
        XCTAssertEqual(review.result(voice), "你是")
        host.noteSpeechPreview("你是用 MCP", requestId: "hold")
        host.noteSpeechPreview("上一轮", requestId: "earlier")
        XCTAssertEqual(review.result(voice), "你是用 MCP")
        host.handle(Bridge.speechCancel, id: "cancel", payload: [:])
        host.noteSpeechPreview("迟到的结果", requestId: "hold")
        XCTAssertEqual(review.result(voice), "你是用 MCP")
    }

    @MainActor
    func testHoldShowsEachPartialButOnlyCommitsReviewedVersion() throws {
        let voice = VoiceUIState()
        let review = DictationReview()
        voice.isRecording = true
        review.begin(voice.recordingID)
        for tail in ["用", "用 MCP"] {
            let json = Data(#"{"expectedOffset":1600,"partial":{"stable":"你是","tail":"\#(tail)"}}"#.utf8)
            let response = try JSONDecoder().decode(VoiceAppendResponse.self, from: json)
            voice.speechTranscript = try XCTUnwrap(response.partial).combined
            XCTAssertEqual(review.result(voice), "你是" + tail)
            XCTAssertNil(review.readyText(voice))
        }
        voice.isRecording = false
        voice.isStoppingSpeech = true
        XCTAssertNil(review.readyText(voice))
        voice.speechTranscript = "你是用 MCP 查的吧"
        voice.isStoppingSpeech = false
        voice.isPolishingSpeech = true
        XCTAssertNil(review.readyText(voice))
        voice.isPolishingSpeech = false
        XCTAssertEqual(review.readyText(voice), "你是用 MCP 查的吧")
        voice.acceptPolish(voice.speechTranscript)
        XCTAssertTrue(review.canTogglePolish(voice))
        review.showOriginal = true
        XCTAssertEqual(review.readyText(voice), voice.speechTranscript)
        review.showOriginal = false
        voice.acceptPolish("你是用 MCP 查的吧？")
        XCTAssertEqual(review.readyText(voice), "你是用 MCP 查的吧？")
        review.showOriginal = true
        XCTAssertEqual(review.readyText(voice), voice.speechTranscript)
        review.request(.send, voice: voice)
        XCTAssertNil(review.action)
        review.canSend = true
        review.request(.send, voice: voice)
        review.request(.edit, voice: voice)
        XCTAssertEqual(review.action, .send)
        review.close()
        XCTAssertNil(review.action)
        XCTAssertNil(review.readyText(voice))
        review.begin(voice.recordingID)
        XCTAssertFalse(review.showOriginal)
        voice.recordingID = UUID()
        XCTAssertNil(review.readyText(voice))
    }

    func testCardVoiceVersionsCanBeReversedWithoutOverwritingEdits() {
        let pair = SpeechVersions(original: "草稿 你好", polished: "草稿 你好。")
        XCTAssertEqual(pair.swap(for: pair.polished)?.replacement, pair.original)
        XCTAssertEqual(pair.swap(for: pair.original)?.replacement, pair.polished)
        XCTAssertNil(pair.swap(for: "草稿 手动修改"))
        XCTAssertNil(pair.swap(for: ""))
    }

    func testDecodesNumericCloudProviderIdFromLiveServers() throws {
        let settingsJSON = Data("""
        {
          "enabled": true,
          "engine": "cloud",
          "cloud": { "providerId": 1, "model": "doubao" },
          "polish": {
            "enabled": true,
            "agent": { "agent_type": "grok" },
            "instructions": "",
            "consentedAgent": "grok"
          }
        }
        """.utf8)
        let settings = try JSONDecoder().decode(VoiceServerSettings.self, from: settingsJSON)
        XCTAssertEqual(settings.cloud.providerId, "1")
        XCTAssertEqual(settings.cloud.model, "doubao")
        XCTAssertTrue(settings.isPolishReady)
    }

    func testVoiceTextCleanerWidensPunctuationStripsFillersAndAppliesTerms() {
        let terms = [
            VoiceTerm(word: "worktree", heard: ["work tree", "word tree"]),
            VoiceTerm(word: "TypeScript", heard: []),
            VoiceTerm(word: "Codeg", heard: ["扣的格"]),
        ]
        let cleaned = VoiceTextCleaner.clean(
            "嗯，那个帮我检查 router.rs 和 work tree 的 typescript 代码, 版本 3.14.",
            language: "zh",
            removeFillers: true,
            terms: terms,
            polished: false
        )
        XCTAssertEqual(cleaned, "那个帮我检查 router.rs 和 worktree 的 TypeScript 代码， 版本 3.14.")
        for phrase in ["嗯", "嗯？", "那个，先保留", "就是说，先保留", "打呃", "呃逆", "额度", "啊！"] {
            XCTAssertEqual(VoiceTextCleaner.stripFillers(phrase, language: "zh"), phrase)
        }
        XCTAssertEqual(VoiceTextCleaner.stripFillers("请呃检查", language: "zh"), "请检查")

        // Polished pass skips filler/punctuation rewriting and only re-applies glossary terms.
        let postPolish = VoiceTextCleaner.clean(
            "请检查 word tree 与 扣的格 配置。",
            language: "zh",
            removeFillers: true,
            terms: terms,
            polished: true
        )
        XCTAssertEqual(postPolish, "请检查 worktree 与 Codeg 配置。")
    }

    func testUpstreamVoiceProtocolEncodingAndErrorMessages() throws {
        XCTAssertEqual(AudioProtocol.sampleRate, 16_000)
        XCTAssertEqual(AudioProtocol.chunkBytes, 3_200)
        XCTAssertEqual(AudioProtocol.maxChunkBytes, 160_000)
        XCTAssertEqual(AudioSelfCheck.failures(), [])

        let encoded = try XCTUnwrap(AudioProtocol.encodeBinaryArgs(sessionId: "abc/1", offset: 3200))
        let decoded = try XCTUnwrap(encoded.removingPercentEncoding)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(decoded.utf8)) as? [String: Any])
        XCTAssertEqual(obj["sessionId"] as? String, "abc/1")
        XCTAssertEqual((obj["offset"] as? NSNumber)?.uint64Value, 3200)

        let errData = Data("""
        {"i18n_key":"voice.not_configured","message":"raw"}
        """.utf8)
        XCTAssertEqual(AudioProtocol.voiceErrorCode(data: errData), "voice.not_configured")
        XCTAssertTrue(AudioProtocol.voiceErrorMessage(data: errData, status: 422).contains("语音输入"))
    }
}