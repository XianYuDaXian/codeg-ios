import XCTest
@testable import Codeg

final class LiveActivityPolicyAndNotificationsTests: XCTestCase {
    func testReopenedChatCanReuseLocalTurnNumber() {
        var dedup = ActivityNotificationDeduplicator()
        for _ in 0..<2 {
            dedup.noteRunning(sessionKey: "srv|42", newTurn: true)
            XCTAssertTrue(dedup.shouldAnnounce(
                sessionKey: "srv|42", turnId: "turn-1", state: CodegActivityState.completed,
                pendingRequestId: nil, isReconcile: false, hadPreviousKnown: true,
                previousTurnId: "turn-1", previousState: CodegActivityState.running, previousPendingRequestId: nil
            ))
        }
    }

    // MARK: - Item 2: Live Activity Master Switch Persistence & Lab Gating

    @MainActor
    func testLiveActivityMasterSwitchDefaultsToOffAndPersists() throws {
        let suite = "la-toggle-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = ActivityCoordinator(emit: { _, _, _ in }, defaults: defaults)
        XCTAssertFalse(first.isLiveActivityEnabled, "Live Activity master switch must default to OFF")

        first.isLiveActivityEnabled = true
        let second = ActivityCoordinator(emit: { _, _, _ in }, defaults: defaults)
        XCTAssertTrue(second.isLiveActivityEnabled, "Enabled preference must persist across launches")

        second.isLiveActivityEnabled = false
        let third = ActivityCoordinator(emit: { _, _, _ in }, defaults: defaults)
        XCTAssertFalse(third.isLiveActivityEnabled, "Disabled preference must persist across launches")
    }

    @MainActor
    func testIslandLabRefusesStartWhenLiveActivityMasterSwitchIsOff() {
        let model = AppModel()
        let prev = model.liveActivityEnabled
        defer { model.liveActivityEnabled = prev }

        model.liveActivityEnabled = false
        IslandLab.shared.stop()
        IslandLab.shared.start(model: model, folder: nil)

        XCTAssertFalse(IslandLab.shared.running)
        XCTAssertEqual(IslandLab.shared.status, "灵动岛已关闭")
        XCTAssertNotNil(IslandLab.shared.issue)
    }

    // MARK: - Foreground In-App Banner vs Background System Notification Routing

    func testNotificationRouterRoutesForegroundToInAppAndBackgroundToSystem() {
        // Running never triggers notification banners
        XCTAssertEqual(
            ActivityNotificationRouter.route(
                state: CodegActivityState.running,
                isAppForeground: true,
                isDeviceLocked: false,
                liveActivityEnabled: false,
                deliveredViaLiveActivity: false
            ),
            .none
        )

        // Foreground (including current chat!) always routes waiting & terminal states to in-app banner
        for state in [
            CodegActivityState.completed,
            CodegActivityState.failed,
            CodegActivityState.cancelled,
            CodegActivityState.waiting,
        ] {
            XCTAssertEqual(
                ActivityNotificationRouter.route(
                    state: state,
                    isAppForeground: true,
                    isDeviceLocked: false,
                    liveActivityEnabled: false,
                    deliveredViaLiveActivity: false
                ),
                .inAppBanner,
                "Expected in-app banner in foreground for state=\(state)"
            )
            XCTAssertEqual(
                ActivityNotificationRouter.route(
                    state: state,
                    isAppForeground: true,
                    isDeviceLocked: false,
                    liveActivityEnabled: true,
                    deliveredViaLiveActivity: true
                ),
                .inAppBanner,
                "Expected in-app banner in foreground even when Live Activity is ON for state=\(state)"
            )
        }

        // Background or locked with Live Activity OFF routes waiting & terminal states to system notification
        for state in [
            CodegActivityState.completed,
            CodegActivityState.failed,
            CodegActivityState.cancelled,
            CodegActivityState.waiting,
        ] {
            XCTAssertEqual(
                ActivityNotificationRouter.route(
                    state: state,
                    isAppForeground: false,
                    isDeviceLocked: false,
                    liveActivityEnabled: false,
                    deliveredViaLiveActivity: false
                ),
                .systemNotification,
                "Expected system notification in background when Live Activity is OFF for state=\(state)"
            )
            XCTAssertEqual(
                ActivityNotificationRouter.route(
                    state: state,
                    isAppForeground: true,
                    isDeviceLocked: true,
                    liveActivityEnabled: false,
                    deliveredViaLiveActivity: false
                ),
                .systemNotification,
                "Expected system notification when locked for state=\(state)"
            )
        }
    }

