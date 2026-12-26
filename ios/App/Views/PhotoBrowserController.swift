import SwiftUI
import UIKit

// MARK: - Native UIKit Paged & Zoomable Photo Browser (120Hz Direct Drag + Non-Blocking Return)

struct PhotoBrowserView<TopChrome: View, BottomChrome: View>: UIViewControllerRepresentable {
    let images: [UIImage]
    @Binding var currentIndex: Int
    let onClose: () -> Void
    @ViewBuilder let topChrome: (@escaping () -> Void) -> TopChrome
    @ViewBuilder let bottomChrome: (@escaping () -> Void) -> BottomChrome

    @Environment(\.photoOrigin) private var origin
    @Environment(\.photoOverlaySession) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.codegPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme

    func makeUIViewController(context: Context) -> PhotoBrowserViewController {
        let controller = PhotoBrowserViewController(
            images: images,
            initialIndex: currentIndex,
            origin: origin,
            session: session,
            reduceMotion: reduceMotion
        )
        controller.onPageChanged = { index in
            if currentIndex != index {
                currentIndex = index
            }
        }
        controller.onCloseFallback = onClose
        let closeAction: () -> Void = { [weak controller] in
            controller?.dismissFromCurrentPosition(velocity: .zero)
        }
        controller.configureChrome(
            top: AnyView(
                topChrome(closeAction)
                    .environment(\.codegPalette, palette)
                    .environment(\.colorScheme, colorScheme)
            ),
            bottom: AnyView(
                bottomChrome(closeAction)
                    .environment(\.codegPalette, palette)
                    .environment(\.colorScheme, colorScheme)
            )
        )
        return controller
    }

    func updateUIViewController(_ controller: PhotoBrowserViewController, context: Context) {
        controller.reduceMotion = reduceMotion
        controller.onPageChanged = { index in
            if currentIndex != index {
                currentIndex = index
            }
        }
        controller.onCloseFallback = onClose
        controller.update(images: images, targetIndex: currentIndex)
        let closeAction: () -> Void = { [weak controller] in
            controller?.dismissFromCurrentPosition(velocity: .zero)
        }
        controller.configureChrome(
            top: AnyView(
                topChrome(closeAction)
                    .environment(\.codegPalette, palette)
                    .environment(\.colorScheme, colorScheme)
            ),
            bottom: AnyView(
                bottomChrome(closeAction)
                    .environment(\.codegPalette, palette)
                    .environment(\.colorScheme, colorScheme)
            )
        )
    }
}

