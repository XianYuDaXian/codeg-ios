import SwiftUI
import UIKit
import XCTest
@testable import Codeg

@MainActor
final class ChatScrollControllerTests: XCTestCase {
    private func makeScrollFixture(
        viewportHeight: CGFloat = 700,
        contentHeight: CGFloat = 3000,
        initialOffset: CGFloat = 500
    ) -> (ChatScrollController, UIScrollView, UIView) {
        let controller = ChatScrollController()
        let scrollView = UIScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: viewportHeight))
        scrollView.contentSize = CGSize(width: 390, height: contentHeight)
        scrollView.contentOffset = CGPoint(x: 0, y: initialOffset)
        let header = UIView(frame: CGRect(x: 16, y: initialOffset + 220, width: 220, height: 30))
        scrollView.addSubview(header)
        controller.configureSession("conv-1")
        controller.attach(to: scrollView)
        return (controller, scrollView, header)
    }

    func testFinalPassInterruptedByTouchReleasesScrollWriter() {
        let (controller, scroll, _) = makeScrollFixture()
        controller.beginExpansion(turnId: "a", groupId: "b", headerScrollId: "h")
        controller.interactionStateProvider = { _ in (true, false, false) }
        controller.performExpandCorrectionPass(turnId: "a", groupId: "b", sessionKey: "conv-1",
                                               generation: controller.operationGeneration, isFinal: true)
        XCTAssertEqual(controller.activeWriter, .none)
        XCTAssertEqual(scroll.contentOffset.y, 500)
    }

    func testTouchHoldsDisplayedStepsWhileSourceKeepsStreaming() {
        let (controller, scroll, _) = makeScrollFixture(initialOffset: 2300)
        let live = LiveBlocksStore()
        live.blocks = [LiveBlock(id: "a", kind: .thinking("before"))]
        controller.press.source = live
        controller.press.begin()
        live.blocks.append(LiveBlock(id: "b", kind: .thinking("after")))
        scroll.contentSize.height += 70
        XCTAssertEqual(controller.press.frozen?.map(\.id), ["a"])
        XCTAssertFalse(controller.shouldAutoFollow)
        XCTAssertEqual(scroll.contentOffset.y, 2300, accuracy: 0.5)
        controller.press.end()
        XCTAssertNil(controller.press.frozen)
        XCTAssertEqual(live.blocks.count, 2)
    }

    func testBottomButtonTracksSettledOffsetAndViewportChanges() async {
        let (controller, scrollView, _) = makeScrollFixture(initialOffset: 2300)
        func settle() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        scrollView.contentOffset.y = 2230
        await settle()
        XCTAssertFalse(controller.isNearBottom)
        scrollView.contentOffset.y = 2300
        await settle()
        XCTAssertTrue(controller.isNearBottom)
        controller.detachFollow()
        scrollView.bounds.size.height = 580
        await settle()
        XCTAssertFalse(controller.isNearBottom)
        scrollView.bounds.size.height = 700
        await settle()
        XCTAssertTrue(controller.isNearBottom)
    }

    func testExpandKeepsTappedHeaderViewportYAfterLayoutShift() {
        let (controller, scrollView, header) = makeScrollFixture(
            viewportHeight: 700,
            contentHeight: 3000,
            initialOffset: 500
        )
        let groupId = "turn-39-steps-0"
        let headerId = TurnStepsCollapseGroup.headerScrollId(for: groupId)
        controller.registerCapsule(groupId, view: header)

        let beforeY = controller.headerViewportY(for: groupId, in: scrollView)
        XCTAssertEqual(beforeY ?? -1, 220, accuracy: 0.5)

        controller.beginExpansion(turnId: "turn-39", groupId: groupId, headerScrollId: headerId)
        let gen = controller.operationGeneration
        XCTAssertTrue(controller.hasActiveExpansion)
        XCTAssertFalse(controller.stickToBottom)
        XCTAssertEqual(controller.activeWriter, .expandAnchor)

        // Simulate 39-step expansion growing content and shifting header downward in content space.
        scrollView.contentSize = CGSize(width: 390, height: 6200)
        header.frame.origin.y = 860

        controller.performExpandCorrectionPass(
            turnId: "turn-39",
            groupId: groupId,
            sessionKey: "conv-1",
            generation: gen,
            isFinal: true
        )

        let afterY = controller.headerViewportY(for: groupId, in: scrollView)
        XCTAssertEqual(afterY ?? -1, 220, accuracy: 0.5)
        XCTAssertEqual(scrollView.contentOffset.y, 640, accuracy: 0.5)
        XCTAssertEqual(controller.activeWriter, .none)

        #if DEBUG
        let expandLogs = controller.debugDiagnostics.filter { $0.writer == .expandAnchor }
        XCTAssertTrue(expandLogs.contains(where: { $0.event == "expand_begin" && $0.generation == gen }))
        XCTAssertTrue(expandLogs.contains(where: {
            $0.event == "expand_correct_final"
                && $0.generation == gen
                && $0.groupId == groupId
                && $0.headerYBefore != nil
                && $0.headerYAfter != nil
                && $0.maxOffset == 5500
        }))
        #endif
    }

    func testCollapseOffScreenHeaderLocatesByStableIdAndClampsLongTurnWhitespace() {
        let (controller, scrollView, header) = makeScrollFixture(
            viewportHeight: 700,
            contentHeight: 3000,
            initialOffset: 400
        )
        header.frame.origin.y = 580 // viewport Y = 180
        let groupId = "turn-214-steps-0"
        let headerId = TurnStepsCollapseGroup.headerScrollId(for: groupId)
        controller.registerCapsule(groupId, view: header)

        controller.beginExpansion(turnId: "turn-214", groupId: groupId, headerScrollId: headerId)

        // Simulate 214 steps expanded (18000pt) and user scrolling deep into the steps.
        scrollView.contentSize = CGSize(width: 390, height: 18000)
        scrollView.contentOffset = CGPoint(x: 0, y: 14000)
        // Simulate outer LazyVStack unmounting the far off-screen header.
        header.removeFromSuperview()

        var locatedIds: [String] = []
        controller.endExpansion(
            turnId: "turn-214",
            groupId: groupId,
            headerScrollId: headerId,
            fromSideRail: true,
            scrollToId: { id, _ in
                locatedIds.append(id)
            }
        )
        let gen = controller.operationGeneration
        XCTAssertEqual(locatedIds, [headerId])
        XCTAssertFalse(controller.hasActiveExpansion)
        XCTAssertFalse(controller.stickToBottom)

        // Collapse shrinks content drastically so previous offset 14000 is far past new maxOffset (1500).
        scrollView.contentSize = CGSize(width: 390, height: 2200)

        // Pass 1: header still unmaterialized -> falls back to outer turnId then headerId and clamps offset.
        controller.performCollapseCorrectionPass(
            turnId: "turn-214",
            groupId: groupId,
            headerScrollId: headerId,
            desiredViewportY: 180,
            wasOnScreen: false,
            sessionKey: "conv-1",
            generation: gen,
            isFinal: false,
            scrollToId: { id, _ in
                locatedIds.append(id)
                scrollView.contentOffset.y = 820
            }
        )
        XCTAssertEqual(scrollView.contentOffset.y, 820, accuracy: 0.5)
        XCTAssertEqual(locatedIds, [headerId, "turn-214", headerId])
        XCTAssertLessThanOrEqual(scrollView.contentOffset.y, controller.maxOffset(scrollView))
        XCTAssertGreaterThanOrEqual(scrollView.contentOffset.y, controller.minOffset(scrollView))

        // Pass 2: outer LazyVStack re-materialized the header; final pass aligns & clamps.
        scrollView.addSubview(header)
        header.frame.origin.y = 580
        controller.registerCapsule(groupId, view: header)

        controller.performCollapseCorrectionPass(
            turnId: "turn-214",
            groupId: groupId,
            headerScrollId: headerId,
            desiredViewportY: 180,
            wasOnScreen: false,
            sessionKey: "conv-1",
            generation: gen,
            isFinal: true,
            scrollToId: { id, _ in
                locatedIds.append(id)
            }
        )

        XCTAssertEqual(scrollView.contentOffset.y, 400, accuracy: 0.5)
        XCTAssertEqual(controller.headerViewportY(for: groupId, in: scrollView) ?? -1, 180, accuracy: 0.5)
        XCTAssertLessThanOrEqual(scrollView.contentOffset.y, controller.maxOffset(scrollView))
        XCTAssertEqual(controller.activeWriter, .none)
        XCTAssertFalse(controller.stickToBottom)

        #if DEBUG
        let collapseLogs = controller.debugDiagnostics.filter { $0.writer == .collapseRestore }
        XCTAssertTrue(collapseLogs.contains(where: { $0.event == "collapse_locate_header_id" && $0.generation == gen }))
        XCTAssertTrue(collapseLogs.contains(where: { $0.event == "collapse_locate_turn_id" && $0.generation == gen }))
        XCTAssertTrue(collapseLogs.contains(where: {
            $0.event == "collapse_final_clamp" && $0.generation == gen && $0.maxOffset == 1500
        }))
        #endif
    }

    func testRapid39And214StepTogglesCancelStaleGenerationsAndSessionSwitch() {
        let (controller, scrollView, header) = makeScrollFixture(
            viewportHeight: 700,
            contentHeight: 5000,
            initialOffset: 500
        )
        let g39 = "turn-39-steps-0"
        let g214 = "turn-214-steps-0"
        controller.registerCapsule(g39, view: header)
        controller.registerCapsule(g214, view: header)

        controller.beginExpansion(turnId: "turn-39", groupId: g39, headerScrollId: TurnStepsCollapseGroup.headerScrollId(for: g39))
        let gen1 = controller.operationGeneration

        controller.endExpansion(turnId: "turn-39", groupId: g39, headerScrollId: TurnStepsCollapseGroup.headerScrollId(for: g39))
        let gen2 = controller.operationGeneration
        XCTAssertGreaterThan(gen2, gen1)

        controller.beginExpansion(turnId: "turn-214", groupId: g214, headerScrollId: TurnStepsCollapseGroup.headerScrollId(for: g214))
        let gen3 = controller.operationGeneration
        XCTAssertGreaterThan(gen3, gen2)

        // Stale gen2 collapse pass must NOT hijack the newer gen3 anchor.
        let beforeOffset = scrollView.contentOffset.y
        controller.performCollapseCorrectionPass(
            turnId: "turn-39",
            groupId: g39,
            headerScrollId: TurnStepsCollapseGroup.headerScrollId(for: g39),
            desiredViewportY: 40,
            wasOnScreen: true,
            sessionKey: "conv-1",
            generation: gen2,
            isFinal: true,
            scrollToId: nil
        )
        XCTAssertEqual(scrollView.contentOffset.y, beforeOffset, accuracy: 0.1)
        XCTAssertEqual(controller.activeWriter, .expandAnchor)
        XCTAssertTrue(controller.hasActiveExpansion)

        // Switching sessions clears active expansion & invalidates gen3.
        controller.configureSession("conv-2")
        XCTAssertFalse(controller.hasActiveExpansion)
        XCTAssertEqual(controller.activeWriter, .none)
        header.frame.origin.y = 999
        controller.performExpandCorrectionPass(
            turnId: "turn-214",
            groupId: g214,
            sessionKey: "conv-1",
            generation: gen3,
            isFinal: true
        )
        XCTAssertEqual(scrollView.contentOffset.y, beforeOffset, accuracy: 0.1)
    }

    func testUserDragAndInertiaTakePriorityOverCollapseRecovery() {
        let (controller, scrollView, header) = makeScrollFixture(
            viewportHeight: 700,
            contentHeight: 4000,
            initialOffset: 500
        )
        let groupId = "turn-1-steps-0"
        let headerId = TurnStepsCollapseGroup.headerScrollId(for: groupId)
        controller.registerCapsule(groupId, view: header)

        var simulated = (tracking: false, dragging: false, decelerating: false)
        controller.interactionStateProvider = { _ in simulated }

        controller.beginExpansion(turnId: "turn-1", groupId: groupId, headerScrollId: headerId)
        controller.endExpansion(turnId: "turn-1", groupId: groupId, headerScrollId: headerId)
        let collapseGen = controller.operationGeneration

        // User starts dragging -> cancels collapse immediately.
        simulated = (tracking: true, dragging: true, decelerating: false)
        scrollView.contentOffset = CGPoint(x: 0, y: 1200)
        XCTAssertEqual(controller.activeWriter, .userDrag)
        XCTAssertGreaterThan(controller.operationGeneration, collapseGen)

        // User lifts finger and coasts with inertia.
        simulated = (tracking: false, dragging: false, decelerating: true)
        scrollView.contentOffset = CGPoint(x: 0, y: 1450)
        XCTAssertEqual(controller.activeWriter, .userInertia)

        // Stale collapse pass must be ignored.
        controller.performCollapseCorrectionPass(
            turnId: "turn-1",
            groupId: groupId,
            headerScrollId: headerId,
            desiredViewportY: 100,
            wasOnScreen: true,
            sessionKey: "conv-1",
            generation: collapseGen,
            isFinal: true,
            scrollToId: nil
        )
        XCTAssertEqual(scrollView.contentOffset.y, 1450, accuracy: 0.1)
    }

    func testManualScrollToBottomIsSmoothIgnoresStreamingSizeChangesAndRestoresFollowOnCompletion() {
        let (controller, scrollView, _) = makeScrollFixture(
            viewportHeight: 700,
            contentHeight: 3000,
            initialOffset: 200
        )

        controller.scrollToBottom(animated: true, reduceMotion: false)
        XCTAssertTrue(controller.isSmoothScrollingToBottom)
        XCTAssertEqual(controller.activeWriter, .manualScrollToBottom)
        XCTAssertFalse(controller.stickToBottom)

        // Start smooth scroll at t = 10.0, advance to mid-flight t = 10.10.
        controller.stepSmoothScroll(at: 10.0)
        controller.stepSmoothScroll(at: 10.10)
        let midOffset = scrollView.contentOffset.y
        XCTAssertGreaterThan(midOffset, 200)
        XCTAssertLessThan(midOffset, controller.maxOffset(scrollView))

        // Streaming grows contentSize mid-flight: handleSizeChange MUST NOT hijack contentOffset!
        scrollView.contentSize = CGSize(width: 390, height: 3600)
        XCTAssertEqual(scrollView.contentOffset.y, midOffset, accuracy: 0.5)
        XCTAssertEqual(controller.activeWriter, .manualScrollToBottom)

        #if DEBUG
        XCTAssertTrue(controller.debugDiagnostics.contains(where: {
            $0.writer == .autoFollow && $0.event == "yield_size_change"
        }))
        #endif

        // Smooth scroll completes and reaches updated bottom (3600 - 700 = 2900), restoring stickToBottom.
        controller.stepSmoothScroll(at: 10.60)
        XCTAssertEqual(scrollView.contentOffset.y, 2900, accuracy: 0.5)
        XCTAssertFalse(controller.isSmoothScrollingToBottom)
        XCTAssertEqual(controller.activeWriter, .none)
        XCTAssertTrue(controller.stickToBottom)

        // Now streaming growth resumes auto-following to the new bottom (3900 - 700 = 3200).
        scrollView.contentSize = CGSize(width: 390, height: 3900)
        XCTAssertEqual(scrollView.contentOffset.y, 3200, accuracy: 0.5)
    }

    func testManualScrollToBottomCancelsOnInterruptAndRespectsReduceMotion() {
        let (controller, scrollView, _) = makeScrollFixture(
            viewportHeight: 700,
            contentHeight: 3000,
            initialOffset: 200
        )
        var simulated = (tracking: false, dragging: false, decelerating: false)
        controller.interactionStateProvider = { _ in simulated }

        controller.scrollToBottom(animated: true, reduceMotion: false)
        controller.stepSmoothScroll(at: 1.0)
        controller.stepSmoothScroll(at: 1.08)
        let interruptedOffset = scrollView.contentOffset.y

        // User touches screen mid-flight -> cancels cleanly without jumping to bottom.
        simulated = (tracking: true, dragging: false, decelerating: false)
        controller.stepSmoothScroll(at: 1.12)
        XCTAssertFalse(controller.isSmoothScrollingToBottom)
        XCTAssertFalse(controller.stickToBottom)
        XCTAssertEqual(scrollView.contentOffset.y, interruptedOffset, accuracy: 0.5)

        // With Reduce Motion enabled, scrollToBottom snaps directly without smooth animation.
        simulated = (tracking: false, dragging: false, decelerating: false)
        controller.scrollToBottom(animated: true, reduceMotion: true)
        XCTAssertFalse(controller.isSmoothScrollingToBottom)
        XCTAssertEqual(controller.activeWriter, .none)
        XCTAssertTrue(controller.stickToBottom)
        XCTAssertEqual(scrollView.contentOffset.y, 2300, accuracy: 0.5)
    }

    func testLatestTurnExpandedKeepsHeaderOnExpandThenAutoFollowsAfterScrollingToBottomPauseAndResume() {
        let (controller, scrollView, header) = makeScrollFixture(
            viewportHeight: 700,
            contentHeight: 2000,
            initialOffset: 1300
        )
        var simulated = (tracking: false, dragging: false, decelerating: false)
        controller.interactionStateProvider = { _ in simulated }

        let groupId = "live-start"
        let headerId = TurnStepsCollapseGroup.headerScrollId(for: groupId)
        header.frame.origin.y = 1880 // viewport Y = 580
        controller.registerCapsule(groupId, view: header)
        controller.updateLatestTurnId(LiveTurnView.outerAnchorId, hasLiveTurn: true)

        // 1. Expanding tall latest turn anchors the tapped header first ("展开当下优先保标题").
        controller.beginExpansion(
            turnId: LiveTurnView.outerAnchorId,
            groupId: groupId,
            headerScrollId: headerId
        )
        let gen = controller.operationGeneration
        XCTAssertTrue(controller.hasActiveExpansion)
        XCTAssertTrue(controller.hasLatestTurnExpansion)
        XCTAssertFalse(controller.hasHistoricalExpansion)
        XCTAssertFalse(controller.blocksAutoFollowForExpansion)
        XCTAssertFalse(controller.stickToBottom)
        XCTAssertEqual(controller.activeWriter, .expandAnchor)

        // Steps render and grow content far below the viewport while shifting header slightly.
        scrollView.contentSize = CGSize(width: 390, height: 3400)
        header.frame.origin.y = 1920
        controller.performExpandCorrectionPass(
            turnId: LiveTurnView.outerAnchorId,
            groupId: groupId,
            sessionKey: "conv-1",
            generation: gen,
            isFinal: true
        )
        XCTAssertEqual(controller.headerViewportY(for: groupId, in: scrollView) ?? -1, 580, accuracy: 0.5)
        XCTAssertEqual(scrollView.contentOffset.y, 1340, accuracy: 0.5)
        XCTAssertEqual(controller.activeWriter, .none)
        XCTAssertFalse(controller.stickToBottom, "Tall expansion leaves user reading from header until they scroll to bottom")

        // New step arriving before user scrolls down must NOT yank user away from the header.
        scrollView.contentSize = CGSize(width: 390, height: 3600)
        XCTAssertEqual(scrollView.contentOffset.y, 1340, accuracy: 0.5)

        // 2. User drags and coasts with inertia down to the bottom -> inertia end arms auto-follow.
        simulated = (tracking: true, dragging: true, decelerating: false)
        scrollView.contentOffset = CGPoint(x: 0, y: 2400)
        XCTAssertFalse(controller.stickToBottom)

        simulated = (tracking: false, dragging: false, decelerating: true)
        scrollView.contentOffset = CGPoint(x: 0, y: 2800) // distance = 100 > 80
        XCTAssertFalse(controller.stickToBottom)

        // Final inertia settle lands at bottom (offset = 2900, distance = 0).
        simulated = (tracking: false, dragging: false, decelerating: false)
        scrollView.contentOffset = CGPoint(x: 0, y: 2900)
        XCTAssertEqual(controller.activeWriter, .none)
        XCTAssertTrue(controller.stickToBottom)
        XCTAssertTrue(controller.shouldAutoFollow)

        // New steps continuously auto-follow to the latest bottom while latest turn stays expanded!
        scrollView.contentSize = CGSize(width: 390, height: 3850)
        XCTAssertEqual(scrollView.contentOffset.y, 3150, accuracy: 0.5)
        scrollView.contentSize = CGSize(width: 390, height: 4120)
        XCTAssertEqual(scrollView.contentOffset.y, 3420, accuracy: 0.5)

        // 3. User drags upward to read earlier steps -> auto-follow pauses immediately.
        simulated = (tracking: true, dragging: true, decelerating: false)
        scrollView.contentOffset = CGPoint(x: 0, y: 2600)
        simulated = (tracking: false, dragging: false, decelerating: false)
        scrollView.contentOffset = CGPoint(x: 0, y: 2580)
        XCTAssertFalse(controller.stickToBottom)
        XCTAssertFalse(controller.shouldAutoFollow)

        scrollView.contentSize = CGSize(width: 390, height: 4400)
        XCTAssertEqual(scrollView.contentOffset.y, 2580, accuracy: 0.5)

        // 4. User taps manual scroll-to-bottom -> smooth glide ignores mid-flight size growth and resumes auto-follow on completion.
        controller.scrollToBottom(animated: true, reduceMotion: false)
        XCTAssertTrue(controller.isSmoothScrollingToBottom)
        controller.stepSmoothScroll(at: 20.0)
        controller.stepSmoothScroll(at: 20.12)
        let midY = scrollView.contentOffset.y
        XCTAssertGreaterThan(midY, 2580)

        scrollView.contentSize = CGSize(width: 390, height: 4650)
        XCTAssertEqual(scrollView.contentOffset.y, midY, accuracy: 0.5)

        controller.stepSmoothScroll(at: 20.70)
        XCTAssertEqual(scrollView.contentOffset.y, 3950, accuracy: 0.5)
        XCTAssertEqual(controller.activeWriter, .none)
        XCTAssertTrue(controller.stickToBottom)
        XCTAssertTrue(controller.shouldAutoFollow)

        // Subsequent streaming steps keep auto-following automatically.
        scrollView.contentSize = CGSize(width: 390, height: 4900)
        XCTAssertEqual(scrollView.contentOffset.y, 4200, accuracy: 0.5)
    }

    func testShortLiveExpansionPausesFollowUntilExplicitBottom() {
        let (controller, scrollView, header) = makeScrollFixture(
            viewportHeight: 700,
            contentHeight: 2000,
            initialOffset: 1300
        )
        let groupId = "live-start"
        let headerId = TurnStepsCollapseGroup.headerScrollId(for: groupId)
        header.frame.origin.y = 1860 // viewport Y = 560
        controller.registerCapsule(groupId, view: header)
        controller.updateLatestTurnId(LiveTurnView.outerAnchorId, hasLiveTurn: true)

        controller.beginExpansion(
            turnId: LiveTurnView.outerAnchorId,
            groupId: groupId,
            headerScrollId: headerId
        )
        let gen = controller.operationGeneration
        XCTAssertFalse(controller.stickToBottom)

        // Expanding 1 short step only adds 60pt, so after keeping the header pinned the user is still at bottom.
        scrollView.contentSize = CGSize(width: 390, height: 2060)
        controller.performExpandCorrectionPass(
            turnId: LiveTurnView.outerAnchorId,
            groupId: groupId,
            sessionKey: "conv-1",
            generation: gen,
            isFinal: true
        )
        XCTAssertEqual(controller.headerViewportY(for: groupId, in: scrollView) ?? -1, 560, accuracy: 0.5)
        XCTAssertFalse(controller.stickToBottom)
        XCTAssertFalse(controller.shouldAutoFollow)
        scrollView.contentSize = CGSize(width: 390, height: 2450)
        XCTAssertEqual(scrollView.contentOffset.y, 1300, accuracy: 0.5)
        controller.scrollToBottom(animated: false)
        XCTAssertTrue(controller.shouldAutoFollow)
        XCTAssertEqual(scrollView.contentOffset.y, 1750, accuracy: 0.5)
    }

    func testHistoricalTurnExpandedBlocksAutoFollowEvenNearBottomAndAcrossDrags() {
        let (controller, scrollView, header) = makeScrollFixture(
            viewportHeight: 700,
            contentHeight: 2000,
            initialOffset: 1280 // distance = 20 <= 80 (short chat near bottom)
        )
        var simulated = (tracking: false, dragging: false, decelerating: false)
        controller.interactionStateProvider = { _ in simulated }

        let groupId = "turn-12-steps-0"
        let headerId = TurnStepsCollapseGroup.headerScrollId(for: groupId)
        header.frame.origin.y = 1520
        controller.registerCapsule(groupId, view: header)
        controller.updateLatestTurnId(LiveTurnView.outerAnchorId, hasLiveTurn: true)

        controller.beginExpansion(turnId: "turn-12", groupId: groupId, headerScrollId: headerId)
        let gen = controller.operationGeneration
        XCTAssertTrue(controller.hasHistoricalExpansion)
        XCTAssertTrue(controller.blocksAutoFollowForExpansion)
        XCTAssertFalse(controller.stickToBottom)

        scrollView.contentSize = CGSize(width: 390, height: 2040)
        controller.performExpandCorrectionPass(
            turnId: "turn-12",
            groupId: groupId,
            sessionKey: "conv-1",
            generation: gen,
            isFinal: true
        )
        XCTAssertFalse(controller.stickToBottom)
        XCTAssertFalse(controller.shouldAutoFollow)

        // Small drag while reading the historical turn near bottom must NOT re-arm auto-follow.
        simulated = (tracking: true, dragging: true, decelerating: false)
        scrollView.contentOffset = CGPoint(x: 0, y: 1300)
        simulated = (tracking: false, dragging: false, decelerating: false)
        scrollView.contentOffset = CGPoint(x: 0, y: 1310)
        XCTAssertFalse(controller.stickToBottom)
        XCTAssertFalse(controller.shouldAutoFollow)

        // Streaming steps in the live turn below MUST NOT pull the user away from the historical turn.
        scrollView.contentSize = CGSize(width: 390, height: 2900)
        XCTAssertEqual(scrollView.contentOffset.y, 1310, accuracy: 0.5)

        #if DEBUG
        XCTAssertTrue(controller.debugDiagnostics.contains(where: {
            $0.writer == .autoFollow && $0.event == "yield_size_change" && $0.note == "historical_expansion"
        }))
        #endif
    }

    func testDragReleaseWithoutExtraOffsetTickAndLiveTurnUnmountPrunesStaleExpansion() {
        let (controller, scrollView, header) = makeScrollFixture(
            viewportHeight: 700,
            contentHeight: 3000,
            initialOffset: 1000
        )
        var simulated = (tracking: false, dragging: false, decelerating: false)
        controller.interactionStateProvider = { _ in simulated }

        let groupId = "live-start"
        let headerId = TurnStepsCollapseGroup.headerScrollId(for: groupId)
        controller.registerCapsule(groupId, view: header)
        controller.updateLatestTurnId(LiveTurnView.outerAnchorId, hasLiveTurn: true)

        controller.beginExpansion(
            turnId: LiveTurnView.outerAnchorId,
            groupId: groupId,
            headerScrollId: headerId
        )
        controller.performExpandCorrectionPass(
            turnId: LiveTurnView.outerAnchorId,
            groupId: groupId,
            sessionKey: "conv-1",
            generation: controller.operationGeneration,
            isFinal: true
        )

        // User drags straight to the bottom and lifts finger cleanly without inertia (no extra contentOffset KVO).
        simulated = (tracking: true, dragging: true, decelerating: false)
        scrollView.contentOffset = CGPoint(x: 0, y: 2300)
        XCTAssertEqual(controller.activeWriter, .userDrag)
        XCTAssertTrue(controller.stickToBottom)

        simulated = (tracking: false, dragging: false, decelerating: false)
        // New step grows contentSize right after clean finger lift -> clears stale .userDrag and follows immediately!
        scrollView.contentSize = CGSize(width: 390, height: 3350)
        XCTAssertEqual(controller.activeWriter, .none)
        XCTAssertEqual(scrollView.contentOffset.y, 2650, accuracy: 0.5)

        // Live turn finishes and commits to turn-42 without calling endExpansion -> stale live expansion is pruned.
        controller.updateLatestTurnId("turn-42", hasLiveTurn: false)
        XCTAssertFalse(controller.hasActiveExpansion)
        XCTAssertFalse(controller.hasHistoricalExpansion)
        XCTAssertFalse(controller.blocksAutoFollowForExpansion)
        XCTAssertTrue(controller.shouldAutoFollow)
    }

    func testFirstLayoutWaitsForAttachmentAndNonzeroViewport() async throws {
        let controller = ChatScrollController()
        controller.configureSession("conv-270")
        controller.requestInitialBottom()
        let scroll = UIScrollView(frame: .zero)
        scroll.contentSize = CGSize(width: 390, height: 3100)
        controller.attach(to: scroll)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(scroll.contentOffset.y, 0)
        scroll.bounds.size = CGSize(width: 390, height: 700)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(scroll.contentOffset.y, 2400, accuracy: 1)
        scroll.contentSize.height = 6000
        scroll.bounds.size.height = 390
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(scroll.contentOffset.y, 5610, accuracy: 1)
        scroll.bounds.size.height = 700
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(scroll.contentOffset.y, 5300, accuracy: 1)
    }

    func testPendingFirstLayoutDoesNotStealJumpOrUserScroll() async throws {
        let (controller, scroll, _) = makeScrollFixture()
        controller.requestInitialBottom()
        let jump = controller.beginTurnJump()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(scroll.contentOffset.y, 500)
        controller.finishTurnJump(sessionKey: jump.sessionKey, generation: jump.generation)
        scroll.bounds.size.height = 380
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(scroll.contentOffset.y, 500)
        controller.requestInitialBottom()
        controller.configureSession("conv-110")
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(scroll.contentOffset.y, 500)
    }

    func testStatusBarScrollToTopAtBottomDetachesAutoFollowAndKeepsScrollsToTopUnique() {
        let (controller, scrollView, _) = makeScrollFixture(
            viewportHeight: 700,
            contentHeight: 3000,
            initialOffset: 2300
        )
        let nestedHorizontal = UIScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 30))
        nestedHorizontal.scrollsToTop = true
        scrollView.addSubview(nestedHorizontal)
        controller.disableDescendantScrollsToTop(in: scrollView)

        XCTAssertTrue(scrollView.scrollsToTop)
        XCTAssertFalse(nestedHorizontal.scrollsToTop)
        XCTAssertEqual(scrollView.keyboardDismissMode, .onDrag)
        XCTAssertTrue(scrollView.alwaysBounceVertical)
        XCTAssertTrue(controller.stickToBottom)

        // Simulate iOS status-bar tap scrolling upward without tracking/dragging/decelerating flags.
        scrollView.contentOffset = CGPoint(x: 0, y: 2180)
        XCTAssertFalse(controller.stickToBottom)
        XCTAssertFalse(controller.shouldAutoFollow)

        // Subsequent LazyVStack content growth while scrolling toward top must NOT yank back to bottom.
        scrollView.contentSize = CGSize(width: 390, height: 3400)
        XCTAssertEqual(scrollView.contentOffset.y, 2180, accuracy: 0.5)
    }

    func testBottomBounceOverscrollIsNotInterruptedByContentSizeChange() {
        let (controller, scrollView, _) = makeScrollFixture(
            viewportHeight: 700,
            contentHeight: 3000,
            initialOffset: 2300
        )
        var simulated = (tracking: false, dragging: false, decelerating: false)
        controller.interactionStateProvider = { _ in simulated }
        XCTAssertTrue(controller.stickToBottom)

        // Verify bounce detection past both edges.
        scrollView.contentOffset = CGPoint(x: 0, y: -24)
        XCTAssertTrue(controller.isBouncing(scrollView))

        // Simulate fast swipe decelerating into rubber-band overscroll past bottom (y > maxOffset = 2300).
        simulated = (tracking: false, dragging: false, decelerating: true)
        scrollView.contentOffset = CGPoint(x: 0, y: 2345)
        XCTAssertTrue(controller.isBouncing(scrollView))
        XCTAssertEqual(controller.activeWriter, .userInertia)

        #if DEBUG
        controller.clearDebugDiagnostics()
        #endif
        // Streaming content grows beyond the overscroll offset (maxOffset = 2500) during deceleration:
        // controller must not jump to 2500 or emit autoFollow writes while UIKit is bouncing/decelerating.
        scrollView.contentSize = CGSize(width: 390, height: 3200)
        XCTAssertEqual(scrollView.contentOffset.y, 2345, accuracy: 0.5)
        #if DEBUG
        XCTAssertFalse(controller.debugDiagnostics.contains { $0.writer == .autoFollow && $0.event == "auto_follow_size_change" })
        #endif

        // Even after deceleration ends, controller emits no autoFollow write while overscrolled past bottom.
        simulated = (tracking: false, dragging: false, decelerating: false)
        scrollView.contentOffset = CGPoint(x: 0, y: 2545)
        XCTAssertTrue(controller.isBouncing(scrollView))
        #if DEBUG
        controller.clearDebugDiagnostics()
        #endif
        scrollView.contentSize = CGSize(width: 390, height: 3220)
        #if DEBUG
        XCTAssertFalse(controller.debugDiagnostics.contains { $0.writer == .autoFollow && $0.event == "auto_follow_size_change" })
        #endif
    }

    func testStepExpansionCounteractsImmediateBottomShiftWithoutFlashingToBottom() {
        let (controller, scrollView, header) = makeScrollFixture(
            viewportHeight: 700,
            contentHeight: 2000,
            initialOffset: 1300
        )
        let groupId = "turn-7-steps-0"
        let headerId = TurnStepsCollapseGroup.headerScrollId(for: groupId)
        header.frame.origin.y = 1860 // viewport Y = 560
        controller.registerCapsule(groupId, view: header)

        controller.beginExpansion(turnId: "turn-7", groupId: groupId, headerScrollId: headerId)
        // Simulate `.defaultScrollAnchor(.bottom)` shifting offset down when steps grow by 450pt.
        scrollView.contentSize = CGSize(width: 390, height: 2450)
        scrollView.contentOffset = CGPoint(x: 0, y: 1750)

        // Controller synchronously pinned the header back to viewport Y = 560 (offset = 1300).
        XCTAssertEqual(scrollView.contentOffset.y, 1300, accuracy: 0.5)
        XCTAssertEqual(controller.headerViewportY(for: groupId, in: scrollView) ?? -1, 560, accuracy: 0.5)
        XCTAssertFalse(controller.stickToBottom)
    }

    func testPrependEarlierTurnsPreservesTopVisibleTurnAnchorAndBlocksAutoFollow() {
        let (controller, scrollView, _) = makeScrollFixture(
            viewportHeight: 700,
            contentHeight: 2000,
            initialOffset: 80
        )
        let turnView = UIView(frame: CGRect(x: 0, y: 120, width: 390, height: 140))
        scrollView.addSubview(turnView)
        controller.registerTurnAnchor("turn-40", view: turnView)

        let token = controller.beginPrependAnchor(orderedVisibleTurnIds: ["turn-40"])
        XCTAssertEqual(controller.activeWriter, .prependAnchor)
        XCTAssertFalse(controller.stickToBottom)
        XCTAssertFalse(controller.shouldAutoFollow)

        // Simulate 30 earlier turns prepended (1200pt tall), shifting turn-40 downward in content space.
        controller.completePrependAnchor(sessionKey: token.sessionKey, generation: token.generation)
        scrollView.contentSize = CGSize(width: 390, height: 3200)
        turnView.frame.origin.y = 1320
        controller.performPrependCorrectionPass(
            sessionKey: token.sessionKey,
            generation: token.generation,
            isFinal: true,
            scrollToId: nil
        )

        // turn-40 stays at original viewport Y = 40 (120 - 80), so offset shifts to 1280 instead of jumping to bottom (2500).
        XCTAssertEqual(controller.turnViewportY(for: "turn-40", in: scrollView) ?? -1, 40, accuracy: 0.5)
        XCTAssertEqual(scrollView.contentOffset.y, 1280, accuracy: 0.5)
        XCTAssertFalse(controller.stickToBottom)
        XCTAssertEqual(controller.activeWriter, .none)
    }

}
