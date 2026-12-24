import Foundation

struct OverviewPlacement: Equatable {
    static let card = CGSize(width: 348, height: 260)
    static let gap: CGFloat = 18
    var center: CGPoint
    var scale: CGFloat = 1

    // Project the drag onto the diagonal, keeping the opposite corner stationary.
    func resized(x: CGFloat, y: CGFloat, translation: CGSize) -> Self {
        let w = Self.card.width, h = Self.card.height
        let change = (translation.width * x * w + translation.height * y * h) / (w * w + h * h)
        let next = min(1.75, max(0.45, scale + change))
        let delta = (next - scale) / 2
        return Self(center: CGPoint(x: center.x + x * delta * w, y: center.y + y * delta * h), scale: next)
    }

    var bounds: CGRect {
        let width = Self.card.width * scale, height = Self.card.height * scale
        return CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
    }
}

enum OverviewCollision {
    static func appendMissing(_ keys: [String], to layout: inout [String: OverviewPlacement], scale: CGFloat = 1) {
        let gap = OverviewPlacement.gap
        let half = OverviewPlacement.card.height * scale / 2
        var y: CGFloat = 0
        let occupied = layout.values.map(\.bounds).sorted { $0.minY < $1.minY }
        for key in keys where layout[key] == nil {
            for rect in occupied {
                let candidate = OverviewPlacement(center: CGPoint(x: 0, y: y), scale: scale)
                if candidate.bounds.insetBy(dx: -gap + 0.001, dy: -gap + 0.001).intersects(rect) {
                    y = rect.maxY + gap + half
                }
            }
            layout[key] = OverviewPlacement(center: CGPoint(x: 0, y: y), scale: scale)
            y += 2 * half + gap
        }
    }

    // Sweep each axis in the original spatial order. A fast drag cannot tunnel through
    // a neighbor, and each displaced card only pushes cards farther along that axis.
    static func move(_ key: String, to target: OverviewPlacement, in layout: inout [String: OverviewPlacement]) {
        guard let old = layout[key] else { return }
        let delta = max(abs(target.center.x - old.center.x), abs(target.center.y - old.center.y))
        let steps = max(1, Int(ceil(delta / 64)))
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let next = OverviewPlacement(center: CGPoint(x: old.center.x + (target.center.x - old.center.x) * t,
                                                         y: old.center.y + (target.center.y - old.center.y) * t),
                                         scale: old.scale + (target.scale - old.scale) * t)
            guard let current = layout[key] else { return }
            let before = current.bounds, after = next.bounds
            layout[key] = next
            if after.maxX > before.maxX { sweep(key, edge: before.maxX, horizontal: true, sign: 1, cross: before, in: &layout) }
            if after.minX < before.minX { sweep(key, edge: -before.minX, horizontal: true, sign: -1, cross: before, in: &layout) }
            if after.maxY > before.maxY { sweep(key, edge: before.maxY, horizontal: false, sign: 1, cross: after, in: &layout) }
            if after.minY < before.minY { sweep(key, edge: -before.minY, horizontal: false, sign: -1, cross: after, in: &layout) }
        }
    }

    private static func sweep(_ key: String, edge: CGFloat, horizontal: Bool, sign: CGFloat,
                              cross: CGRect, in layout: inout [String: OverviewPlacement]) {
        func near(_ r: CGRect) -> CGFloat {
            if horizontal { return sign > 0 ? r.minX : -r.maxX }
            return sign > 0 ? r.minY : -r.maxY
        }
        func far(_ r: CGRect) -> CGFloat { near(r) + (horizontal ? r.width : r.height) }
        func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
            let gap = OverviewPlacement.gap - 0.001
            if horizontal { return a.minY < b.maxY + gap && b.minY < a.maxY + gap }
            return a.minX < b.maxX + gap && b.minX < a.maxX + gap
        }
        guard let source = layout[key] else { return }
        var pushed = [(cross, far(source.bounds))]
        let ahead = layout.filter { $0.key != key && near($0.value.bounds) >= edge - 0.001 }
            .sorted { near($0.value.bounds) < near($1.value.bounds) }
        for (id, var place) in ahead {
            let rect = place.bounds
            var shift: CGFloat = 0
            for (band, limit) in pushed where overlaps(band, rect) {
                shift = max(shift, limit + OverviewPlacement.gap - near(rect))
            }
            guard shift > 0.001 else { continue }
            if horizontal { place.center.x += sign * shift } else { place.center.y += sign * shift }
            layout[id] = place
            pushed.append((place.bounds, far(place.bounds)))
        }
    }
}
