import XCTest
@testable import CodegIslandDebug

final class IslandDebugTests: XCTestCase {
    func testStyleClampingBounds() {
        let tooSmall = IslandDebugStyle(fontSize: 4, iconSize: 2, fadeStart: 0.01, showDebugStrip: false)
        XCTAssertEqual(tooSmall.clampedFont, 10)
        XCTAssertEqual(tooSmall.clampedIcon, 14)
        XCTAssertEqual(tooSmall.clampedFade, 0.25)

        let tooLarge = IslandDebugStyle(fontSize: 40, iconSize: 80, fadeStart: 5.0, showDebugStrip: true)
        XCTAssertEqual(tooLarge.clampedFont, 16)
        XCTAssertEqual(tooLarge.clampedIcon, 24)
        XCTAssertEqual(tooLarge.clampedFade, 1.0)
    }

    func testScenarioFrameGenerationAndCompactPhase() {
        let nowMs = 1_700_000_000_000.0
        let think = IslandDebugScenario.fullFlow.makeState(
            stepIndex: 0, chunkIndex: 1, revision: 2, startedAtMs: nowMs, agent: .agy, style: .standard, nowMs: nowMs
        )
        XCTAssertEqual(think.compactPhase, "思考")
        XCTAssertEqual(think.frameTag, "r2.1/6#2")
        XCTAssertTrue(think.isLive)

        let perm = IslandDebugScenario.fullFlow.makeState(
            stepIndex: 2, chunkIndex: 0, revision: 2, startedAtMs: nowMs, agent: .claude, style: .standard, nowMs: nowMs
        )
        XCTAssertEqual(perm.activityState, IslandDebugState.waiting)
        XCTAssertEqual(perm.compactPhase, "待确认")
        XCTAssertNotNil(perm.pendingActionTitle)

        let rec = IslandDebugScenario.fullFlow.makeState(
            stepIndex: 4, chunkIndex: 0, revision: 2, startedAtMs: nowMs, agent: .grok, style: .standard, nowMs: nowMs
        )
        XCTAssertTrue(rec.isRecordingVoice)
        XCTAssertEqual(rec.compactPhase, "录音")

        let done = IslandDebugScenario.fullFlow.makeState(
            stepIndex: 5, chunkIndex: 0, revision: 2, startedAtMs: nowMs, agent: .codex, style: .standard, nowMs: nowMs
        )
        XCTAssertEqual(done.activityState, IslandDebugState.completed)
        XCTAssertFalse(done.isLive)
        XCTAssertNotNil(done.usableSuggestion)
    }

    func testMediaControlsAndVoiceStayInPlace() {
        var state = IslandDebugScenario.fullFlow.makeState(stepIndex: 1, chunkIndex: 0, revision: 3, startedAtMs: 1, agent: .agy, style: .standard)
        XCTAssertTrue(state.showsComposer)
        XCTAssertEqual(state.islandActions, [.toggleVoice, .cancel])
        XCTAssertFalse(IslandDebugActionIntent.openAppWhenRun)
        let before = state.frameTag
        state.toggleRecordingSimulation()
        XCTAssertEqual(state.compactPhase, "录音")
        XCTAssertNotEqual(before, state.frameTag)
        XCTAssertNil(state.commandDescription)
        XCTAssertEqual(state.islandActions, [.toggleVoice, .cancel])
        state.toggleRecordingSimulation()
        XCTAssertFalse(state.isRecordingVoice)
        state.activityState = IslandDebugState.waiting
        XCTAssertFalse(state.showsComposer)
        XCTAssertEqual(state.islandActions, [.allow, .deny])
    }

    func testPanelIdentityAndVoiceRoute() throws {
        XCTAssertEqual(IslandDebugConstants.widgetBundleId, "app.codeg.islanddebug.panel223")
        XCTAssertEqual(String(describing: IslandDebugAttributes.self), "IslandPanel223Attributes")
        XCTAssertEqual(IslandDebugConstants.panelTag, "D223")
        let intent = IslandDebugActionIntent(action: .toggleVoice)
        XCTAssertEqual(intent.actionRaw, "toggle_voice")
        XCTAssertEqual(intent.panelVersion, "D223")
        XCTAssertFalse(IslandDebugActionIntent.openAppWhenRun)
        let legacy = try XCTUnwrap(IslandDebugLink.url(action: "voice"))
        XCTAssertEqual(IslandDebugLink.parse(legacy)?.action, "voice")
    }

    func testLinkRoundTrip() {
        let url = IslandDebugLink.url(action: "compose", scenarioId: "full-flow")
        XCTAssertNotNil(url)
        let parsed = url.flatMap { IslandDebugLink.parse($0) }
        XCTAssertEqual(parsed, IslandDebugLinkTarget(action: "compose", scenarioId: "full-flow"))

        let foreign = URL(string: "codeg://session/abc")!
        XCTAssertNil(IslandDebugLink.parse(foreign))
    }

    func testInstallPathClassification() {
        XCTAssertTrue(
            IslandDebugDiagnosticsCollector.classifyInstallPath(
                "/var/containers/Bundle/Application/.jbroot-ABCDEF1234567890/Applications/CodegIslandDebug.app"
            ).contains("RootHide")
        )
        XCTAssertTrue(
            IslandDebugDiagnosticsCollector.classifyInstallPath(
                "/private/var/containers/Bundle/Application/12345678-1234-1234-1234-1234567890AB/CodegIslandDebug.app"
            ).contains("TrollStore")
        )
    }

    func testDiagnosticHintsFlagDisabledActivitiesAndMissingRenderHeartbeat() {
        let snap = IslandDebugDiagnosticSnapshot(
            collectedAt: Date(),
            bundleId: IslandDebugConstants.appBundleId,
            appVersion: "0.1.0",
            buildNumber: "202612221",
            bundlePath: "/var/containers/Bundle/Application/.jbroot-1234/Applications/CodegIslandDebug.app",
            installLocationKind: "RootHide jbroot/Applications (.deb)",
            deviceModel: "iPhone16,2",
            osVersion: "Version 17.3 (Build 21D50)",
            supportsLiveActivitiesPlist: true,
            supportsFrequentUpdatesPlist: true,
            areActivitiesEnabled: true,
            frequentPushesEnabled: true,
            activeActivityCount: 1,
            activeActivityId: "test-id",
            activeActivityState: "active",
            widgetExtensionFound: true,
            widgetBundleId: IslandDebugConstants.widgetBundleId,
            widgetBuildVersion: "202612221",
            widgetExtensionPoint: "com.apple.widgetkit-extension",
            widgetExecutableExists: true,
            widgetVersionMatchesHost: true,
            appGroupAvailable: true,
            heartbeat: IslandDebugHeartbeatRecord(
                lastRenderTimestamp: nil,
                lastRenderSurface: nil,
                lastRenderFrameTag: nil,
                renderCount: 0,
                lastIntentTimestamp: nil,
                lastIntentAction: nil
            ),
            widgetCenterStatus: "正常",
            lastErrorSummary: nil,
            hints: []
        )
        let hints = IslandDebugDiagnosticsCollector.buildHints(for: snap)
        XCTAssertTrue(hints.contains { $0.contains("心跳为 0 不能判断是否显示") })
        XCTAssertFalse(hints.contains { $0.contains("未自动索引") || $0.contains("uicache") })
    }
}
