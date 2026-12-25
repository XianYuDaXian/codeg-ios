import UIKit
import XCTest
@testable import Codeg

@MainActor
private final class FakeBackgroundTaskRuntime: BackgroundTaskRuntime {
    struct BeginCall {
        let id: UIBackgroundTaskIdentifier
        let name: String?
        let handler: (() -> Void)?
    }

    var backgroundTimeRemaining: TimeInterval = .greatestFiniteMagnitude
    var shouldDenyNext = false
    private var nextRawId = 100
    private(set) var begins: [BeginCall] = []
    private(set) var endedIds: [UIBackgroundTaskIdentifier] = []

    func beginBackgroundTask(
        withName taskName: String?,
        expirationHandler handler: (() -> Void)?
    ) -> UIBackgroundTaskIdentifier {
        if shouldDenyNext {
            shouldDenyNext = false
            begins.append(BeginCall(id: .invalid, name: taskName, handler: handler))
            return .invalid
        }
        nextRawId += 1
        let id = UIBackgroundTaskIdentifier(rawValue: .init(nextRawId))
        begins.append(BeginCall(id: id, name: taskName, handler: handler))
        return id
    }

    func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier) {
        endedIds.append(identifier)
    }

    func expire(callIndex: Int) {
        begins[callIndex].handler?()
    }
}

@MainActor
private final class FakeBackgroundAudioDriver: BackgroundAudioDriver {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var deactivateCount = 0
    private(set) var lastDeactivateSession: Bool?
    private(set) var isActive = false

    func start(onFailure: @escaping @MainActor () -> Void) {
        _ = onFailure
        startCount += 1
        isActive = true
    }

    func stop(deactivateSession: Bool) {
        stopCount += 1
        lastDeactivateSession = deactivateSession
        if deactivateSession { deactivateCount += 1 }
        isActive = false
    }
}

