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

struct PhotoDrag {
    let offset: CGSize
    let threshold: CGFloat
    let distance: CGFloat

    init(offset: CGSize, viewport: CGSize) {
        self.offset = offset
        threshold = min(180, max(96, min(viewport.width, viewport.height) * 0.32))
        distance = hypot(offset.width, offset.height)
    }

    var scale: CGFloat { 1 - 0.48 * distance / (distance + threshold * 1.5) }
    var chrome: CGFloat { max(0, 1 - distance / threshold) }
    var shade: CGFloat { max(0.12, 1 - distance / (threshold * 1.6)) }
    var shouldClose: Bool { distance >= threshold }

    func dismiss(velocity: CGPoint) -> Bool {
        guard distance > 12 else { return false }
        let outward = (offset.width * velocity.x + offset.height * velocity.y) / distance
        return shouldClose || distance + max(0, outward) * 0.12 >= threshold
    }
}

// Each presentation owns its original bounds. Resigning the keyboard can move the live source.
final class PhotoStrip {
    var sources: [UUID: PhotoOrigin] = [:]
    var scroll: ((UUID) -> Void)?
}

final class PhotoOrigin: Identifiable {
    var frame: CGRect = .zero
    var radius: CGFloat = 0
    weak var detail: UIImageView?
    weak var marker: UIView?
    weak var responder: UIView?
    var selectPage: ((UUID) -> Void)?
    var refreshTarget: (() -> Void)?

    func snapshot() -> PhotoOrigin {
        let copy = PhotoOrigin()
        copy.frame = frame
        copy.radius = radius
        copy.marker = marker
        return copy
    }

    @MainActor func capture() -> PhotoOrigin {
        let copy = snapshot()
        if let window = marker?.window {
            copy.responder = window.photoFirstResponder
        }
        return copy
    }

    @MainActor func restoreFocus() {
        guard let responder, responder.window != nil, !responder.isFirstResponder,
              responder.window?.photoFirstResponder == nil else { return }
        responder.becomeFirstResponder()
    }

    static func present(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }
}

private extension UIView {
    var photoFirstResponder: UIView? {
        if isFirstResponder { return self }
        for child in subviews {
            if let found = child.photoFirstResponder { return found }
        }
        return nil
    }
}

private struct PhotoMarker: UIViewRepresentable {
    let origin: PhotoOrigin
    func makeUIView(context: Context) -> UIView { UIView() }
    func updateUIView(_ view: UIView, context: Context) { origin.marker = view }
}

extension EnvironmentValues {
    @Entry var photoOrigin: PhotoOrigin? = nil
    @Entry var photoStrip: PhotoStrip? = nil
}

extension View {
    func photoSource(_ source: PhotoOrigin, radius: CGFloat, fit: CGSize? = nil, stack: Bool = false) -> some View {
        background(PhotoMarker(origin: source).allowsHitTesting(false))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { bounds in
                source.frame = stack ? PhotoGeometry.stackCover(in: bounds) : fit.map { PhotoGeometry.fit($0, in: bounds) } ?? bounds
                source.radius = radius
            }
    }
}

// Interpolate the crop window, not the bitmap's aspect ratio.
private struct PhotoFlight: View, Animatable {
    let image: UIImage
    var rect: CGRect
    var radius: CGFloat
    typealias Pair = AnimatablePair<CGFloat, CGFloat>
    var animatableData: AnimatablePair<AnimatablePair<Pair, Pair>, CGFloat> {
        get { .init(.init(.init(rect.midX, rect.midY), .init(rect.width, rect.height)), radius) }
        set {
            let center = newValue.first.first, size = newValue.first.second
            rect = CGRect(x: center.first - size.first / 2, y: center.second - size.second / 2,
                          width: size.first, height: size.second)
            radius = newValue.second
        }
    }
    var body: some View {
        Image(uiImage: image).resizable().scaledToFill()
            .frame(width: max(1, rect.width), height: max(1, rect.height))
            .clipShape(RoundedRectangle(cornerRadius: max(0, radius), style: .continuous))
            .position(x: rect.midX, y: rect.midY)
    }
}

