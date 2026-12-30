import XCTest
import UIKit
@testable import Codeg

final class LongConversationTests: XCTestCase {
    func testInterruptedOpenIsScopedToServerAndChat() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = UUID()
        let marker = ChatOpenMarker(server: server, defaults: defaults)
        XCTAssertFalse(marker.interrupted(270))
        let first = marker.begin(270)
        let relaunch = ChatOpenMarker(server: server, defaults: defaults)
        XCTAssertTrue(relaunch.interrupted(270))
        XCTAssertFalse(relaunch.interrupted(271))
        XCTAssertFalse(ChatOpenMarker(server: UUID(), defaults: defaults).interrupted(270))
        let retry = relaunch.begin(270)
        marker.finish(first)
        XCTAssertTrue(relaunch.interrupted(270))
        relaunch.finish(retry)
        XCTAssertFalse(relaunch.interrupted(270))
    }

    func testCollapsedLogKeepsOriginalAndGraphemeBoundaries() {
        let log = String(repeating: "文本👨‍👩‍👧\n", count: 50_000)
        XCTAssertEqual(UserBubbleCollapseLayout.preview(log), String(log.prefix(1024)))
        XCTAssertNil(UserBubbleCollapseLayout.preview("短消息"))
        XCTAssertEqual(log.count, 200_000)
    }

    func testLargeStepGroupPreservesFinalAnswer() async throws {
        var blocks: [ContentBlock] = []
        for i in 0..<3600 {
            blocks.append(.toolUse(id: "t\(i)", name: "shell", inputPreview: "{}", status: nil))
            blocks.append(.toolResult(id: "t\(i)", outputPreview: "ok", isError: false))
        }
        blocks.append(.text("完成"))
        let prepared = await PreparedAssistant.load(blocks)
        let group = try XCTUnwrap(prepared.groups.first)
        guard case .toolGroup(let tools) = group.steps.first?.body,
              case .text(let answer) = group.finalOutputs.last?.body else { return XCTFail("missing content") }
        XCTAssertEqual(tools.count, 3600)
        XCTAssertEqual(tools.last?.output, "ok")
        XCTAssertEqual(answer, "完成")
    }

    func testPhotoDragTracksDistanceInAllDirectionsAndReverses() {
        let bounds = CGSize(width: 390, height: 844)
        let near = PhotoDrag(offset: CGSize(width: 30, height: 40), viewport: bounds)
        XCTAssertFalse(near.shouldClose)
        XCTAssertTrue(near.dismiss(velocity: CGPoint(x: 600, y: 800)))
        XCTAssertFalse(near.dismiss(velocity: CGPoint(x: -600, y: -800)))
        XCTAssertFalse(near.dismiss(velocity: CGPoint(x: -800, y: 600)))
        XCTAssertLessThan(near.scale, 1)
        XCTAssertGreaterThan(near.chrome, 0)
        for offset in [CGSize(width: 150, height: 0), CGSize(width: 0, height: -150), CGSize(width: -90, height: 120)] {
            let far = PhotoDrag(offset: offset, viewport: bounds)
            XCTAssertTrue(far.shouldClose)
            XCTAssertLessThan(far.scale, near.scale)
            XCTAssertEqual(far.chrome, 0)
        }
        let restored = PhotoDrag(offset: .zero, viewport: bounds)
        XCTAssertEqual(restored.scale, 1)
        XCTAssertEqual(restored.chrome, 1)
    }

    func testPhotoDragAnchorKeepsFingerPinnedAndRoutesHorizontalPaging() {
        let bounds = CGSize(width: 390, height: 844)
        let offset = CGSize(width: 48, height: 110)
        let drag = PhotoDrag(offset: offset, viewport: bounds)
        let anchor = CGPoint(x: -90, y: -180)
        let anchored = drag.anchoredTranslation(anchorOffset: anchor)
        // After scaling around center and translating by `anchored`, the grabbed point lands at anchor + offset.
        XCTAssertEqual(anchor.x * drag.scale + anchored.width, anchor.x + offset.width, accuracy: 0.001)
        XCTAssertEqual(anchor.y * drag.scale + anchored.height, anchor.y + offset.height, accuracy: 0.001)

        // Multi-photo galleries yield horizontal swipes to UICollectionView paging.
        XCTAssertFalse(PhotoDrag.shouldBeginDismiss(velocity: CGPoint(x: -600, y: 80), allowsHorizontalPaging: true))
        XCTAssertFalse(PhotoDrag.shouldBeginDismiss(velocity: CGPoint(x: 420, y: -120), allowsHorizontalPaging: true))
        XCTAssertTrue(PhotoDrag.shouldBeginDismiss(velocity: CGPoint(x: 80, y: 420), allowsHorizontalPaging: true))
        XCTAssertTrue(PhotoDrag.shouldBeginDismiss(velocity: CGPoint(x: -60, y: -380), allowsHorizontalPaging: true))

        // Single-photo previews allow dragging in every direction.
        XCTAssertTrue(PhotoDrag.shouldBeginDismiss(velocity: CGPoint(x: 500, y: 0), allowsHorizontalPaging: false))
        XCTAssertFalse(PhotoDrag.shouldBeginDismiss(velocity: .zero, allowsHorizontalPaging: false))

        let clamped = PhotoDrag.springVelocity(
            from: CGPoint(x: 5000, y: -5000),
            currentCenter: CGPoint(x: 195, y: 422),
            targetCenter: CGPoint(x: 205, y: 432)
        )
        XCTAssertEqual(clamped.dx, 10, accuracy: 0.001)
        XCTAssertEqual(clamped.dy, -10, accuracy: 0.001)
    }

    func testOverviewKeyboardLiftClearsComposerOnShortScreens() {
        XCTAssertEqual(OverviewKeyboard.lift(height: 760, overlap: 300, cardHeight: 260), 150)
        XCTAssertEqual(OverviewKeyboard.lift(height: 760, overlap: 0, cardHeight: 260), 0)
        XCTAssertEqual(OverviewKeyboard.lift(height: 760, overlap: 300, cardHeight: 0), 0)
        XCTAssertEqual(OverviewKeyboard.lift(height: 400, overlap: 240, cardHeight: 260), 182)
    }

    func testPhotoAnchorSurvivesKeyboardLayoutUntilNextTap() {
        let origin = PhotoOrigin()
        let aboveKeyboard = CGRect(x: 24, y: 310, width: 56, height: 56)
        let normal = aboveKeyboard.offsetBy(dx: 0, dy: 290)
        origin.frame = aboveKeyboard
        let first = origin.snapshot()
        origin.frame = normal
        XCTAssertEqual(first.frame, aboveKeyboard)
        XCTAssertEqual(origin.snapshot().frame, normal)
    }

    func testPhotoTransitionUsesCoverAndPreservesAspectRatio() {
        let deck = CGRect(x: 130, y: 105, width: 252, height: 184)
        XCTAssertEqual(PhotoGeometry.stackCover(in: deck), CGRect(x: 130, y: 117, width: 196, height: 160))
        let photo = CGSize(width: 1600, height: 800)
        let screen = CGRect(x: 0, y: 0, width: 390, height: 844)
        XCTAssertEqual(PhotoGeometry.fit(photo, in: screen), CGRect(x: 0, y: 324.5, width: 390, height: 195))
        let wideThumb = CGRect(x: 30, y: 150, width: 260, height: 220)
        XCTAssertEqual(PhotoGeometry.fit(photo, in: wideThumb), CGRect(x: 30, y: 195, width: 260, height: 130))
        XCTAssertEqual(PhotoGeometry.fit(.zero, in: wideThumb), .zero)
    }

    func testStackDownsamplesOnlyVisibleCardsAndKeepsOriginal() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 1800, height: 900), format: format).pngData { ctx in
            ctx.fill(CGRect(x: 0, y: 0, width: 1800, height: 900))
        }
        let source = ImagePieceData(id: "1", data: bytes.base64EncodedString())
        let items = [source, ImagePieceData(id: "2", rawData: bytes), source] +
            (4...145).map { ImagePieceData(id: String($0), data: "invalid") }
        XCTAssertEqual(ChatImages.previewItems(items).count, 3)
        let thumbnail = await ChatImages.shared.thumbnail(source)
        XCTAssertEqual(thumbnail?.size.width, 780)
        XCTAssertEqual(thumbnail?.size.height, 390)
        let gallery = await ChatImages.shared.originals(items)
        XCTAssertEqual(gallery?.images.count, 3)
        XCTAssertEqual(gallery?.images.first?.size.width, 1800)
        let invalid = await ChatImages.shared.thumbnail(items.last!)
        XCTAssertNil(invalid)
    }
}