final class PhotoBrowserViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private static let cellID = "PhotoBrowserZoomCell"
    private let pageSpacing: CGFloat = 20

    private var images: [UIImage]
    private var currentIndex: Int
    private let origin: PhotoOrigin?
    private weak var session: PhotoOverlaySession?
    var reduceMotion: Bool
    var onPageChanged: ((Int) -> Void)?
    var onCloseFallback: (() -> Void)?

    private let backdropView = UIView()
    private let layout = UICollectionViewFlowLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private let topChromeHost = UIHostingController(rootView: AnyView(EmptyView()))
    private let bottomChromeHost = UIHostingController(rootView: AnyView(EmptyView()))

    private var flightView: UIImageView?
    private var openAnimator: UIViewPropertyAnimator?
    private var didStartOpenFlight = false
    private var isDismissing = false
    private var isDraggingDismiss = false
    private var isProgrammaticScroll = false
    private var lastLayoutSize: CGSize = .zero

    init(
        images: [UIImage],
        initialIndex: Int,
        origin: PhotoOrigin?,
        session: PhotoOverlaySession?,
        reduceMotion: Bool
    ) {
        self.images = images
        self.currentIndex = images.isEmpty ? 0 : max(0, min(initialIndex, images.count - 1))
        self.origin = origin
        self.session = session
        self.reduceMotion = reduceMotion
        super.init(nibName: nil, bundle: nil)
        session?.attachOrigin(origin)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isOpaque = false

        backdropView.backgroundColor = .black
        backdropView.alpha = 0
        backdropView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdropView.frame = view.bounds
        view.addSubview(backdropView)

        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0

        collectionView.backgroundColor = .clear
        collectionView.isPagingEnabled = true
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.showsVerticalScrollIndicator = false
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.decelerationRate = .fast
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(PhotoBrowserZoomCell.self, forCellWithReuseIdentifier: Self.cellID)
        collectionView.alpha = 0
        view.addSubview(collectionView)

        mountChromeHost(topChromeHost, isTop: true)
        mountChromeHost(bottomChromeHost, isTop: false)
    }

    private func mountChromeHost(_ host: UIHostingController<AnyView>, isTop: Bool) {
        host.sizingOptions = [.intrinsicContentSize]
        addChild(host)
        host.view.backgroundColor = .clear
        host.view.isOpaque = false
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.alpha = 0
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            isTop
                ? host.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
                : host.view.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
        host.didMove(toParent: self)
    }

    func configureChrome(top: AnyView, bottom: AnyView) {
        topChromeHost.rootView = top
        bottomChromeHost.rootView = bottom
    }

    func update(images newImages: [UIImage], targetIndex: Int) {
        guard !isDismissing else { return }
        let clamped = newImages.isEmpty ? 0 : max(0, min(targetIndex, newImages.count - 1))

        let imagesChanged = newImages.count != images.count || zip(newImages, images).contains { $0 !== $1 }
        if imagesChanged {
            images = newImages
            currentIndex = clamped
            collectionView.reloadData()
            scrollToPage(clamped, animated: false)
            return
        }

        if clamped != currentIndex {
            currentIndex = clamped
            scrollToPage(clamped, animated: !reduceMotion)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let boundsSize = view.bounds.size
        guard boundsSize.width > 0, boundsSize.height > 0 else { return }

        if boundsSize != lastLayoutSize {
            lastLayoutSize = boundsSize
            backdropView.frame = view.bounds
            let pageWidth = boundsSize.width + pageSpacing
            collectionView.frame = CGRect(x: -pageSpacing / 2, y: 0, width: pageWidth, height: boundsSize.height)
            layout.itemSize = CGSize(width: pageWidth, height: boundsSize.height)
            layout.invalidateLayout()
            collectionView.layoutIfNeeded()
            scrollToPage(currentIndex, animated: false)
        }

        if !didStartOpenFlight {
            didStartOpenFlight = true
            runOpenFlight()
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        dismissFromCurrentPosition(velocity: .zero)
        return true
    }

    private func scrollToPage(_ index: Int, animated: Bool) {
        guard images.indices.contains(index) else { return }
        let pageWidth = view.bounds.width + pageSpacing
        guard pageWidth > 0 else { return }
        let targetOffset = CGPoint(x: CGFloat(index) * pageWidth, y: 0)
        if abs(collectionView.contentOffset.x - targetOffset.x) > 0.5 {
            isProgrammaticScroll = animated
            collectionView.setContentOffset(targetOffset, animated: animated)
        }
    }

    // MARK: - Open Flight

    private func runOpenFlight() {
        guard images.indices.contains(currentIndex) else {
            finishImmediately()
            return
        }
        let image = images[currentIndex]
        let source = resolvedSourceFrame()
        let canZoom = !reduceMotion && !source.isEmpty && view.bounds.intersects(source)

        guard canZoom else {
            collectionView.alpha = 1
            UIView.animate(withDuration: reduceMotion ? 0.12 : 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.backdropView.alpha = 1
                self.topChromeHost.view.alpha = 1
                self.bottomChromeHost.view.alpha = 1
            }
            return
        }

        let targetFrame = PhotoGeometry.fit(image.size, in: view.bounds)
        let flying = UIImageView(image: image)
        flying.contentMode = .scaleAspectFill
        flying.clipsToBounds = true
        flying.layer.cornerCurve = .continuous
        flying.layer.cornerRadius = origin?.radius ?? 0
        flying.frame = source
        view.insertSubview(flying, aboveSubview: collectionView)
        flightView = flying

        let spring = UISpringTimingParameters(dampingRatio: 0.90, initialVelocity: CGVector(dx: 0.2, dy: 0.2))
        let animator = UIViewPropertyAnimator(duration: 0.28, timingParameters: spring)
        animator.addAnimations {
            flying.frame = targetFrame
            flying.layer.cornerRadius = 0
        }
        animator.addCompletion { [weak self] _ in
            guard let self, !self.isDismissing else { return }
            self.collectionView.alpha = 1
            self.flightView?.removeFromSuperview()
            self.flightView = nil
            self.openAnimator = nil
        }
        openAnimator = animator
        animator.startAnimation()

        UIView.animate(withDuration: 0.20, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.backdropView.alpha = 1
        }
        UIView.animate(withDuration: 0.16, delay: 0.10, options: [.curveEaseOut, .allowUserInteraction]) {
            self.topChromeHost.view.alpha = 1
            self.bottomChromeHost.view.alpha = 1
        }
    }

    // MARK: - Dismiss Flight (Immediately Non-Blocking)

    func dismissFromCurrentPosition(velocity: CGPoint) {
        let startFrame: CGRect?
        if let flying = flightView {
            startFrame = flying.layer.presentation()?.frame ?? flying.frame
        } else if let cell = activeCell {
            startFrame = cell.currentImageFrame(in: view)
        } else {
            startFrame = nil
        }
        dismiss(from: startFrame, velocity: velocity)
    }

    private func dismiss(from startFrame: CGRect?, velocity: CGPoint) {
        guard !isDismissing else { return }
        isDismissing = true
        isDraggingDismiss = false

        openAnimator?.stopAnimation(true)
        openAnimator = nil

        origin?.refreshTarget?()
        let targetFrame = resolvedSourceFrame()
        let canZoom = !reduceMotion && !targetFrame.isEmpty && view.bounds.intersects(targetFrame) && images.indices.contains(currentIndex)

        // Release overlay touches and restore keyboard focus immediately so the underlying page stays responsive.
        if let session {
            session.beginDismissFlight()
        } else {
            view.isUserInteractionEnabled = false
            origin?.restoreFocus()
        }

        UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.topChromeHost.view.alpha = 0
            self.bottomChromeHost.view.alpha = 0
        }

        guard canZoom else {
            UIView.animate(withDuration: reduceMotion ? 0.12 : 0.18, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.backdropView.alpha = 0
                self.collectionView.alpha = 0
                self.flightView?.alpha = 0
            } completion: { [weak self] _ in
                self?.finishImmediately()
            }
            return
        }

        let image = images[currentIndex]
        let fallback = PhotoGeometry.fit(image.size, in: view.bounds)
        let resolvedStart: CGRect
        if let frame = startFrame, !frame.isNull, !frame.isInfinite, frame.width >= 1, frame.height >= 1 {
            resolvedStart = frame
        } else {
            resolvedStart = fallback
        }

        let flying: UIImageView
        if let existing = flightView {
            flying = existing
            flying.image = image
            flying.frame = resolvedStart
        } else {
            flying = UIImageView(image: image)
            flying.contentMode = .scaleAspectFill
            flying.clipsToBounds = true
            flying.layer.cornerCurve = .continuous
            flying.layer.cornerRadius = 0
            flying.frame = resolvedStart
            view.insertSubview(flying, aboveSubview: collectionView)
            flightView = flying
        }
        collectionView.isHidden = true

        let initialVelocity = PhotoDrag.springVelocity(
            from: velocity,
            currentCenter: CGPoint(x: resolvedStart.midX, y: resolvedStart.midY),
            targetCenter: CGPoint(x: targetFrame.midX, y: targetFrame.midY)
        )
        let spring = UISpringTimingParameters(dampingRatio: 0.90, initialVelocity: initialVelocity)
        let animator = UIViewPropertyAnimator(duration: 0.28, timingParameters: spring)
        animator.addAnimations {
            flying.frame = targetFrame
            flying.layer.cornerRadius = self.origin?.radius ?? 0
        }
        animator.addCompletion { [weak self] _ in
            self?.finishImmediately()
        }
        animator.startAnimation()

        UIView.animate(withDuration: 0.20, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.backdropView.alpha = 0
        }
        UIView.animate(withDuration: 0.08, delay: 0.20, options: [.curveEaseIn, .beginFromCurrentState]) {
            flying.alpha = 0
        }
    }

    private func finishImmediately() {
        flightView?.removeFromSuperview()
        flightView = nil
        if let session {
            session.finishDismissFlight()
        } else {
            onCloseFallback?()
        }
    }

    private func resolvedSourceFrame() -> CGRect {
        guard let origin, !origin.frame.isEmpty else { return .zero }
        return view.convert(origin.frame, from: nil)
    }

    private var activeCell: PhotoBrowserZoomCell? {
        collectionView.cellForItem(at: IndexPath(item: currentIndex, section: 0)) as? PhotoBrowserZoomCell
    }

    // MARK: - Drag Callbacks (Pure UIKit 120Hz)

    private func handleDragBegan() {
        isDraggingDismiss = true
        collectionView.isScrollEnabled = false
    }

    private func handleDragChanged(_ drag: PhotoDrag) {
        backdropView.alpha = drag.shade
        topChromeHost.view.alpha = drag.chrome
        bottomChromeHost.view.alpha = drag.chrome
    }

    private func handleDragCancelled() {
        UIView.animate(
            withDuration: 0.30,
            delay: 0,
            usingSpringWithDamping: 0.86,
            initialSpringVelocity: 0.2,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.backdropView.alpha = 1
            self.topChromeHost.view.alpha = 1
            self.bottomChromeHost.view.alpha = 1
        } completion: { [weak self] _ in
            guard let self, !self.isDismissing else { return }
            self.isDraggingDismiss = false
            self.collectionView.isScrollEnabled = true
        }
    }

    // MARK: - UICollectionViewDataSource & Delegate

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        images.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.cellID, for: indexPath) as? PhotoBrowserZoomCell else {
            return UICollectionViewCell()
        }
        cell.configure(
            image: images[indexPath.item],
            pageInset: pageSpacing / 2,
            allowsHorizontalPaging: images.count > 1,
            canBeginDismiss: { [weak self] in
                guard let self else { return false }
                return !self.isDismissing && !self.collectionView.isDragging && !self.collectionView.isDecelerating
            },
            onDragBegan: { [weak self] in self?.handleDragBegan() },
            onDragChanged: { [weak self] drag in self?.handleDragChanged(drag) },
            onDragCancelled: { [weak self] in self?.handleDragCancelled() },
            onDismiss: { [weak self, weak cell] velocity in
                guard let self else { return }
                let frame = cell?.currentImageFrame(in: self.view)
                self.dismiss(from: frame, velocity: velocity)
            }
        )
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? PhotoBrowserZoomCell)?.resetZoom()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if scrollView === collectionView {
            isProgrammaticScroll = false
        }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        if scrollView === collectionView {
            isProgrammaticScroll = false
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === collectionView, !isDismissing, !isProgrammaticScroll, !images.isEmpty else { return }
        let pageWidth = scrollView.bounds.width
        guard pageWidth > 0 else { return }
        let page = max(0, min(images.count - 1, Int(round(scrollView.contentOffset.x / pageWidth))))
        if page != currentIndex {
            currentIndex = page
            onPageChanged?(page)
        }
    }
}

