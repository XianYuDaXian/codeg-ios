import SwiftUI
import UIKit

struct OverviewCardAnchor: Equatable {
    let pageFrame: CGRect
    let globalFrame: CGRect
    let cornerRadius: CGFloat

    static let zero = OverviewCardAnchor(pageFrame: .zero, globalFrame: .zero, cornerRadius: 0)

    func shiftedY(_ dy: CGFloat) -> OverviewCardAnchor {
        OverviewCardAnchor(
            pageFrame: pageFrame.offsetBy(dx: 0, dy: dy),
            globalFrame: globalFrame.offsetBy(dx: 0, dy: dy),
            cornerRadius: cornerRadius
        )
    }
}

@MainActor
enum OverviewSnapshot {
    static func activeWindow() -> UIWindow? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first(where: { !$0.isHidden })
    }

    /// Captures the already-rendered on-screen card (including L-grips, border, and exact font size)
    /// directly from the compositor framebuffer without re-running SwiftUI layout.
    static func captureTile(globalFrame: CGRect, from window: UIWindow? = nil) -> UIView? {
        guard let targetWindow = window ?? activeWindow(), !globalFrame.isEmpty else { return nil }
        let rectInWindow = targetWindow.convert(globalFrame, from: nil)
        guard rectInWindow.width >= 1, rectInWindow.height >= 1 else { return nil }
        return targetWindow.resizableSnapshotView(from: rectInWindow, afterScreenUpdates: false, withCapInsets: .zero)
    }
}

/// Drives Overview card open/drag/close in UIKit using frozen GPU snapshots so fast streaming output
/// never causes layout stalls, L-grips stay continuous, and dismissing releases the board immediately.
struct OverviewZoomOverlay<Detail: View>: UIViewControllerRepresentable {
    let flightID: UUID
    let flightKey: String
    let sourceAnchor: OverviewCardAnchor
    let returnAnchor: OverviewCardAnchor
    let tileSnapshot: UIView?
    let detailReady: Bool
    let dismissRequestCount: Int
    let reduceMotion: Bool
    let cardBackground: UIColor
    let pageBackground: UIColor
    let scrollTarget: OverviewScrollTarget
    let onDismissBegin: (String) -> Void
    let onDismissFinish: (String) -> Void
    @ViewBuilder let detail: () -> Detail

    func makeUIViewController(context: Context) -> OverviewZoomOverlayController<Detail> {
        OverviewZoomOverlayController(
            flightID: flightID,
            flightKey: flightKey,
            sourceAnchor: sourceAnchor,
            returnAnchor: returnAnchor,
            tileSnapshot: tileSnapshot,
            initialDismissRequestCount: dismissRequestCount,
            reduceMotion: reduceMotion,
            cardBackground: cardBackground,
            pageBackground: pageBackground,
            scrollTarget: scrollTarget,
            onDismissBegin: onDismissBegin,
            onDismissFinish: onDismissFinish
        )
    }

    func updateUIViewController(_ controller: OverviewZoomOverlayController<Detail>, context: Context) {
        controller.update(
            flightID: flightID,
            flightKey: flightKey,
            sourceAnchor: sourceAnchor,
            returnAnchor: returnAnchor,
            tileSnapshot: tileSnapshot,
            detailReady: detailReady,
            dismissRequestCount: dismissRequestCount,
            reduceMotion: reduceMotion,
            cardBackground: cardBackground,
            pageBackground: pageBackground,
            detailView: detailReady ? detail() : nil
        )
    }
}

final class OverviewZoomOverlayController<Detail: View>: UIViewController, UIGestureRecognizerDelegate {
    private var flightID: UUID
    private var flightKey: String
    private var sourceAnchor: OverviewCardAnchor
    private var returnAnchor: OverviewCardAnchor
    private var tileSnapshot: UIView?
    private var reduceMotion: Bool
    private var cardBackground: UIColor
    private var pageBackground: UIColor
    private let scrollTarget: OverviewScrollTarget
    private let onDismissBegin: (String) -> Void
    private let onDismissFinish: (String) -> Void

