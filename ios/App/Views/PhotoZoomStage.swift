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

    /// Keeps the initial touch point anchored under the finger while scaling around center.
    func anchoredTranslation(anchorOffset: CGPoint) -> CGSize {
        let factor = 1 - scale
        return CGSize(
            width: offset.width + anchorOffset.x * factor,
            height: offset.height + anchorOffset.y * factor
        )
    }

    /// Routes horizontal swipes to native paging when multiple images are present.
    static func shouldBeginDismiss(velocity: CGPoint, allowsHorizontalPaging: Bool) -> Bool {
        if !allowsHorizontalPaging {
            return hypot(velocity.x, velocity.y) > 0
        }
        return abs(velocity.y) > abs(velocity.x) * 0.85
    }

    /// Maps gesture release velocity into UIKit spring initial velocity without overshoot spikes.
    static func springVelocity(from velocity: CGPoint, currentCenter: CGPoint, targetCenter: CGPoint) -> CGVector {
        let dx = targetCenter.x - currentCenter.x
        let dy = targetCenter.y - currentCenter.y
        let vx = abs(dx) > 4 ? min(10, max(-10, velocity.x / dx)) : 0
        let vy = abs(dy) > 4 ? min(10, max(-10, velocity.y / dy)) : 0
        return CGVector(dx: vx, dy: vy)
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
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { origin.marker = view }
}

// MARK: - Non-Blocking Passthrough Overlay Window

final class PhotoOverlayWindow: UIWindow {
    var acceptsTouches = true

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard acceptsTouches else { return nil }
        return super.hitTest(point, with: event)
    }
}

@MainActor
final class PhotoOverlaySession {
    enum State {
        case active
        case dismissing
        case finished
    }

    let id: AnyHashable
    let window: PhotoOverlayWindow
    weak var hostWindow: UIWindow?
    private(set) var state: State = .active
    var onDismissedExternally: (() -> Void)?
    var onReleaseBinding: (() -> Void)?
    private var origin: PhotoOrigin?

    init(id: AnyHashable, window: PhotoOverlayWindow, hostWindow: UIWindow?) {
        self.id = id
        self.window = window
        self.hostWindow = hostWindow
    }

    func attachOrigin(_ origin: PhotoOrigin?) {
        self.origin = origin
    }

    /// Immediately passes all touches through to the underlying page while the return flight runs.
    func beginDismissFlight() {
        guard state == .active else { return }
        state = .dismissing
        releaseWindowInteraction()
        origin?.restoreFocus()
        PhotoOverlayManager.shared.trackReturning(self)
        let release = onReleaseBinding
        onReleaseBinding = nil
        release?()
    }

    func finishDismissFlight() {
        guard state != .finished else { return }
        state = .finished
        releaseWindowInteraction()
        window.isHidden = true
        window.rootViewController = nil
        PhotoOverlayManager.shared.removeReturning(self)
    }

    /// Called when SwiftUI clears the selection externally (for example after deleting the active draft photo).
    func dismissExternally(animated: Bool) {
        guard state == .active else { return }
        state = .dismissing
        releaseWindowInteraction()
        origin?.restoreFocus()
        onReleaseBinding = nil
        if animated {
            PhotoOverlayManager.shared.trackReturning(self)
            UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.window.alpha = 0
            } completion: { _ in
                self.finishDismissFlight()
            }
        } else {
            finishDismissFlight()
        }
    }

    private func releaseWindowInteraction() {
        window.acceptsTouches = false
        window.isUserInteractionEnabled = false
        window.accessibilityElementsHidden = true
        if window.isKeyWindow {
            hostWindow?.makeKey()
        }
    }
}

@MainActor
final class PhotoOverlayManager {
    static let shared = PhotoOverlayManager()
    private var returning: [ObjectIdentifier: PhotoOverlaySession] = [:]

    func cancelReturningFlights() {
        let active = Array(returning.values)
        returning.removeAll()
        for session in active {
            session.finishDismissFlight()
        }
    }

    func trackReturning(_ session: PhotoOverlaySession) {
        returning[ObjectIdentifier(session)] = session
    }

    func removeReturning(_ session: PhotoOverlaySession) {
        returning[ObjectIdentifier(session)] = nil
    }
}

private final class PhotoOverlayAnchorView: UIView {
    var onWindowReady: ((UIWindow) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let window {
            onWindowReady?(window)
        }
    }
}

