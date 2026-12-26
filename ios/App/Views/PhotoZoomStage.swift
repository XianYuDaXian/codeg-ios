import SwiftUI
import UIKit

enum PhotoGeometry {
    static func fit(_ size: CGSize, in bounds: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0, !bounds.isEmpty else { return .zero }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let width = size.width * scale, height = size.height * scale
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    static func stackCover(in deck: CGRect) -> CGRect {
        CGRect(x: deck.minX, y: deck.midY - PhotoStackCardMetrics.cardHeight / 2,
               width: PhotoStackCardMetrics.cardWidth, height: PhotoStackCardMetrics.cardHeight)
    }
}

// Keep geometry out of published state: scrolling the transcript must not redraw every photo.
final class PhotoOrigin {
    var frame: CGRect = .zero
    var radius: CGFloat = 0
    weak var detail: UIImageView?

    static func present(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }
}

extension EnvironmentValues {
    @Entry var photoOrigin: PhotoOrigin? = nil
}

extension View {
    func photoSource(_ source: PhotoOrigin, radius: CGFloat, fit: CGSize? = nil, stack: Bool = false) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { bounds in
            source.frame = stack ? PhotoGeometry.stackCover(in: bounds) : fit.map { PhotoGeometry.fit($0, in: bounds) } ?? bounds
            source.radius = radius
        }
    }
}

/// The cover stays transparent while one clipped image travels between the two visible frames.
struct PhotoZoomStage<Detail: View>: View {
    let image: UIImage
    let onClose: () -> Void
    @ViewBuilder let detail: (@escaping () -> Void) -> Detail
    @Environment(\.photoOrigin) private var origin
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var expanded = false
    @State private var interactive = false
    @State private var closing = false
    @State private var zoomedFrame: CGRect?

    var body: some View {
        ZStack {
            detail(close)
                .opacity(interactive ? 1 : 0)
                .allowsHitTesting(interactive)
            GeometryReader { geometry in
                let screen = geometry.frame(in: .global)
                let source = origin?.frame ?? .zero
                let zoom = !reduced && !source.isEmpty && screen.intersects(source)
                let target = zoomedFrame ?? PhotoGeometry.fit(image.size, in: screen)
                let frame = expanded || !zoom ? target : source
                Color.black.opacity(expanded ? 1 : 0)
                Image(uiImage: image)
                    .resizable().scaledToFill()
                    .frame(width: frame.width, height: frame.height)
                    .clipShape(RoundedRectangle(cornerRadius: expanded ? 0 : origin?.radius ?? 0, style: .continuous))
                    .position(x: frame.midX - screen.minX, y: frame.midY - screen.minY)
                    .opacity(zoom || expanded ? 1 : 0)
            }
            .ignoresSafeArea().opacity(interactive ? 0 : 1)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        .presentationBackground(.clear)
        .accessibilityAction(.escape) { close() }
        .onAppear {
            // Start after the cover's nonanimated presentation transaction.
            DispatchQueue.main.async {
                guard !expanded, !closing else { return }
                withAnimation(.easeOut(duration: reduced ? 0.14 : 0.32), completionCriteria: .removed) {
                    expanded = true
                } completion: {
                    if !closing { interactive = true }
                }
            }
        }
    }

    private func close() {
        guard !closing else { return }
        closing = true
        if let view = origin?.detail, view.window != nil, view.image === image {
            let fitted = PhotoGeometry.fit(image.size, in: view.bounds)
            zoomedFrame = view.convert(fitted, to: nil)
        }
        interactive = false
        // Lay out the current pinch/drag position before animating it back to the thumbnail.
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: reduced ? 0.12 : 0.26), completionCriteria: .removed) {
                expanded = false
            } completion: {
                PhotoOrigin.present(onClose)
            }
        }
    }
}