struct PhotoZoomStage<Detail: View, Controls: View>: View {
    let image: UIImage
    let onClose: () -> Void
    @ViewBuilder let detail: (@escaping (CGSize, CGPoint?) -> Void) -> Detail
    @ViewBuilder let controls: (@escaping () -> Void) -> Controls
    @Environment(\.photoOrigin) private var origin
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var expanded = false
    @State private var interactive = false
    @State private var closing = false
    @State private var zoomedFrame: CGRect?
    @State private var translation = CGSize.zero
    @State private var backgroundVisible = false
    @State private var toolsVisible = false
    @State private var landed = false

    var body: some View {
        ZStack {
            GeometryReader { geometry in
                let screen = geometry.frame(in: .global)
                let source = origin?.frame ?? .zero
                let zoom = !reduced && !source.isEmpty && screen.intersects(source)
                let target = zoomedFrame ?? PhotoGeometry.fit(image.size, in: screen)
                let frame = expanded || !zoom ? target : source
                let drag = PhotoDrag(offset: translation, viewport: screen.size)
                Color.black.opacity(backgroundVisible ? drag.shade : 0)
                detail { offset, velocity in
                    update(offset, velocity: velocity, size: screen.size)
                }
                .frame(width: screen.width, height: screen.height)
                .scaleEffect(reduced ? 1 : drag.scale)
                .offset(reduced ? .zero : translation)
                .opacity(interactive ? 1 : 0)
                .allowsHitTesting(interactive && !closing)
                if !interactive {
                    PhotoFlight(image: image, rect: frame.offsetBy(dx: -screen.minX, dy: -screen.minY),
                                radius: expanded ? 0 : origin?.radius ?? 0)
                        .opacity(!landed && (zoom || expanded) ? 1 : 0)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .ignoresSafeArea()
            GeometryReader { geometry in
                let drag = PhotoDrag(offset: translation, viewport: geometry.size)
                controls(close)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(toolsVisible ? drag.chrome : 0)
                    .allowsHitTesting(interactive && translation == .zero && !closing)
                    .accessibilityHidden(!interactive || closing)
            }
        }
        .ignoresSafeArea(.keyboard)
        .presentationBackground(.clear)
        .interactiveDismissDisabled()
        .onDisappear { if closing { origin?.restoreFocus() } }
        .accessibilityAction(.escape) { close() }
        .onAppear {
            DispatchQueue.main.async {
                guard !expanded, !closing else { return }
                withAnimation(.easeOut(duration: reduced ? 0.14 : 0.28)) { backgroundVisible = true }
                withAnimation(reduced ? .linear(duration: 0.14) : .spring(duration: 0.38, bounce: 0.08), completionCriteria: .removed) {
                    expanded = true
                } completion: {
                    if !closing { interactive = true }
                }
                withAnimation(.easeOut(duration: 0.2).delay(reduced ? 0 : 0.18)) { toolsVisible = true }
            }
        }
    }

    private func update(_ offset: CGSize, velocity: CGPoint?, size: CGSize) {
        guard interactive, !closing else { return }
        guard let velocity else { translation = offset; return }
        if PhotoDrag(offset: offset, viewport: size).dismiss(velocity: velocity) {
            close()
        } else {
            withAnimation(reduced ? .linear(duration: 0.12) : .spring(duration: 0.34, bounce: 0.12)) {
                translation = .zero
            }
        }
    }

    private func close() {
        guard interactive, !closing else { return }
        closing = true
        origin?.refreshTarget?()
        if let view = origin?.detail, view.window != nil, view.image === image {
            zoomedFrame = view.convert(PhotoGeometry.fit(image.size, in: view.bounds), to: nil)
        }
        interactive = false
        withAnimation(.easeOut(duration: 0.12)) { toolsVisible = false }
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: reduced ? 0.14 : 0.34)) { backgroundVisible = false }
            withAnimation(reduced ? .linear(duration: 0.14) : .spring(duration: 0.30, bounce: 0.02), completionCriteria: .removed) {
                expanded = false
            } completion: {
                withAnimation(.linear(duration: 0.08), completionCriteria: .removed) {
                    landed = true
                } completion: {
                    PhotoOrigin.present(onClose)
                    DispatchQueue.main.async { origin?.restoreFocus() }
                }
            }
        }
    }
}