    // MARK: - Deduplication Across Live Events, Multiple Waiting Prompts & Reconcile

    func testNotificationDeduplicatorPreventsDuplicatesAndAllowsDistinctPrompts() {
        var dedup = ActivityNotificationDeduplicator()
        let key = "srv|42"

        // 1. Live turn completion announces once
        XCTAssertTrue(dedup.shouldAnnounce(
            sessionKey: key,
            turnId: "turn-1",
            state: CodegActivityState.completed,
            pendingRequestId: nil,
            isReconcile: false,
            hadPreviousKnown: true,
            previousTurnId: "turn-1",
            previousState: CodegActivityState.running,
            previousPendingRequestId: nil
        ))

        // 2. Late promptSuggestion with same turnId + completed MUST NOT duplicate
        XCTAssertFalse(dedup.shouldAnnounce(
            sessionKey: key,
            turnId: "turn-1",
            state: CodegActivityState.completed,
            pendingRequestId: nil,
            isReconcile: false,
            hadPreviousKnown: true,
            previousTurnId: "turn-1",
            previousState: CodegActivityState.completed,
            previousPendingRequestId: nil
        ))

        // 3. Subsequent server reconcile with server-assigned turnId for same completed state MUST NOT duplicate
        XCTAssertFalse(dedup.shouldAnnounce(
            sessionKey: key,
            turnId: "srv-turn-abc",
            state: CodegActivityState.completed,
            pendingRequestId: nil,
            isReconcile: true,
            hadPreviousKnown: true,
            previousTurnId: "turn-1",
            previousState: CodegActivityState.completed,
            previousPendingRequestId: nil
        ))

        // 4. Next turn starts running -> clears last terminal state, then waiting for permission #1 announces
        dedup.noteRunning(sessionKey: key)
        XCTAssertTrue(dedup.shouldAnnounce(
            sessionKey: key,
            turnId: "perm-1",
            state: CodegActivityState.waiting,
            pendingRequestId: "perm-1",
            isReconcile: false,
            hadPreviousKnown: true,
            previousTurnId: "turn-2",
            previousState: CodegActivityState.running,
            previousPendingRequestId: nil
        ))

        // 5. Same permission re-emitted -> suppressed
        XCTAssertFalse(dedup.shouldAnnounce(
            sessionKey: key,
            turnId: "perm-1",
            state: CodegActivityState.waiting,
            pendingRequestId: "perm-1",
            isReconcile: false,
            hadPreviousKnown: true,
            previousTurnId: "perm-1",
            previousState: CodegActivityState.waiting,
            previousPendingRequestId: "perm-1"
        ))

        // 6. Immediate follow-up question #2 while still in waiting state -> announces!
        XCTAssertTrue(dedup.shouldAnnounce(
            sessionKey: key,
            turnId: "q-2",
            state: CodegActivityState.waiting,
            pendingRequestId: "q-2",
            isReconcile: false,
            hadPreviousKnown: true,
            previousTurnId: "perm-1",
            previousState: CodegActivityState.waiting,
            previousPendingRequestId: "perm-1"
        ))

        // 7. Cold-start reconcile ignores historical completed turns, but alerts active waiting turns
        let coldKey = "srv|99"
        XCTAssertFalse(dedup.shouldAnnounce(
            sessionKey: coldKey,
            turnId: "old-turn",
            state: CodegActivityState.completed,
            pendingRequestId: nil,
            isReconcile: true,
            hadPreviousKnown: false,
            previousTurnId: nil,
            previousState: nil,
            previousPendingRequestId: nil
        ))
        XCTAssertTrue(dedup.shouldAnnounce(
            sessionKey: coldKey,
            turnId: "live-wait",
            state: CodegActivityState.waiting,
            pendingRequestId: "req-99",
            isReconcile: true,
            hadPreviousKnown: false,
            previousTurnId: nil,
            previousState: nil,
            previousPendingRequestId: nil
        ))
    }
}