private struct PhotoOverlayHost<Item: Identifiable, OverlayContent: View>: UIViewRepresentable {
    @Binding var item: Item?
    let content: (Item) -> OverlayContent
    let palette: CodegPalette
    let colorScheme: ColorScheme
    let reduceMotion: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = PhotoOverlayAnchorView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        let coordinator = context.coordinator
        view.onWindowReady = { [weak coordinator] window in
            coordinator?.hostWindow = window
            coordinator?.syncIfPending()
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let coordinator = context.coordinator
        if let window = uiView.window {
            coordinator.hostWindow = window
        }
        coordinator.sync(
            item: item,
            clearBinding: {
                if item != nil {
                    PhotoOrigin.present { item = nil }
                }
            },
            build: content,
            palette: palette,
            colorScheme: colorScheme,
            reduceMotion: reduceMotion
        )
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    @MainActor
    final class Coordinator {
        weak var hostWindow: UIWindow?
        private var session: PhotoOverlaySession?
        private var pendingPresent: (() -> Void)?

        func syncIfPending() {
            guard hostWindow != nil, let pending = pendingPresent else { return }
            pendingPresent = nil
            pending()
        }

        func sync(
            item: Item?,
            clearBinding: @escaping () -> Void,
            build: @escaping (Item) -> OverlayContent,
            palette: CodegPalette,
            colorScheme: ColorScheme,
            reduceMotion: Bool
        ) {
            guard let item else {
                pendingPresent = nil
                if let current = session {
                    session = nil
                    if current.state == .active {
                        current.dismissExternally(animated: true)
                    }
                }
                return
            }

            let targetID = AnyHashable(item.id)
            if let current = session, current.id == targetID, current.state == .active {
                if let hosting = current.window.rootViewController as? UIHostingController<AnyView> {
                    hosting.rootView = makeRootView(
                        item: item,
                        session: current,
                        build: build,
                        palette: palette,
                        colorScheme: colorScheme,
                        reduceMotion: reduceMotion
                    )
                }
                return
            }

            let presentAction = { [weak self] in
                self?.present(
                    item: item,
                    targetID: targetID,
                    clearBinding: clearBinding,
                    build: build,
                    palette: palette,
                    colorScheme: colorScheme,
                    reduceMotion: reduceMotion
                )
            }

            if hostWindow == nil {
                pendingPresent = presentAction
                return
            }
            pendingPresent = nil
            presentAction()
        }

        private func present(
            item: Item,
            targetID: AnyHashable,
            clearBinding: @escaping () -> Void,
            build: (Item) -> OverlayContent,
            palette: CodegPalette,
            colorScheme: ColorScheme,
            reduceMotion: Bool
        ) {
            guard let hostWindow, let scene = hostWindow.windowScene else { return }

            if let previous = session {
                session = nil
                previous.finishDismissFlight()
            }
            PhotoOverlayManager.shared.cancelReturningFlights()

            hostWindow.endEditing(true)

            let overlayWindow = PhotoOverlayWindow(windowScene: scene)
            overlayWindow.frame = hostWindow.bounds
            overlayWindow.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 1)
            overlayWindow.backgroundColor = .clear
            overlayWindow.isOpaque = false
            overlayWindow.acceptsTouches = true

            let newSession = PhotoOverlaySession(id: targetID, window: overlayWindow, hostWindow: hostWindow)
            newSession.onReleaseBinding = { [weak self, weak newSession] in
                if let self, let newSession, self.session === newSession {
                    self.session = nil
                }
                clearBinding()
            }

            let root = makeRootView(
                item: item,
                session: newSession,
                build: build,
                palette: palette,
                colorScheme: colorScheme,
                reduceMotion: reduceMotion
            )
            let hosting = UIHostingController(rootView: root)
            hosting.view.backgroundColor = .clear
            hosting.view.isOpaque = false
            overlayWindow.rootViewController = hosting
            overlayWindow.makeKeyAndVisible()

            session = newSession
        }

        private func makeRootView(
            item: Item,
            session: PhotoOverlaySession,
            build: (Item) -> OverlayContent,
            palette: CodegPalette,
            colorScheme: ColorScheme,
            reduceMotion: Bool
        ) -> AnyView {
            AnyView(
                build(item)
                    .environment(\.photoOverlaySession, session)
                    .environment(\.codegPalette, palette)
                    .environment(\.colorScheme, colorScheme)
                    .environment(\.accessibilityReduceMotion, reduceMotion)
            )
        }

        func teardown() {
            pendingPresent = nil
            if let current = session {
                session = nil
                current.dismissExternally(animated: false)
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var photoOrigin: PhotoOrigin? = nil
    @Entry var photoStrip: PhotoStrip? = nil
    @Entry var photoOverlaySession: PhotoOverlaySession? = nil
}

extension View {
    func photoSource(_ source: PhotoOrigin, radius: CGFloat, fit: CGSize? = nil, stack: Bool = false) -> some View {
        background(PhotoMarker(origin: source).allowsHitTesting(false))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { bounds in
                source.frame = stack ? PhotoGeometry.stackCover(in: bounds) : fit.map { PhotoGeometry.fit($0, in: bounds) } ?? bounds
                source.radius = radius
            }
    }

    func photoOverlay<Item: Identifiable, Content: View>(
        item: Binding<Item?>,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        modifier(PhotoOverlayModifier(item: item, overlayContent: content))
    }
}

private struct PhotoOverlayModifier<Item: Identifiable, OverlayContent: View>: ViewModifier {
    @Binding var item: Item?
    let overlayContent: (Item) -> OverlayContent
    @Environment(\.codegPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.background(
            PhotoOverlayHost(
                item: $item,
                content: overlayContent,
                palette: palette,
                colorScheme: colorScheme,
                reduceMotion: reduceMotion
            )
            .allowsHitTesting(false)
        )
    }
}