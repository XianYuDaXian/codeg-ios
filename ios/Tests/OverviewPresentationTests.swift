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
}