    private let backdropView = UIView()
    private let cardContainerView = UIView()
    private let snapshotLayerView = UIView()
    private var mountedTileSnapshot: UIView?
    private var dragSnapshotView: UIView?
    private var detailHost: UIHostingController<Detail>?
    private lazy var fallbackCloseButton: UIButton = {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "xmark"), for: .normal)
        button.tintColor = .label
        button.accessibilityLabel = "返回全览"
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: #selector(handleFallbackClose), for: .touchUpInside)
        return button
    }()
    private lazy var dismissPan: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        return pan
    }()

    private var openAnimator: UIViewPropertyAnimator?
    private var closeAnimator: UIViewPropertyAnimator?
    private var didStartOpen = false
    private var isExpanded = false
    private var isDismissing = false
    private var isDragging = false
    private var lastDismissRequestCount = 0
    private var anchorOffset = CGPoint.zero
    private var lastBoundsSize: CGSize = .zero
    private var pendingDetailView: Detail?

    init(
        flightID: UUID,
        flightKey: String,
        sourceAnchor: OverviewCardAnchor,
        returnAnchor: OverviewCardAnchor,
        tileSnapshot: UIView?,
        initialDismissRequestCount: Int,
        reduceMotion: Bool,
        cardBackground: UIColor,
        pageBackground: UIColor,
        scrollTarget: OverviewScrollTarget,
        onDismissBegin: @escaping (String) -> Void,
        onDismissFinish: @escaping (String) -> Void
    ) {
        self.flightID = flightID
        self.flightKey = flightKey
        self.sourceAnchor = sourceAnchor
        self.returnAnchor = returnAnchor
        self.tileSnapshot = tileSnapshot
        self.lastDismissRequestCount = initialDismissRequestCount
        self.reduceMotion = reduceMotion
        self.cardBackground = cardBackground
        self.pageBackground = pageBackground
        self.scrollTarget = scrollTarget
        self.onDismissBegin = onDismissBegin
        self.onDismissFinish = onDismissFinish
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.clipsToBounds = false

        backdropView.backgroundColor = .black
        backdropView.alpha = 0
        view.addSubview(backdropView)

        cardContainerView.backgroundColor = cardBackground
        cardContainerView.clipsToBounds = true
        cardContainerView.layer.cornerCurve = .continuous
        view.addSubview(cardContainerView)

        snapshotLayerView.backgroundColor = .clear
        snapshotLayerView.clipsToBounds = true
        snapshotLayerView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        snapshotLayerView.frame = cardContainerView.bounds
        cardContainerView.addSubview(snapshotLayerView)

        cardContainerView.addSubview(fallbackCloseButton)
        NSLayoutConstraint.activate([
            fallbackCloseButton.leadingAnchor.constraint(equalTo: cardContainerView.leadingAnchor, constant: 10),
            fallbackCloseButton.topAnchor.constraint(equalTo: cardContainerView.topAnchor),
            fallbackCloseButton.widthAnchor.constraint(equalToConstant: 44),
            fallbackCloseButton.heightAnchor.constraint(equalToConstant: 44),
        ])

        cardContainerView.addGestureRecognizer(dismissPan)
        installTileSnapshot(tileSnapshot, aspectSize: sourceAnchor.pageFrame.size)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }

        // Overscan backdrop so status bar and home-indicator areas dim smoothly without affecting pageFrame coordinates.
        backdropView.frame = view.bounds.insetBy(dx: -80, dy: -200)

        if !didStartOpen {
            didStartOpen = true
            lastBoundsSize = size
            runOpenFlight()
            return
        }

        if size != lastBoundsSize {
            lastBoundsSize = size
            if isExpanded && !isDismissing && !isDragging {
                cardContainerView.transform = .identity
                cardContainerView.frame = view.bounds
                detailHost?.view.frame = cardContainerView.bounds
            }
        }
    }

    func update(
        flightID: UUID,
        flightKey: String,
        sourceAnchor: OverviewCardAnchor,
        returnAnchor: OverviewCardAnchor,
        tileSnapshot: UIView?,
        detailReady: Bool,
        dismissRequestCount: Int,
        reduceMotion: Bool,
        cardBackground: UIColor,
        pageBackground: UIColor,
        detailView: Detail?
    ) {
        self.reduceMotion = reduceMotion
        self.cardBackground = cardBackground
        self.pageBackground = pageBackground
        self.returnAnchor = returnAnchor

        // Reset cleanly whenever a new flight starts, including re-tapping the same card mid-return.
        if flightID != self.flightID {
            resetForNewFlight(
                flightID: flightID,
                flightKey: flightKey,
                sourceAnchor: sourceAnchor,
                returnAnchor: returnAnchor,
                tileSnapshot: tileSnapshot,
                dismissRequestCount: dismissRequestCount
            )
            return
        }

        if dismissRequestCount != lastDismissRequestCount {
            lastDismissRequestCount = dismissRequestCount
            beginDismissFlight(velocity: .zero)
            return
        }

        guard !isDismissing else { return }

        if detailReady, let detailView {
            if isExpanded {
                pendingDetailView = nil
                if !isDragging {
                    mountOrUpdateDetail(detailView)
                }
            } else {
                pendingDetailView = detailView
            }
        }
    }

    private func resetForNewFlight(
        flightID: UUID,
        flightKey: String,
        sourceAnchor: OverviewCardAnchor,
        returnAnchor: OverviewCardAnchor,
        tileSnapshot: UIView?,
        dismissRequestCount: Int
    ) {
        openAnimator?.stopAnimation(true)
        openAnimator = nil
        closeAnimator?.stopAnimation(true)
        closeAnimator = nil

        self.flightID = flightID
        self.flightKey = flightKey
        self.sourceAnchor = sourceAnchor
        self.returnAnchor = returnAnchor
        self.tileSnapshot = tileSnapshot
        self.lastDismissRequestCount = dismissRequestCount

        isDismissing = false
        isExpanded = false
        isDragging = false
        didStartOpen = false
        pendingDetailView = nil
        view.isUserInteractionEnabled = true

        dragSnapshotView?.removeFromSuperview()
        dragSnapshotView = nil
        teardownDetailHost()

        cardContainerView.transform = .identity
        cardContainerView.alpha = 1
        cardContainerView.backgroundColor = cardBackground
        backdropView.alpha = 0
        snapshotLayerView.alpha = 1
        fallbackCloseButton.isHidden = false

        installTileSnapshot(tileSnapshot, aspectSize: sourceAnchor.pageFrame.size)
        view.setNeedsLayout()
    }

    private func installTileSnapshot(_ snapshot: UIView?, aspectSize: CGSize) {
        mountedTileSnapshot?.removeFromSuperview()
        mountedTileSnapshot = nil
        guard let snapshot else { return }
        snapshot.translatesAutoresizingMaskIntoConstraints = false
        snapshot.isUserInteractionEnabled = false
        snapshotLayerView.addSubview(snapshot)
        let ratio = aspectSize.width > 0 ? (aspectSize.height / aspectSize.width) : (OverviewPlacement.card.height / OverviewPlacement.card.width)
        NSLayoutConstraint.activate([
            snapshot.topAnchor.constraint(equalTo: snapshotLayerView.topAnchor),
            snapshot.leadingAnchor.constraint(equalTo: snapshotLayerView.leadingAnchor),
            snapshot.trailingAnchor.constraint(equalTo: snapshotLayerView.trailingAnchor),
            snapshot.heightAnchor.constraint(equalTo: snapshot.widthAnchor, multiplier: ratio),
        ])
        mountedTileSnapshot = snapshot
    }

    private func mountOrUpdateDetail(_ detailView: Detail) {
        if let existing = detailHost {
            existing.rootView = detailView
            return
        }

        let host = UIHostingController(rootView: detailView)
        addChild(host)
        host.view.backgroundColor = pageBackground
        host.view.frame = cardContainerView.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.alpha = 0
        cardContainerView.insertSubview(host.view, aboveSubview: snapshotLayerView)
        host.didMove(toParent: self)
        detailHost = host
        fallbackCloseButton.isHidden = true

        UIView.animate(withDuration: reduceMotion ? 0.08 : 0.14, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            host.view.alpha = 1
            self.snapshotLayerView.alpha = 0
            self.cardContainerView.backgroundColor = self.pageBackground
        }
    }

    private func teardownDetailHost() {
        guard let host = detailHost else { return }
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        detailHost = nil
    }

    // MARK: - Open Flight

    private func runOpenFlight() {
        let startFrame = sourceAnchor.pageFrame
        let canZoom = !reduceMotion && !startFrame.isEmpty && view.bounds.intersects(startFrame)

        guard canZoom else {
            cardContainerView.frame = view.bounds
            cardContainerView.layer.cornerRadius = 0
            cardContainerView.alpha = 0
            isExpanded = true
            if let pending = pendingDetailView {
                pendingDetailView = nil
                mountOrUpdateDetail(pending)
            }
            UIView.animate(withDuration: 0.14, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.cardContainerView.alpha = 1
                self.backdropView.alpha = 0.45
            }
            return
        }

        cardContainerView.transform = .identity
        cardContainerView.frame = startFrame
        cardContainerView.layer.cornerRadius = sourceAnchor.cornerRadius
        cardContainerView.layoutIfNeeded()

        let spring = UISpringTimingParameters(dampingRatio: 0.90, initialVelocity: CGVector(dx: 0.2, dy: 0.2))
        let animator = UIViewPropertyAnimator(duration: 0.28, timingParameters: spring)
        animator.addAnimations {
            self.cardContainerView.frame = self.view.bounds
            self.cardContainerView.layer.cornerRadius = 0
            self.cardContainerView.backgroundColor = self.pageBackground
            self.cardContainerView.layoutIfNeeded()
            self.backdropView.alpha = 0.45
        }
        animator.addCompletion { [weak self] position in
            guard let self, !self.isDismissing, position == .end else { return }
            self.isExpanded = true
            self.openAnimator = nil
            if let pending = self.pendingDetailView {
                self.pendingDetailView = nil
                self.mountOrUpdateDetail(pending)
            }
        }
        openAnimator = animator
        animator.startAnimation()
    }

    // MARK: - Interactive 120Hz Drag-to-Dismiss

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === dismissPan, isExpanded, !isDismissing else { return false }
        let location = dismissPan.location(in: view)
        let velocity = dismissPan.velocity(in: view)
        let fromTop = location.y < 60
        if fromTop {
            return hypot(velocity.x, velocity.y) > 0
        }
        let scroll = scrollTarget.scroll
        let atTop = scroll.map { $0.contentOffset.y <= -$0.adjustedContentInset.top + 1 } ?? false
        let downward = velocity.y > abs(velocity.x)
        return atTop && downward && location.y < view.bounds.height - 110
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === dismissPan else { return false }
        return otherGestureRecognizer === scrollTarget.scroll?.panGestureRecognizer
    }

    @objc private func handleDismissPan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            isDragging = true
            cancelInnerScrollIfNeeded()
            freezeDetailForMotion()
            let touch = pan.location(in: view)
            anchorOffset = CGPoint(x: touch.x - cardContainerView.center.x, y: touch.y - cardContainerView.center.y)

        case .changed:
            guard isDragging, !isDismissing else { return }
            let translation = pan.translation(in: view)
            let drag = PhotoDrag(offset: CGSize(width: translation.x, height: translation.y), viewport: view.bounds.size)
            let anchored = drag.anchoredTranslation(anchorOffset: anchorOffset)
            cardContainerView.transform = CGAffineTransform(translationX: anchored.width, y: anchored.height)
                .scaledBy(x: drag.scale, y: drag.scale)
            cardContainerView.layer.cornerRadius = 22 * (1 - drag.chrome)
            backdropView.alpha = 0.45 * drag.shade

        case .ended, .cancelled, .failed:
            guard isDragging, !isDismissing else { return }
            let translation = pan.translation(in: view)
            let velocity = pan.velocity(in: view)
            let drag = PhotoDrag(offset: CGSize(width: translation.x, height: translation.y), viewport: view.bounds.size)
            if pan.state == .ended && drag.dismiss(velocity: velocity) {
                isDragging = false
                beginDismissFlight(velocity: velocity)
            } else {
                UIView.animate(
                    withDuration: 0.30,
                    delay: 0,
                    usingSpringWithDamping: 0.86,
                    initialSpringVelocity: 0.2,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.cardContainerView.transform = .identity
                    self.cardContainerView.layer.cornerRadius = 0
                    self.backdropView.alpha = 0.45
                } completion: { [weak self] _ in
                    guard let self, !self.isDismissing else { return }
                    self.isDragging = false
                    self.unfreezeDetailAfterCancel()
                }
            }

        default:
            break
        }
    }

    private func cancelInnerScrollIfNeeded() {
        guard let scroll = scrollTarget.scroll else { return }
        if scroll.panGestureRecognizer.state == .began || scroll.panGestureRecognizer.state == .changed {
            scroll.panGestureRecognizer.isEnabled = false
            scroll.panGestureRecognizer.isEnabled = true
        }
        let topOffset = -scroll.adjustedContentInset.top
        if scroll.contentOffset.y < topOffset {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: topOffset), animated: false)
        }
    }

    private func freezeDetailForMotion() {
        guard dragSnapshotView == nil, let hostView = detailHost?.view, !hostView.isHidden else { return }
        let hostSize = hostView.bounds.size
        guard hostSize.width > 0, hostSize.height > 0 else { return }
        if let frozen = hostView.snapshotView(afterScreenUpdates: false) {
            frozen.translatesAutoresizingMaskIntoConstraints = false
            frozen.isUserInteractionEnabled = false
            cardContainerView.insertSubview(frozen, aboveSubview: hostView)
            NSLayoutConstraint.activate([
                frozen.topAnchor.constraint(equalTo: cardContainerView.topAnchor),
                frozen.leadingAnchor.constraint(equalTo: cardContainerView.leadingAnchor),
                frozen.trailingAnchor.constraint(equalTo: cardContainerView.trailingAnchor),
                frozen.heightAnchor.constraint(equalTo: frozen.widthAnchor, multiplier: hostSize.height / hostSize.width),
            ])
            cardContainerView.layoutIfNeeded()
            dragSnapshotView = frozen
            hostView.isHidden = true
        }
    }

    private func unfreezeDetailAfterCancel() {
        detailHost?.view.isHidden = false
        dragSnapshotView?.removeFromSuperview()
        dragSnapshotView = nil
    }

    @objc private func handleFallbackClose() {
        beginDismissFlight(velocity: .zero)
    }

    // MARK: - Dismiss Flight (Immediately Releases Board Interaction)

    private func beginDismissFlight(velocity: CGPoint) {
        guard !isDismissing else { return }
        isDismissing = true
        isExpanded = false
        let closingID = flightID
        let closingKey = flightKey

        // Capture live presentation geometry BEFORE stopping openAnimator so mid-open interrupts stay seamless.
        let currentFrame = cardContainerView.layer.presentation()?.frame ?? cardContainerView.frame
        let startRadius = cardContainerView.layer.presentation()?.cornerRadius ?? cardContainerView.layer.cornerRadius

        openAnimator?.stopAnimation(true)
        openAnimator = nil

        // Immediately release hit-testing so the Overview canvas underneath responds to pan/pinch/tap right away.
        view.isUserInteractionEnabled = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        onDismissBegin(closingKey)

        let targetFrame = returnAnchor.pageFrame
        let canZoom = !reduceMotion && !targetFrame.isEmpty && view.bounds.intersects(targetFrame)

        freezeDetailForMotion()
        detailHost?.view.isHidden = true
        fallbackCloseButton.isHidden = true

        guard canZoom else {
            UIView.animate(withDuration: reduceMotion ? 0.12 : 0.18, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.cardContainerView.alpha = 0
                self.backdropView.alpha = 0
            } completion: { [weak self] _ in
                self?.finishDismiss(for: closingID, key: closingKey)
            }
            return
        }

        let startFrame = (!currentFrame.isNull && !currentFrame.isInfinite && currentFrame.width >= 1 && currentFrame.height >= 1)
            ? currentFrame
            : view.bounds

        cardContainerView.transform = .identity
        cardContainerView.frame = startFrame
        cardContainerView.layer.cornerRadius = startRadius
        cardContainerView.layoutIfNeeded()

        // Cross-fade from frozen detail back to the frozen on-screen card (with L-grips) as it lands.
        snapshotLayerView.alpha = dragSnapshotView == nil ? 1 : 0

        let initialVelocity = PhotoDrag.springVelocity(
            from: velocity,
            currentCenter: CGPoint(x: startFrame.midX, y: startFrame.midY),
            targetCenter: CGPoint(x: targetFrame.midX, y: targetFrame.midY)
        )
        let spring = UISpringTimingParameters(dampingRatio: 0.90, initialVelocity: initialVelocity)
        let animator = UIViewPropertyAnimator(duration: 0.28, timingParameters: spring)
        animator.addAnimations {
            self.cardContainerView.frame = targetFrame
            self.cardContainerView.layer.cornerRadius = self.returnAnchor.cornerRadius
            self.cardContainerView.backgroundColor = self.cardBackground
            self.cardContainerView.layoutIfNeeded()
        }
        animator.addCompletion { [weak self] _ in
            self?.finishDismiss(for: closingID, key: closingKey)
        }
        closeAnimator = animator
        animator.startAnimation()

        UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.backdropView.alpha = 0
        }
        if let dragSnapshotView {
            UIView.animate(withDuration: 0.16, delay: 0.03, options: [.curveEaseOut, .beginFromCurrentState]) {
                dragSnapshotView.alpha = 0
                self.snapshotLayerView.alpha = 1
            }
        }
        UIView.animate(withDuration: 0.07, delay: 0.21, options: [.curveEaseIn, .beginFromCurrentState]) {
            self.cardContainerView.alpha = 0
        }
    }

    private func finishDismiss(for id: UUID, key: String) {
        guard flightID == id else { return }
        closeAnimator = nil
        dragSnapshotView?.removeFromSuperview()
        dragSnapshotView = nil
        onDismissFinish(key)
    }
}