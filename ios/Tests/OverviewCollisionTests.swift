import XCTest
@testable import Codeg

final class OverviewCollisionTests: XCTestCase {
    private func aligned() -> [String: OverviewPlacement] {
        ["a": .init(center: .zero), "b": .init(center: CGPoint(x: 380, y: 0)),
         "c": .init(center: CGPoint(x: 760, y: 0)), "d": .init(center: CGPoint(x: 0, y: -430))]
    }

    private func check(_ layout: [String: OverviewPlacement]) {
        let inset = -(OverviewPlacement.gap - 0.01)
        for (id, a) in layout {
            for (other, b) in layout where id < other {
                XCTAssertFalse(a.bounds.insetBy(dx: inset, dy: inset).intersects(b.bounds), "\(id) overlaps \(other)")
            }
        }
    }

    func testNewCardsStackVerticallyAroundCustomFrames() {
        let large = OverviewPlacement(center: CGPoint(x: 125, y: 540), scale: 1.6)
        let side = OverviewPlacement(center: CGPoint(x: -580, y: 20))
        var layout = ["large": large, "side": side]
        OverviewCollision.appendMissing(["large", "first", "second", "side", "third"], to: &layout)
        check(layout)
        XCTAssertEqual(layout["large"], large)
        XCTAssertEqual(layout["side"], side)
        XCTAssertEqual(layout["first"]?.center, .zero)
        XCTAssertGreaterThan(layout["second"]!.bounds.minY, large.bounds.maxY)
        XCTAssertGreaterThan(layout["third"]!.center.y, layout["second"]!.center.y)
        XCTAssertEqual(layout["third"]!.center.x, 0)
    }

    func testEachCornerKeepsItsOppositeFixed() {
        let original = OverviewPlacement(center: CGPoint(x: 200, y: -30))
        for x in [CGFloat(-1), 1] {
            for y in [CGFloat(-1), 1] {
                let result = original.resized(x: x, y: y, translation: CGSize(width: x * 100, height: y * 70))
                XCTAssertGreaterThan(result.scale, 1)
                XCTAssertEqual(result.center.x - x * result.bounds.width / 2,
                               original.center.x - x * original.bounds.width / 2, accuracy: 0.001)
                XCTAssertEqual(result.center.y - y * result.bounds.height / 2,
                               original.center.y - y * original.bounds.height / 2, accuracy: 0.001)
            }
        }
    }

    func testFastDragPushesWholeChain() {
        var layout = aligned()
        OverviewCollision.move("a", to: .init(center: CGPoint(x: 1200, y: 0)), in: &layout)
        check(layout)
        XCTAssertGreaterThan(layout["c"]!.center.x, 1900)
        XCTAssertEqual(layout["d"], aligned()["d"])
    }

    func testScalingPushesNeighborsAndShrinkingLeavesThemInPlace() {
        var layout = aligned()
        OverviewCollision.move("a", to: .init(center: .zero, scale: 1.75), in: &layout)
        check(layout)
        let before = layout["b"]
        OverviewCollision.move("a", to: .init(center: .zero, scale: 0.5), in: &layout)
        XCTAssertEqual(layout["b"], before)
        check(layout)
    }

    func testRepeatedDiagonalAndReverseDrags() {
        var layout = aligned()
        for i in 1...100 {
            let center = CGPoint(x: i * 67 % 930 - 500, y: i * 97 % 900 - 450)
            let target = OverviewPlacement(center: center, scale: CGFloat(5 + i % 13) / 10)
            OverviewCollision.move(["a", "b", "c", "d"][i % 4], to: target, in: &layout)
            check(layout)
        }
    }
}