final class BackgroundKeepAliveTests: XCTestCase {
    @MainActor
    private func makeSubject(
        runtime: FakeBackgroundTaskRuntime? = nil,
        audio: FakeBackgroundAudioDriver? = nil,
        graceNs: UInt64 = 200_000_000,
        audioKeepAliveEnabled: Bool = false,
        inBackground: Bool = false,
        log: ((String, String) -> Void)? = nil
    ) throws -> (keepAlive: BackgroundKeepAlive, runtime: FakeBackgroundTaskRuntime, audio: FakeBackgroundAudioDriver, cleanup: () -> Void) {
        let resolvedRuntime = runtime ?? FakeBackgroundTaskRuntime()
        let resolvedAudio = audio ?? FakeBackgroundAudioDriver()
        let suite = "bg-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let keepAlive = BackgroundKeepAlive(
            defaults: defaults,
            runtime: resolvedRuntime,
            audio: resolvedAudio,
            terminalGraceNanoseconds: graceNs,
            initialInBackground: inBackground,
            observeAppLifecycle: false,
            log: log ?? { _, _ in }
        )
        if audioKeepAliveEnabled {
            keepAlive.isAudioKeepAliveEnabled = true
        }
        return (keepAlive, resolvedRuntime, resolvedAudio, { defaults.removePersistentDomain(forName: suite) })
    }

    @MainActor
    func testEndingTurnDuringAppRecordingDoesNotRestartSilentAudio() throws {
        let (keepAlive, runtime, audio, cleanup) = try makeSubject()
        defer { cleanup() }
        keepAlive.beginTurn(key: "chat")
        keepAlive.setAudioSuspended(true)
        keepAlive.endTurn()
        keepAlive.setAudioSuspended(false)
        XCTAssertFalse(audio.isActive)
        XCTAssertFalse(keepAlive.hasActiveBackgroundTask)
        XCTAssertEqual(runtime.endedIds.count, 1)
    }

    @MainActor
    func testDefaultKeepAliveNeverAcquiresAudioFocus() throws {
        let (keepAlive, runtime, audio, cleanup) = try makeSubject(inBackground: false)
        defer { cleanup() }

        XCTAssertFalse(keepAlive.isAudioKeepAliveEnabled)
        keepAlive.beginTurn(key: "chat:default:1")
        XCTAssertEqual(runtime.begins.count, 1)
        XCTAssertTrue(keepAlive.hasActiveBackgroundTask)
        XCTAssertFalse(audio.isActive)
        XCTAssertEqual(audio.startCount, 0)

        keepAlive.setAppInBackground(true)
        XCTAssertFalse(audio.isActive)
        XCTAssertEqual(audio.startCount, 0)

        keepAlive.endTurn(reason: "turn_end")
        XCTAssertFalse(keepAlive.hasActiveBackgroundTask)
        XCTAssertEqual(runtime.endedIds, [runtime.begins[0].id])
    }

    @MainActor
    func testOptInAudioKeepAliveRunsOnlyInBackgroundAndDeactivatesOnForeground() throws {
        let (keepAlive, runtime, audio, cleanup) = try makeSubject(audioKeepAliveEnabled: true, inBackground: false)
        defer { cleanup() }

        // Foreground active work must never acquire audio focus.
        keepAlive.beginTurn(key: "chat:fg:1")
        XCTAssertEqual(runtime.begins.count, 1)
        XCTAssertFalse(audio.isActive)
        XCTAssertEqual(audio.startCount, 0)

        // Entering background with active work activates mixed silent audio.
        keepAlive.setAppInBackground(true)
        XCTAssertTrue(audio.isActive)
        XCTAssertEqual(audio.startCount, 1)

        // Returning to foreground immediately stops AND deactivates AVAudioSession.
        keepAlive.setAppInBackground(false)
        XCTAssertFalse(audio.isActive)
        XCTAssertEqual(audio.stopCount, 1)
        XCTAssertEqual(audio.deactivateCount, 1)
        XCTAssertEqual(audio.lastDeactivateSession, true)
    }

    @MainActor
    func testTurnStartAcquiresImmediatelyWithoutActivityAndDeduplicatesFrames() throws {
        let (keepAlive, runtime, audio, cleanup) = try makeSubject(audioKeepAliveEnabled: true, inBackground: true)
        defer { cleanup() }

        // Draft send triggers immediately before network await or ActivityKit creation (activity count == 0).
        keepAlive.beginTurn(key: "chat:draft:1")
        XCTAssertEqual(runtime.begins.count, 1)
        XCTAssertTrue(keepAlive.hasActiveBackgroundTask)
        XCTAssertTrue(audio.isActive)

        // Same turn reported again (e.g. draft linked to conversationId or snapshot clock sync) must not duplicate.
        keepAlive.beginTurn(key: "chat:draft:1")
        // Per-frame ActivityKit updates must not duplicate either.
        keepAlive.setActivityCount(1)
        keepAlive.setActivityCount(1)
        keepAlive.setActivityCount(2)
        XCTAssertEqual(runtime.begins.count, 1)
        XCTAssertTrue(runtime.endedIds.isEmpty)

        // Turn finishes while Live Activity is still publishing/active; assertion stays held until activity count drops to 0.
        keepAlive.endTurn(reason: "turn_end")
        XCTAssertTrue(keepAlive.hasActiveBackgroundTask)
        XCTAssertTrue(runtime.endedIds.isEmpty)

        keepAlive.setActivityCount(0)
        XCTAssertFalse(keepAlive.hasActiveBackgroundTask)
        XCTAssertFalse(audio.isActive)
        XCTAssertEqual(audio.lastDeactivateSession, true)
        XCTAssertEqual(runtime.endedIds, [runtime.begins[0].id])
    }

    @MainActor
    func testAudioSuspensionDoesNotEndOrRerequestBackgroundTask() throws {
        let (keepAlive, runtime, audio, cleanup) = try makeSubject(audioKeepAliveEnabled: true, inBackground: true)
        defer { cleanup() }

        keepAlive.beginTurn(key: "chat:10:1")
        XCTAssertEqual(runtime.begins.count, 1)
        XCTAssertEqual(audio.startCount, 1)
        XCTAssertTrue(audio.isActive)

        // Voice recording / TTS suspends silent audio ONLY without deactivating the session AudioGraph is taking over.
        keepAlive.setAudioSuspended(true)
        XCTAssertFalse(audio.isActive)
        XCTAssertEqual(audio.stopCount, 1)
        XCTAssertEqual(audio.lastDeactivateSession, false)
        XCTAssertTrue(keepAlive.hasActiveBackgroundTask)
        XCTAssertTrue(runtime.endedIds.isEmpty)

        // Resuming audio does not re-request beginBackgroundTask.
        keepAlive.setAudioSuspended(false)
        XCTAssertTrue(audio.isActive)
        XCTAssertEqual(audio.startCount, 2)
        XCTAssertEqual(runtime.begins.count, 1)
        XCTAssertTrue(runtime.endedIds.isEmpty)
    }

    @MainActor
    func testExpiryStopsRerequestLoopUntilNextTurnOrLabRun() throws {
        let (keepAlive, runtime, _, cleanup) = try makeSubject()
        defer { cleanup() }

        runtime.backgroundTimeRemaining = 28.5
        keepAlive.beginTurn(key: "chat:7:1")
        keepAlive.setActivityCount(1)
        XCTAssertEqual(runtime.begins.count, 1)

        // System expires the background task while the turn is still running.
        runtime.backgroundTimeRemaining = 1.2
        runtime.expire(callIndex: 0)
        XCTAssertFalse(keepAlive.hasActiveBackgroundTask)
        XCTAssertEqual(runtime.endedIds, [runtime.begins[0].id])

        // Subsequent frame updates, audio suspend/resume, or same-turn callbacks MUST NOT re-request.
        keepAlive.setActivityCount(2)
        keepAlive.setActivityCount(1)
        keepAlive.beginTurn(key: "chat:7:1")
        keepAlive.setAudioSuspended(true)
        keepAlive.setAudioSuspended(false)
        XCTAssertEqual(runtime.begins.count, 1)

        // A genuinely new turn acquires a fresh background task.
        keepAlive.endTurn(reason: "turn_end")
        keepAlive.setActivityCount(0)
        keepAlive.beginTurn(key: "chat:7:2")
        XCTAssertEqual(runtime.begins.count, 2)
        XCTAssertTrue(keepAlive.hasActiveBackgroundTask)
    }

    @MainActor
    func testRejectedTerminalPublicationDoesNotKeepAudioAlive() throws {
        let (keepAlive, runtime, audio, cleanup) = try makeSubject()
        defer { cleanup() }
        keepAlive.beginTurn(key: "chat:1")
        keepAlive.setActivityCount(1)
        keepAlive.endTurn()
        let active = ActivityCoordinator.isActiveForKeepAlive(
            submitted: CodegActivityState.completed, observed: CodegActivityState.running
        )
        keepAlive.setActivityCount(active ? 1 : 0)
        XCTAssertFalse(audio.isActive)
        XCTAssertEqual(runtime.endedIds, runtime.begins.map(\.id))
    }

    @MainActor
    func testDeniedRequestIsNotRepeatedUntilNextTurn() throws {
        let (keepAlive, runtime, _, cleanup) = try makeSubject()
        defer { cleanup() }
        runtime.shouldDenyNext = true
        keepAlive.beginTurn(key: "chat:1")
        keepAlive.setActivityCount(1)
        keepAlive.beginTurn(key: "chat:1")
        XCTAssertEqual(runtime.begins.count, 1)
        XCTAssertFalse(keepAlive.hasActiveBackgroundTask)
        keepAlive.beginTurn(key: "chat:2")
        XCTAssertTrue(keepAlive.hasActiveBackgroundTask)
        XCTAssertEqual(runtime.begins.count, 2)
    }

    @MainActor
    func testStaleExpirationHandlerCannotInterfereWithNewTurn() throws {
        let (keepAlive, runtime, _, cleanup) = try makeSubject()
        defer { cleanup() }

        keepAlive.beginTurn(key: "chat:1:1")
        keepAlive.endTurn(reason: "turn_end")
        XCTAssertEqual(runtime.endedIds, [runtime.begins[0].id])

        keepAlive.beginTurn(key: "chat:1:2")
        XCTAssertEqual(runtime.begins.count, 2)
        XCTAssertTrue(keepAlive.hasActiveBackgroundTask)

        // Late expiration callback from Turn 1 must be ignored completely.
        runtime.expire(callIndex: 0)
        XCTAssertTrue(keepAlive.hasActiveBackgroundTask)
        XCTAssertEqual(runtime.endedIds, [runtime.begins[0].id])
    }

    @MainActor
    func testTerminalPublishDrainProtectsReleaseAndYieldsToNewTurn() async throws {
        let (keepAlive, runtime, _, cleanup) = try makeSubject(graceNs: 1_000_000_000)
        defer { cleanup() }

        // Part A: Drain keeps assertion alive until terminal ActivityKit/notification work finishes.
        keepAlive.beginTurn(key: "chat:5:1")
        let (drain, resumeDrain) = AsyncStream<Void>.makeStream()
        keepAlive.endTurn(reason: "turn_end") {
            for await _ in drain {}
        }
        XCTAssertTrue(keepAlive.hasActiveBackgroundTask)
        XCTAssertTrue(runtime.endedIds.isEmpty)

        resumeDrain.finish()
        for _ in 0..<20 where keepAlive.hasActiveBackgroundTask {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(keepAlive.hasActiveBackgroundTask)
        XCTAssertEqual(runtime.endedIds, [runtime.begins[0].id])

        // Part B: If a new turn starts before the previous drain finishes, the old drain must NOT end the new turn.
        keepAlive.beginTurn(key: "chat:5:2")
        let (staleDrain, resumeStaleDrain) = AsyncStream<Void>.makeStream()
        keepAlive.endTurn(reason: "turn_end") {
            for await _ in staleDrain {}
        }
        await Task.yield()
        XCTAssertTrue(keepAlive.hasActiveBackgroundTask)

        keepAlive.beginTurn(key: "chat:5:3")
        resumeStaleDrain.finish()
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(keepAlive.hasActiveBackgroundTask)
        XCTAssertEqual(runtime.endedIds.count, 1)

        // Part C: Bounded timeout releases even if drain never returns.
        let (bounded, boundedRuntime, _, cleanupBounded) = try makeSubject(graceNs: 50_000_000)
        defer { cleanupBounded() }
        bounded.beginTurn(key: "chat:6:1")
        bounded.endTurn(reason: "turn_end") {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        for _ in 0..<30 where bounded.hasActiveBackgroundTask {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        XCTAssertFalse(bounded.hasActiveBackgroundTask)
        XCTAssertEqual(boundedRuntime.endedIds, [boundedRuntime.begins[0].id])
    }

    @MainActor
    func testLabLifecycleUserSwitchAndImmediateDisconnectRelease() throws {
        let (keepAlive, runtime, audio, cleanup) = try makeSubject()
        defer { cleanup() }

        // Island Lab can verify finite background execution independently.
        keepAlive.setLabActive(true)
        XCTAssertEqual(runtime.begins.count, 1)
        XCTAssertTrue(keepAlive.hasActiveBackgroundTask)

        keepAlive.setLabActive(false)
        XCTAssertFalse(keepAlive.hasActiveBackgroundTask)
        XCTAssertEqual(runtime.endedIds, [runtime.begins[0].id])

        // Turning off user switch releases immediately and blocks future requests.
        keepAlive.beginTurn(key: "chat:9:1")
        XCTAssertEqual(runtime.begins.count, 2)
        keepAlive.isEnabled = false
        XCTAssertFalse(keepAlive.hasActiveBackgroundTask)
        XCTAssertFalse(audio.isActive)
        XCTAssertEqual(runtime.endedIds.count, 2)

        keepAlive.beginTurn(key: "chat:9:2")
        XCTAssertEqual(runtime.begins.count, 2)

        // Re-enabling while a turn is active acquires once, and stop() releases cleanly.
        keepAlive.isEnabled = true
        XCTAssertEqual(runtime.begins.count, 3)
        keepAlive.stop(reason: "disconnect")
        XCTAssertFalse(keepAlive.hasActiveBackgroundTask)
        XCTAssertEqual(runtime.endedIds.count, 3)
    }

    @MainActor
    func testRemainingTimeFormattingAndClientLogRecordsLifecycle() async throws {
        XCTAssertEqual(BackgroundKeepAlive.formatRemaining(.greatestFiniteMagnitude), "unlimited")
        XCTAssertEqual(BackgroundKeepAlive.formatRemaining(.infinity), "unlimited")
        XCTAssertEqual(BackgroundKeepAlive.formatRemaining(.nan), "unknown")
        XCTAssertEqual(BackgroundKeepAlive.formatRemaining(-3.5), "0.0s")
        XCTAssertEqual(BackgroundKeepAlive.formatRemaining(29.44), "29.4s")

        let suite = "clientlog-bg-\(UUID().uuidString)"
        let folder = URL.temporaryDirectory.appendingPathComponent(suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let clientLog = ClientLog(defaults: defaults, folder: folder)
        clientLog.setEnabled(true)

        let runtime = FakeBackgroundTaskRuntime()
        runtime.backgroundTimeRemaining = .greatestFiniteMagnitude
        let (keepAlive, _, _, cleanup) = try makeSubject(runtime: runtime) { category, message in
            clientLog.record(category, message)
        }
        defer { cleanup() }

        keepAlive.beginTurn(key: "chat:log:1")
        runtime.backgroundTimeRemaining = 24.3
        keepAlive.endTurn(reason: "turn_end")

        keepAlive.beginTurn(key: "chat:log:2")
        runtime.backgroundTimeRemaining = 0.5
        runtime.expire(callIndex: 1)

        let text = await clientLog.contents()
        XCTAssertTrue(text.contains("bgTask begin token=1 reason=turn_start remaining=unlimited"))
        XCTAssertTrue(text.contains("bgTask end token=1 reason=turn_end remaining=24.3s"))
        XCTAssertTrue(text.contains("bgTask expired token=2 remaining=0.5s"))
    }
}
