import Foundation

struct OverviewPan {
    // Re-cull only after crossing a tile boundary. The rest is a layer translation.
    static let stride: CGFloat = 144
    static let overscan: CGFloat = stride + 48
    static let minZoom: CGFloat = 0.25
    static let fitMinZoom: CGFloat = 0.05
    static let maxZoom: CGFloat = 2

    static func scale(_ zoom: CGFloat, _ amount: CGFloat) -> CGFloat {
        min(maxZoom, max(min(zoom, minZoom), zoom * amount))
    }

    // Rebase at eighth-octaves so the preloaded border covers pinch-out, even on iPad.
    static func zoomBucket(_ zoom: CGFloat, _ amount: CGFloat) -> CGFloat {
        let relative = scale(zoom, amount) / zoom
        return pow(2, (log2(relative) * 8).rounded() / 8)
    }

    static func bucket(_ delta: CGSize) -> CGSize {
        CGSize(width: (delta.width / stride).rounded(.towardZero) * stride,
               height: (delta.height / stride).rounded(.towardZero) * stride)
    }
}

struct OverviewViewportFit: Equatable {
    let zoom: CGFloat
    let pan: CGSize

    /// Computes canvas `zoom` and `pan` so every card fits completely inside `viewport`
    /// while preserving each card's original center and relative scale.
    static func compute(
        placements: [OverviewPlacement],
        viewport: CGSize,
        topInset: CGFloat = 58,
        horizontalInset: CGFloat = 14,
        bottomInset: CGFloat = 20,
        maxZoom: CGFloat = 1
    ) -> Self? {
        guard !placements.isEmpty, viewport.width > 1, viewport.height > 1 else { return nil }
        var union = placements[0].bounds
        for place in placements.dropFirst() {
            union = union.union(place.bounds)
        }
        guard union.width > 0, union.height > 0 else { return nil }
        let availW = max(1, viewport.width - horizontalInset * 2)
        let availH = max(1, viewport.height - topInset - bottomInset)
        let rawFit = min(availW / union.width, availH / union.height)
        let targetZoom = min(maxZoom, max(OverviewPan.fitMinZoom, rawFit))
        let targetMidY = topInset + availH / 2
        let panX = -union.midX * targetZoom
        let panY = (targetMidY - viewport.height / 2) - union.midY * targetZoom
        return Self(zoom: targetZoom, pan: CGSize(width: panX, height: panY))
    }
}

struct OverviewPreviewState: Equatable {
    private(set) var selected: String?
    private(set) var mounted: String?

    mutating func open(_ id: String) { selected = id }
    mutating func close() { selected = nil }
    mutating func settle(_ id: String?) {
        guard selected == id else { return }
        mounted = id
    }
    mutating func retain(_ keys: Set<String>) {
        if let selected, !keys.contains(selected) { self.selected = nil }
        if let mounted, !keys.contains(mounted) { self.mounted = nil }
    }
}

struct OverviewPreferences: Equatable, Codable {
    static let storageKey = "codeg.overview.settings.v1"
    var cardPercent = 100
    var fontSize = 13
    var characterLimit = 40
    var summaryLines = 5
    var gripOpacity = 50
    var showGrid = true

    var scale: CGFloat { CGFloat(cardPercent) / 100 }
    var font: CGFloat { CGFloat(fontSize) }
    var rowHeight: CGFloat { font + 7 }

    func limited(_ text: String, tail: Bool = false) -> String {
        String(tail ? text.suffix(characterLimit) : text.prefix(characterLimit))
    }

    static func load(_ data: Data) -> Self {
        guard let value = try? JSONDecoder().decode(Self.self, from: data),
              (65...150).contains(value.cardPercent), (11...19).contains(value.fontSize),
              (8...80).contains(value.characterLimit), (1...8).contains(value.summaryLines),
              (15...90).contains(value.gripOpacity) else { return Self() }
        return value
    }
}
