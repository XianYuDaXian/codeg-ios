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
