import XCTest
@testable import Codeg

final class OverviewPresentationTests: XCTestCase {
    func testPanCullsInBucketsAndKeepsViewportCovered() {
        var buckets = Set<Int>()
        for i in -1000...1000 {
            let delta = CGSize(width: i, height: -i)
            let shift = OverviewPan.bucket(delta)
            buckets.insert(Int(shift.width))
            XCTAssertLessThan(abs(delta.width - shift.width), OverviewPan.overscan)
            XCTAssertLessThan(abs(delta.height - shift.height), OverviewPan.overscan)
        }
        XCTAssertEqual(buckets.count, 13)
    }

    func testPinchTransformMatchesCommittedScale() {
        for base in [CGFloat(0.25), 0.9, 1.5, 2] {
            var buckets = Set<CGFloat>()
            for i in 1...400 {
                let amount = CGFloat(i) / 100
                let bucket = OverviewPan.zoomBucket(base, amount)
                let committed = OverviewPan.scale(base, amount)
                let residual = committed / OverviewPan.scale(base, bucket)
                XCTAssertTrue((0.95...1.05).contains(residual))
                buckets.insert(bucket)
            }
            XCTAssertLessThanOrEqual(buckets.count, 26)
        }
    }

    func testReopenAndStaleTransition() {
        var state = OverviewPreviewState()
        state.open("a")
        XCTAssertNil(state.mounted)
        state.settle("a")
        state.close()
        XCTAssertEqual(state.mounted, "a")
        state.open("a")
        state.settle(nil)
        XCTAssertEqual(state.mounted, state.selected)
        state.close()
        state.open("b")
        state.settle("a")
        XCTAssertNotEqual(state.selected, state.mounted)
        state.settle("b")
        XCTAssertEqual(state.mounted, "b")
        state.retain(["a"])
        XCTAssertNil(state.selected)
        XCTAssertNil(state.mounted)
    }

    func testDefaultsPersistAndNewCardsRespectOldFrames() throws {
        let settings = OverviewPreferences(cardPercent: 145, fontSize: 17, characterLimit: 24, summaryLines: 2, gripOpacity: 65, showGrid: false)
        XCTAssertEqual(OverviewPreferences.load(try JSONEncoder().encode(settings)), settings)
        XCTAssertEqual(OverviewPreferences.load(Data()), OverviewPreferences())
        let sample = String(repeating: "👋🏾", count: 24) + "终"
        XCTAssertEqual(settings.limited(sample).count, 24)
        XCTAssertTrue(settings.limited(sample, tail: true).hasSuffix("终"))
        let old = OverviewPlacement(center: .zero, scale: 0.8)
        var layout = ["a": old]
        OverviewCollision.appendMissing(["a", "b", "c"], to: &layout, scale: settings.scale)
        XCTAssertEqual(layout["a"], old)
        XCTAssertEqual(layout["b"]?.scale, 1.45)
        XCTAssertGreaterThan(layout["b"]!.bounds.minY, old.bounds.maxY)
        XCTAssertGreaterThan(layout["c"]!.bounds.minY, layout["b"]!.bounds.maxY)
    }

    func testCloseBeforeMountAndIdleEviction() {
        var state = OverviewPreviewState()
        state.open("a")
        state.close()
        state.settle("a")
        XCTAssertNil(state.mounted)
        state.open("b")
        state.settle("b")
        state.close()
        state.settle(nil)
        XCTAssertNil(state.mounted)
    }

    func testViewportFitPreservesCardLayoutAndShowsAllCardsInsideViewport() throws {
        let viewport = CGSize(width: 390, height: 760)
        let placements = [
            OverviewPlacement(center: CGPoint(x: -520, y: -320), scale: 1.4),
            OverviewPlacement(center: CGPoint(x: 460, y: 120), scale: 0.7),
            OverviewPlacement(center: CGPoint(x: 40, y: 980), scale: 1.0),
        ]
        let fit = try XCTUnwrap(OverviewViewportFit.compute(placements: placements, viewport: viewport))
        XCTAssertGreaterThanOrEqual(fit.zoom, OverviewPan.fitMinZoom)
        XCTAssertLessThanOrEqual(fit.zoom, 1)

        let topInset: CGFloat = 58
        let horizontalInset: CGFloat = 14
        let bottomInset: CGFloat = 20
        let safeRect = CGRect(
            x: horizontalInset,
            y: topInset,
            width: viewport.width - horizontalInset * 2,
            height: viewport.height - topInset - bottomInset
        )

        for place in placements {
            let w = OverviewPlacement.card.width * place.scale * fit.zoom
            let h = OverviewPlacement.card.height * place.scale * fit.zoom
            let cx = viewport.width / 2 + place.center.x * fit.zoom + fit.pan.width
            let cy = viewport.height / 2 + place.center.y * fit.zoom + fit.pan.height
            let projected = CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
            XCTAssertGreaterThanOrEqual(projected.minX, safeRect.minX - 0.5)
            XCTAssertLessThanOrEqual(projected.maxX, safeRect.maxX + 0.5)
            XCTAssertGreaterThanOrEqual(projected.minY, safeRect.minY - 0.5)
            XCTAssertLessThanOrEqual(projected.maxY, safeRect.maxY + 0.5)
        }

        // Far-spread cards can zoom below the default 0.25 pinch floor and still pan/pinch smoothly.
        let spread = [
            OverviewPlacement(center: CGPoint(x: -1800, y: 0), scale: 1),
            OverviewPlacement(center: CGPoint(x: 1800, y: 0), scale: 1),
        ]
        let spreadFit = try XCTUnwrap(OverviewViewportFit.compute(placements: spread, viewport: viewport))
        XCTAssertLessThan(spreadFit.zoom, OverviewPan.minZoom)
        XCTAssertEqual(OverviewPan.scale(spreadFit.zoom, 1), spreadFit.zoom, accuracy: 0.0001)
    }

    func testOverviewCardAnchorShiftsBothCoordinateSpacesOnKeyboardDismiss() {
        let anchor = OverviewCardAnchor(
            pageFrame: CGRect(x: 27, y: 120, width: 336, height: 412),
            globalFrame: CGRect(x: 27, y: 179, width: 336, height: 412),
            cornerRadius: 23
        )
        let resting = anchor.shiftedY(150)
        XCTAssertEqual(resting.pageFrame, CGRect(x: 27, y: 270, width: 336, height: 412))
        XCTAssertEqual(resting.globalFrame, CGRect(x: 27, y: 329, width: 336, height: 412))
        XCTAssertEqual(resting.cornerRadius, 23)
    }
}
