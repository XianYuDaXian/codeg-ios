import ActivityKit
import XCTest
@testable import Codeg

@MainActor
final class ActivityDeliveryTests: XCTestCase {
    typealias Frame = ActivityContent<CodegActivityAttributes.ContentState>

    private func frame(_ index: Int) -> Frame {
        var state = IslandScript.demo.frame(index, start: Date(timeIntervalSince1970: 1), revision: 1)
        state.updatedAt = Double(1000 + index)
        return Frame(state: state, staleDate: nil)
    }

    func testBackgroundDropsCollapseToLastToolAndResumeWithoutServer() async {
        var observed = frame(0).state
        var sends: [Double] = []
        var foreground = false
        let delivery = ActivityDelivery(category: "test", read: { observed }) { content, _ in
            sends.append(content.state.updatedAt)
            if foreground { observed = content.state }
        }
        for index in 1...6 { await delivery.submit(frame(index), alert: nil) }
        XCTAssertEqual(sends, [1001])
        foreground = true
        await delivery.resume()
        XCTAssertEqual(observed, frame(6).state)
        XCTAssertEqual(sends, [1001, 1006])
        await delivery.resume()
        XCTAssertEqual(sends.count, 2)
    }

    func testDelayedAcknowledgementUnblocksLatestEvenAfterIntermediateFrames() async {
        var observed = frame(0).state
        var sends: [Double] = []
        let delivery = ActivityDelivery(category: "test", read: { observed }) { content, _ in
            sends.append(content.state.updatedAt)
        }
        await delivery.submit(frame(1), alert: nil)
        await delivery.submit(frame(2), alert: nil)
        observed = frame(1).state
        await delivery.submit(frame(3), alert: nil)
        XCTAssertEqual(sends, [1001, 1003])
        delivery.cancel()
    }

    func testNewProgressDoesNotWaitForLongQuietRetry() async throws {
        let observed = frame(0).state
        var sends: [Double] = []
        let delivery = ActivityDelivery(category: "test", delays: [0.02, 10], read: { observed }) { content, _ in
            sends.append(content.state.updatedAt)
        }
        await delivery.submit(frame(1), alert: nil)
        try await Task.sleep(for: .milliseconds(100))
        await delivery.submit(frame(2), alert: nil)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(sends, [1001, 1001, 1002])
        delivery.cancel()
    }

    func testRetryConfirmsQuietFrameAndNeverRepeatsAlert() async throws {
        var observed = frame(0).state
        var alerts: [Bool] = []
        let delivery = ActivityDelivery(category: "test", delays: [0.01, 0.02, 0.03], read: { observed }) { content, alert in
            alerts.append(alert != nil)
            if alerts.count == 3 { observed = content.state }
        }
        await delivery.submit(frame(1), alert: AlertConfiguration(title: "Test", body: "Test", sound: .default))
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(alerts, [true, false, false])
        XCTAssertEqual(observed, frame(1).state)
    }

    func testTerminalTakesPriorityAndNewerObservedFrameIsNeverOverwritten() async {
        var observed = frame(0).state
        var sends: [Double] = []
        let delivery = ActivityDelivery(category: "test", read: { observed }) { content, _ in
            sends.append(content.state.updatedAt)
        }
        await delivery.submit(frame(1), alert: nil)
        await delivery.submit(frame(2), alert: nil)
        await delivery.submit(frame(8), alert: nil)
        XCTAssertEqual(sends, [1001, 1008])
        observed = frame(8).state
        observed.updatedAt = 1100
        await delivery.resume()
        XCTAssertEqual(sends, [1001, 1008])
    }

    func testSwitchingSessionDiscardsSleepingRetry() async throws {
        let observed = frame(0).state
        var count = 0
        let delivery = ActivityDelivery(category: "test", delays: [0.01], read: { observed }) { _, _ in count += 1 }
        await delivery.submit(frame(1), alert: nil)
        delivery.cancel()
        await delivery.resume()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(count, 1)
    }

    func testRelevancePromotionFlushesImmediatelyEvenDuringQuietBackoff() async throws {
        var observed = frame(0).state
        var observedScore = 11.0
        var sentScores: [Double] = []
        let delivery = ActivityDelivery(
            category: "test",
            delays: [10],
            read: { observed },
            readScore: { observedScore }
        ) { content, _ in
            sentScores.append(content.relevanceScore)
            if content.relevanceScore > 11 {
                observed = content.state
                observedScore = content.relevanceScore
            }
        }
        await delivery.submit(ActivityContent(state: frame(1).state, staleDate: nil, relevanceScore: 11), alert: nil)
        XCTAssertEqual(sentScores, [11])
        await delivery.submit(ActivityContent(state: frame(2).state, staleDate: nil, relevanceScore: 14), alert: nil)
        XCTAssertEqual(sentScores, [11, 14])
        XCTAssertEqual(observedScore, 14)
        delivery.cancel()
    }

    func testObserveConfirmedClearsBackoffAndFlushesNewerPendingFrame() async {
        var observed = frame(0).state
        var sends: [Double] = []
        let delivery = ActivityDelivery(category: "test", delays: [10], read: { observed }) { content, _ in
            sends.append(content.state.updatedAt)
        }
        await delivery.submit(frame(1), alert: nil)
        await delivery.submit(frame(2), alert: nil)
        XCTAssertEqual(sends, [1001])

        // Simulate ActivityKit asynchronously committing frame(1) via contentUpdates.
        observed = frame(1).state
        await delivery.observeConfirmed(frame(1))
        XCTAssertEqual(sends, [1001, 1002])

        // Confirming frame(2) clears pending cleanly.
        observed = frame(2).state
        await delivery.observeConfirmed(frame(2))
        await delivery.resume()
        XCTAssertEqual(sends, [1001, 1002])
        delivery.cancel()
    }

    func testFreshFrameGetsNewRetryBudgetAfterQuietRetriesExhaust() async throws {
        var observed = frame(0).state
        var sends: [Double] = []
        let delivery = ActivityDelivery(category: "test", delays: [0.01], read: { observed }) { content, _ in
            sends.append(content.state.updatedAt)
            if sends.count >= 4 { observed = content.state }
        }
        await delivery.submit(frame(1), alert: nil)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(sends, [1001, 1001])

        // Retry budget is now exhausted (retry == nil, failures == delays.count).
        // Submitting a fresh frame must get a fresh bounded retry budget and confirm.
        await delivery.submit(frame(2), alert: nil)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(sends, [1001, 1001, 1002, 1002])
        XCTAssertEqual(observed, frame(2).state)
        delivery.cancel()
    }
}