// MARK: - Per-Page Zoom & Direct Finger-Anchored Dismiss Cell

private final class PhotoBrowserZoomCell: UICollectionViewCell, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private lazy var doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
    private lazy var dismissPan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))

    private var pageInset: CGFloat = 10
    private var allowsHorizontalPaging = false
    private var canBeginDismiss: (() -> Bool)?
    private var onDragBegan: (() -> Void)?
    private var onDragChanged: ((PhotoDrag) -> Void)?
    private var onDragCancelled: (() -> Void)?
    private var onDismiss: ((CGPoint) -> Void)?

    private var isDraggingDismiss = false
    private var anchorOffset = CGPoint.zero
    private var zoomedPanActive = false
    private var lastScrollBounds: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .clear

        scrollView.delegate = self
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 6.0
        scrollView.bouncesZoom = true
        scrollView.bounces = true
        scrollView.isScrollEnabled = false
        scrollView.alwaysBounceVertical = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never
        contentView.addSubview(scrollView)

        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        scrollView.addSubview(imageView)

        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        dismissPan.maximumNumberOfTouches = 1
        dismissPan.delegate = self
        scrollView.addGestureRecognizer(dismissPan)

        // Detect deliberate vertical throw while zoomed in (matches XCUITest & album exit ergonomics).
        scrollView.panGestureRecognizer.addTarget(self, action: #selector(handleZoomedScrollPan(_:)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        image: UIImage,
        pageInset: CGFloat,
        allowsHorizontalPaging: Bool,
        canBeginDismiss: @escaping () -> Bool,
        onDragBegan: @escaping () -> Void,
        onDragChanged: @escaping (PhotoDrag) -> Void,
        onDragCancelled: @escaping () -> Void,
        onDismiss: @escaping (CGPoint) -> Void
    ) {
        self.pageInset = pageInset
        self.allowsHorizontalPaging = allowsHorizontalPaging
        self.canBeginDismiss = canBeginDismiss
        self.onDragBegan = onDragBegan
        self.onDragChanged = onDragChanged
        self.onDragCancelled = onDragCancelled
        self.onDismiss = onDismiss

        let changed = imageView.image !== image
        imageView.image = image
        if changed {
            resetZoom()
        }
        setNeedsLayout()
    }

    func resetZoom() {
        isDraggingDismiss = false
        zoomedPanActive = false
        imageView.transform = .identity
        if scrollView.zoomScale != 1.0 {
            scrollView.setZoomScale(1.0, animated: false)
        }
        scrollView.isScrollEnabled = false
        layoutImageAtRest()
    }

    func currentImageFrame(in targetView: UIView) -> CGRect {
        let presentationBounds = imageView.bounds
        return imageView.convert(presentationBounds, to: targetView)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        resetZoom()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scrollFrame = contentView.bounds.insetBy(dx: pageInset, dy: 0)
        if scrollView.frame != scrollFrame {
            scrollView.frame = scrollFrame
        }
        if !isDraggingDismiss && scrollView.zoomScale <= 1.01 && (scrollFrame.size != lastScrollBounds || imageView.bounds.isEmpty) {
            lastScrollBounds = scrollFrame.size
            layoutImageAtRest()
        }
    }

    private func layoutImageAtRest() {
        guard let image = imageView.image, scrollView.bounds.width > 0, scrollView.bounds.height > 0 else { return }
        let fitted = PhotoGeometry.fit(image.size, in: scrollView.bounds)
        imageView.transform = .identity
        imageView.frame = fitted
        scrollView.contentSize = CGSize(
            width: min(fitted.width, scrollView.bounds.width),
            height: min(fitted.height, scrollView.bounds.height)
        )
        scrollView.isScrollEnabled = false
        centerImageView()
    }

    private func centerImageView() {
        let boundsSize = scrollView.bounds.size
        let contentSize = scrollView.contentSize
        let offsetX = max((boundsSize.width - contentSize.width) * 0.5, 0)
        let offsetY = max((boundsSize.height - contentSize.height) * 0.5, 0)
        imageView.center = CGPoint(x: contentSize.width * 0.5 + offsetX, y: contentSize.height * 0.5 + offsetY)
    }

    // MARK: - UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let zoomed = scrollView.zoomScale > 1.01
        scrollView.isScrollEnabled = zoomed
        scrollView.alwaysBounceVertical = zoomed
        scrollView.alwaysBounceHorizontal = zoomed
        centerImageView()
    }

    // MARK: - Gestures

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard !isDraggingDismiss else { return }
        if scrollView.zoomScale > 1.05 {
            scrollView.setZoomScale(1.0, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let targetScale: CGFloat = 2.8
            let w = scrollView.bounds.width / targetScale
            let h = scrollView.bounds.height / targetScale
            let rect = CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
            scrollView.zoom(to: rect, animated: true)
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === dismissPan else { return true }
        guard scrollView.zoomScale <= 1.01, !scrollView.isZooming, canBeginDismiss?() == true else {
            return false
        }
        let velocity = dismissPan.velocity(in: contentView)
        return PhotoDrag.shouldBeginDismiss(velocity: velocity, allowsHorizontalPaging: allowsHorizontalPaging)
    }

    @objc private func handleDismissPan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            isDraggingDismiss = true
            let touch = pan.location(in: contentView)
            let center = scrollView.convert(imageView.center, to: contentView)
            anchorOffset = CGPoint(x: touch.x - center.x, y: touch.y - center.y)
            onDragBegan?()

        case .changed:
            guard isDraggingDismiss else { return }
            let translation = pan.translation(in: contentView)
            let drag = PhotoDrag(offset: CGSize(width: translation.x, height: translation.y), viewport: contentView.bounds.size)
            let anchored = drag.anchoredTranslation(anchorOffset: anchorOffset)
            imageView.transform = CGAffineTransform(translationX: anchored.width, y: anchored.height)
                .scaledBy(x: drag.scale, y: drag.scale)
            onDragChanged?(drag)

        case .ended, .cancelled, .failed:
            guard isDraggingDismiss else { return }
            let translation = pan.translation(in: contentView)
            let velocity = pan.velocity(in: contentView)
            let drag = PhotoDrag(offset: CGSize(width: translation.x, height: translation.y), viewport: contentView.bounds.size)
            if pan.state == .ended && drag.dismiss(velocity: velocity) {
                isDraggingDismiss = false
                onDismiss?(velocity)
            } else {
                UIView.animate(
                    withDuration: 0.30,
                    delay: 0,
                    usingSpringWithDamping: 0.86,
                    initialSpringVelocity: 0.2,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.imageView.transform = .identity
                } completion: { [weak self] _ in
                    self?.isDraggingDismiss = false
                }
                onDragCancelled?()
            }

        default:
            break
        }
    }

    @objc private func handleZoomedScrollPan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            zoomedPanActive = scrollView.zoomScale > 1.01 && pan.numberOfTouches == 1
        case .changed:
            if pan.numberOfTouches > 1 || scrollView.isZooming {
                zoomedPanActive = false
            }
        case .ended:
            guard zoomedPanActive else { return }
            zoomedPanActive = false
            let translation = pan.translation(in: contentView)
            if abs(translation.y) > contentView.bounds.height * 0.25,
               abs(translation.y) > abs(translation.x) * 2 {
                onDismiss?(pan.velocity(in: contentView))
            }
        case .cancelled, .failed:
            zoomedPanActive = false
        default:
            break
        }
    }
}