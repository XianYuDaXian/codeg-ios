import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PastedPayload {
    let data: Data
    let fileName: String
    let mimeType: String?
}

/// Pure scroll geometry snapshot for the composer UITextView so SwiftUI can render an
/// always-visible thin custom scrollbar whenever content overflows (native iOS scroll indicators auto-hide).
struct ComposerScrollMetrics: Equatable {
    static let empty = ComposerScrollMetrics(contentHeight: 0, visibleHeight: 0, contentOffsetY: 0)

    let contentHeight: CGFloat
    let visibleHeight: CGFloat
    let contentOffsetY: CGFloat

    var maxOffsetY: CGFloat {
        max(0, contentHeight - visibleHeight)
    }

    var isOverflowing: Bool {
        visibleHeight > 1 && contentHeight > visibleHeight + 2
    }

    var scrollProgress: CGFloat {
        guard maxOffsetY > 0.5 else { return 0 }
        return min(1, max(0, contentOffsetY / maxOffsetY))
    }

    func thumbMetrics(trackHeight: CGFloat, minThumbHeight: CGFloat = 20) -> (height: CGFloat, offsetY: CGFloat)? {
        guard isOverflowing, trackHeight > 8, contentHeight > 0 else { return nil }
        let ratio = min(1, max(0, visibleHeight / contentHeight))
        let thumbHeight = min(trackHeight, max(minThumbHeight, trackHeight * ratio))
        let travel = max(0, trackHeight - thumbHeight)
        let offsetY = travel * scrollProgress
        return (thumbHeight, offsetY)
    }

    func isApproximatelyEqual(to other: ComposerScrollMetrics, tolerance: CGFloat = 0.75) -> Bool {
        abs(contentHeight - other.contentHeight) <= tolerance
            && abs(visibleHeight - other.visibleHeight) <= tolerance
            && abs(contentOffsetY - other.contentOffsetY) <= tolerance
    }
}

/// Auto-growing, vertically scrollable UITextView wrapper supporting inline mention & slash/skill chips,
/// Keysmith dashed-underlined spans, Chinese IME, visible scrollbar metrics, and image/file pasting.
struct PasteableTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    @Binding var measuredHeight: CGFloat
    var maxHeight: CGFloat = 132
    var placeholder: String
    var textColor: UIColor
    var placeholderColor: UIColor
    var tintColor: UIColor
    var isDark: Bool = true
    var dimmedSuffixCount: Int = 0
    var highlightCharIndex: Int? = nil
    var desiredCursorUTF16: Int? = nil
    var desiredCursorNonce: Int = 0
    var keysmithSpans: [KsRewriteSpan] = []
    var knownInvocations: Set<String> = []
    var onTapKeysmithSpan: ((KsRewriteSpan) -> Void)? = nil
    var onCursorChange: ((Int) -> Void)? = nil
    var onScrollMetricsChange: ((ComposerScrollMetrics) -> Void)? = nil
    var onDictationPress: ((DictationPress) -> Void)? = nil
    var onPastePayloads: ([PastedPayload]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> CodegComposerTextView {
        let tv = CodegComposerTextView()
        tv.backgroundColor = .clear
        tv.baseFont = UIFont.systemFont(ofSize: 15.5)
        tv.font = tv.baseFont
        tv.baseTextColor = textColor
        tv.textColor = textColor
        tv.tintColor = tintColor
        tv.isDarkTheme = isDark
        tv.textContainerInset = UIEdgeInsets(top: 6, left: 2, bottom: 6, right: 8)
        tv.textContainer.lineFragmentPadding = 4
        tv.textContainer.widthTracksTextView = true
        tv.isScrollEnabled = true
        tv.scrollsToTop = false
        tv.bounces = true
        tv.alwaysBounceVertical = false
        tv.showsVerticalScrollIndicator = false
        tv.showsHorizontalScrollIndicator = false
        tv.contentInsetAdjustmentBehavior = .never
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.defaultLow, for: .vertical)
        tv.delegate = context.coordinator
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleHold(_:)))
        hold.minimumPressDuration = 0.34
        hold.allowableMovement = 22
        hold.delegate = context.coordinator
        tv.addGestureRecognizer(hold)
        tv.onPastePayloads = { payloads in
            context.coordinator.parent.onPastePayloads(payloads)
        }
        tv.onTapKeysmithSpan = { span in
            context.coordinator.parent.onTapKeysmithSpan?(span)
        }
        tv.onBoundsChanged = { [weak coordinator = context.coordinator, weak tv] in
            guard let coordinator, let tv else { return }
            coordinator.handleBoundsLayoutChange(tv)
        }
        tv.placeholderText = placeholder
        tv.placeholderColor = placeholderColor
        tv.resetTypingAttributes()
        return tv
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: CodegComposerTextView, context: Context) -> CGSize? {
        let minH: CGFloat = 34
        let maxH: CGFloat = max(minH, maxHeight)
        let width: CGFloat
        if let proposedW = proposal.width, proposedW.isFinite, proposedW > 20 {
            width = proposedW
        } else if uiView.bounds.width > 20 {
            width = uiView.bounds.width
        } else {
            width = 260
        }
        let fitting = uiView.measuredContentHeight(forWidth: width)
        let clamped = min(maxH, max(minH, fitting))
        return CGSize(width: width, height: clamped)
    }

    func updateUIView(_ uiView: CodegComposerTextView, context: Context) {
        context.coordinator.parent = self
        uiView.tintColor = tintColor
        uiView.baseTextColor = textColor
        uiView.isDarkTheme = isDark
        uiView.placeholderText = placeholder
        uiView.placeholderColor = placeholderColor

        if text.isEmpty && uiView.attributedText.length > 0 {
            uiView.unmarkText()
        }

        var shouldRevealCaret = false

        if uiView.markedTextRange == nil {
            let currentRaw = uiView.serializedText()
            let styleKey = CodegComposerTextView.RenderStyle(
                dark: isDark,
                text: textColor,
                tint: tintColor,
                dimmed: dimmedSuffixCount,
                highlight: highlightCharIndex,
                keysmithSpans: keysmithSpans,
                knownInvocations: knownInvocations
            )
            let hasExplicitCursor = desiredCursorNonce != uiView.lastAppliedCursorNonce
            let needsRebuild = currentRaw != text
                || styleKey != uiView.lastRenderedStyleKey
                || MentionAttributedCodec.hasUnconvertedMention(
                    in: uiView.attributedText,
                    knownInvocations: knownInvocations,
                    requireTrailingBoundaryForInvocations: true
                )

            if needsRebuild {
                let savedOffset = uiView.contentOffset
                let textChanged = currentRaw != text
                let targetRawCursor: Int
                if hasExplicitCursor, let requested = desiredCursorUTF16 {
                    targetRawCursor = requested
                    uiView.lastAppliedCursorNonce = desiredCursorNonce
                    shouldRevealCaret = true
                } else {
                    let prevRawLoc = MentionAttributedCodec.rawUTF16Offset(
                        forDisplayOffset: uiView.selectedRange.location,
                        in: uiView.attributedText
                    )
                    let oldRawLen = (currentRaw as NSString).length
                    let newRawLen = (text as NSString).length
                    if textChanged && prevRawLoc == oldRawLen {
                        targetRawCursor = newRawLen
                    } else {
                        targetRawCursor = min(prevRawLoc, newRawLen)
                    }
                    shouldRevealCaret = textChanged && isFocused
                }

                let attr = MentionAttributedCodec.buildAttributedString(
                    from: text,
                    font: uiView.baseFont,
                    textColor: textColor,
                    isDark: isDark,
                    maxAttachmentWidth: uiView.maxMentionChipWidth(),
                    dimmedSuffixCount: dimmedSuffixCount,
                    highlightCharIndex: highlightCharIndex,
                    tintColor: tintColor,
                    keysmithSpans: keysmithSpans,
                    knownInvocations: knownInvocations,
                    requireTrailingBoundaryForInvocations: true
                )
                let newDisplayCursor = min(
                    MentionAttributedCodec.displayOffset(
                        forRawUTF16Offset: targetRawCursor,
                        in: text,
                        knownInvocations: knownInvocations,
                        requireTrailingBoundaryForInvocations: true
                    ),
                    attr.length
                )

                uiView.isProgrammaticUpdate = true
                uiView.attributedText = attr
                uiView.selectedRange = NSRange(location: newDisplayCursor, length: 0)
                uiView.resetTypingAttributes()
                uiView.lastRenderedStyleKey = styleKey
                uiView.ensureTextLayoutUpToDate()
                uiView.restoreClampedContentOffset(savedOffset)
                uiView.isProgrammaticUpdate = false
                uiView.updatePlaceholderVisibility()
                context.coordinator.lastReportedCursor = targetRawCursor
                context.coordinator.recalcHeight(uiView, revealCaret: shouldRevealCaret)
            } else if hasExplicitCursor, let requested = desiredCursorUTF16 {
                uiView.lastAppliedCursorNonce = desiredCursorNonce
                let newDisplayCursor = min(
                    MentionAttributedCodec.displayOffset(
                        forRawUTF16Offset: requested,
                        in: text,
                        knownInvocations: knownInvocations,
                        requireTrailingBoundaryForInvocations: true
                    ),
                    uiView.attributedText.length
                )
                uiView.isProgrammaticUpdate = true
                uiView.selectedRange = NSRange(location: newDisplayCursor, length: 0)
                uiView.resetTypingAttributes()
                uiView.isProgrammaticUpdate = false
                context.coordinator.lastReportedCursor = requested
                shouldRevealCaret = true
            }
        }

        if abs(uiView.lastAppliedMaxHeight - maxHeight) > 0.5 {
            uiView.lastAppliedMaxHeight = maxHeight
            context.coordinator.recalcHeight(uiView, revealCaret: isFocused)
        } else if shouldRevealCaret {
            uiView.scrollCaretToVisibleSoon()
        }

        if !isFocused {
            context.coordinator.pendingBlurSync = false
            if uiView.isFirstResponder {
                DispatchQueue.main.async {
                    if !context.coordinator.parent.isFocused && uiView.isFirstResponder {
                        uiView.resignFirstResponder()
                    }
                }
            }
        } else if !context.coordinator.pendingBlurSync, !uiView.isFirstResponder, uiView.window != nil {
            DispatchQueue.main.async {
                if context.coordinator.parent.isFocused
                    && !context.coordinator.pendingBlurSync
                    && !uiView.isFirstResponder
                    && uiView.window != nil {
                    uiView.becomeFirstResponder()
                }
            }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        private var originY: CGFloat = 0
        private var press: ((DictationPress) -> Void)?

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            parent.onDictationPress != nil && parent.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        @objc func handleHold(_ gesture: UILongPressGestureRecognizer) {
            let y = gesture.location(in: nil).y
            switch gesture.state {
            case .began:
                originY = y
                press = parent.onDictationPress
                press?(.began)
            case .changed: press?(.moved(originY - y))
            case .ended:
                press?(.ended(originY - y))
                press = nil
            case .failed, .cancelled:
                press?(.cancelled)
                press = nil
            default: break
            }
        }

        var parent: PasteableTextView
        var lastReportedCursor: Int = -1
        var lastReportedScrollMetrics: ComposerScrollMetrics = .empty
        /// Guards against re-opening the keyboard when SwiftUI re-runs `updateUIView`
        /// (for example during a GeometryReader resize on keyboard dismissal) before the
        /// async `parent.isFocused = false` sync from `textViewDidEndEditing` lands.
        var pendingBlurSync = false

        init(_ parent: PasteableTextView) {
            self.parent = parent
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            pendingBlurSync = false
            if !parent.isFocused {
                DispatchQueue.main.async { self.parent.isFocused = true }
            }
            if let tv = textView as? CodegComposerTextView {
                publishScrollMetrics(tv)
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused {
                pendingBlurSync = true
                DispatchQueue.main.async { self.parent.isFocused = false }
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            guard let tv = textView as? CodegComposerTextView, !tv.isProgrammaticUpdate else { return }
            tv.updatePlaceholderVisibility()

            if tv.markedTextRange != nil {
                parent.text = tv.serializedText()
                recalcHeight(tv, revealCaret: true)
                return
            }

            if MentionAttributedCodec.hasUnconvertedMention(
                in: tv.attributedText,
                knownInvocations: parent.knownInvocations,
                requireTrailingBoundaryForInvocations: true
            ) {
                let savedOffset = tv.contentOffset
                let raw = tv.serializedText()
                let rawCursor = MentionAttributedCodec.rawUTF16Offset(
                    forDisplayOffset: tv.selectedRange.location,
                    in: tv.attributedText
                )
                let attr = MentionAttributedCodec.buildAttributedString(
                    from: raw,
                    font: tv.baseFont,
                    textColor: tv.baseTextColor,
                    isDark: tv.isDarkTheme,
                    maxAttachmentWidth: tv.maxMentionChipWidth(),
                    dimmedSuffixCount: parent.dimmedSuffixCount,
                    highlightCharIndex: parent.highlightCharIndex,
                    tintColor: tv.tintColor,
                    keysmithSpans: parent.keysmithSpans,
                    knownInvocations: parent.knownInvocations,
                    requireTrailingBoundaryForInvocations: true
                )
                let displayCursor = min(
                    MentionAttributedCodec.displayOffset(
                        forRawUTF16Offset: rawCursor,
                        in: raw,
                        knownInvocations: parent.knownInvocations,
                        requireTrailingBoundaryForInvocations: true
                    ),
                    attr.length
                )
                tv.isProgrammaticUpdate = true
                tv.attributedText = attr
                tv.selectedRange = NSRange(location: displayCursor, length: 0)
                tv.resetTypingAttributes()
                tv.ensureTextLayoutUpToDate()
                tv.restoreClampedContentOffset(savedOffset)
                tv.isProgrammaticUpdate = false
                tv.updatePlaceholderVisibility()
            } else {
                tv.resetTypingAttributes()
            }

            parent.text = tv.serializedText()
            reportCursor(tv)
            recalcHeight(tv, revealCaret: true)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard let tv = textView as? CodegComposerTextView, !tv.isProgrammaticUpdate else { return }
            guard tv.markedTextRange == nil else { return }
            tv.resetTypingAttributes()
            reportCursor(tv)
            if tv.isFirstResponder && !tv.isDragging && !tv.isDecelerating {
                tv.scrollCaretToVisibleSoon()
            }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard let tv = scrollView as? CodegComposerTextView else { return }
            publishScrollMetrics(tv)
        }

        func handleBoundsLayoutChange(_ tv: CodegComposerTextView) {
            recalcHeight(tv, revealCaret: tv.isFirstResponder && !tv.isDragging && !tv.isDecelerating)
        }

        private func reportCursor(_ tv: CodegComposerTextView) {
            let rawCursor = MentionAttributedCodec.rawUTF16Offset(
                forDisplayOffset: tv.selectedRange.location,
                in: tv.attributedText
            )
            guard rawCursor != lastReportedCursor else { return }
            lastReportedCursor = rawCursor
            DispatchQueue.main.async {
                guard self.lastReportedCursor == rawCursor else { return }
                self.parent.onCursorChange?(rawCursor)
            }
        }

        func recalcHeight(_ textView: CodegComposerTextView, revealCaret: Bool = false) {
            let width = textView.bounds.width > 20 ? textView.bounds.width : 260
            textView.ensureTextLayoutUpToDate()
            let fitting = textView.measuredContentHeight(forWidth: width)
            let minH: CGFloat = 34
            let maxH: CGFloat = max(minH, parent.maxHeight)
            let clamped = min(maxH, max(minH, fitting))
            let overflowing = fitting > maxH + 1.5
            textView.isScrollEnabled = true
            textView.alwaysBounceVertical = overflowing
            textView.updateMeasuredHeight(fitting)
            if abs(parent.measuredHeight - clamped) > 0.5 {
                DispatchQueue.main.async {
                    self.parent.measuredHeight = clamped
                }
            }
            publishScrollMetrics(textView, overrideContentHeight: fitting, overrideVisibleHeight: textView.bounds.height > 1 ? textView.bounds.height : clamped)
            if revealCaret {
                textView.scrollCaretToVisibleSoon()
            }
        }

        func publishScrollMetrics(
            _ tv: CodegComposerTextView,
            overrideContentHeight: CGFloat? = nil,
            overrideVisibleHeight: CGFloat? = nil
        ) {
            let visibleH = overrideVisibleHeight ?? tv.bounds.height
            let contentH = max(overrideContentHeight ?? tv.contentSize.height, tv.contentSize.height)
            let metrics = ComposerScrollMetrics(
                contentHeight: contentH,
                visibleHeight: visibleH,
                contentOffsetY: tv.contentOffset.y
            )
            tv.alwaysBounceVertical = metrics.isOverflowing
            guard !metrics.isApproximatelyEqual(to: lastReportedScrollMetrics) else { return }
            lastReportedScrollMetrics = metrics
            DispatchQueue.main.async {
                self.parent.onScrollMetricsChange?(metrics)
            }
        }
    }
}

final class CodegComposerTextView: UITextView, UIGestureRecognizerDelegate {
    var onPastePayloads: (([PastedPayload]) -> Void)?
    var onTapKeysmithSpan: ((KsRewriteSpan) -> Void)?
    var onBoundsChanged: (() -> Void)?
    var baseFont: UIFont = UIFont.systemFont(ofSize: 15.5)
    var baseTextColor: UIColor = .label
    var isDarkTheme: Bool = true
    var lastAppliedCursorNonce: Int = 0
    var lastAppliedMaxHeight: CGFloat = 132
    private var lastLayoutSize: CGSize = .zero

    struct RenderStyle: Equatable {
        let dark: Bool
        let text: UIColor
        let tint: UIColor
        let dimmed: Int
        let highlight: Int?
        let keysmithSpans: [KsRewriteSpan]
        let knownInvocations: Set<String>
    }
    var lastRenderedStyleKey: RenderStyle?
    var isProgrammaticUpdate = false

    private let placeholderLabel: UILabel = {
        let label = UILabel()
        label.font = UIFont.systemFont(ofSize: 15.5)
        label.numberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    var placeholderText: String = "" {
        didSet {
            placeholderLabel.text = placeholderText
            updatePlaceholderVisibility()
        }
    }

    var placeholderColor: UIColor = .secondaryLabel {
        didSet { placeholderLabel.textColor = placeholderColor }
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        setupPlaceholder()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupPlaceholder()
    }

    private var measuredSize = CGSize.zero

    func updateMeasuredHeight(_ height: CGFloat) {
        guard bounds.width > 20, height.isFinite else { return }
        measuredSize = CGSize(width: bounds.width, height: height)
        let targetHeight = max(height, bounds.height)
        if abs(contentSize.height - targetHeight) > 0.5 {
            contentSize = CGSize(width: bounds.width, height: targetHeight)
        }
    }

    override func layoutSubviews() {
        // TextKit can report a transient zero scroll range during layout and reset the offset.
        let before = contentOffset
        let wasScrollable = before.y > 0 && before.y <= contentSize.height - bounds.height + 0.5
        super.layoutSubviews()
        if abs(bounds.width - lastLayoutSize.width) > 0.5 || abs(bounds.height - lastLayoutSize.height) > 0.5 {
            lastLayoutSize = bounds.size
            ensureTextLayoutUpToDate()
            onBoundsChanged?()
        }
        if measuredSize.width == bounds.width, measuredSize.height > bounds.height {
            if contentSize.height < measuredSize.height - 0.5 {
                updateMeasuredHeight(measuredSize.height)
            }
            if wasScrollable && contentOffset.y == 0 && !isProgrammaticUpdate {
                restoreClampedContentOffset(before)
            }
        }
    }

    func ensureTextLayoutUpToDate() {
        if let tlm = textLayoutManager {
            tlm.ensureLayout(for: tlm.documentRange)
        }
    }

    func measuredContentHeight(forWidth width: CGFloat) -> CGFloat {
        let targetWidth = max(20, width)
        let fitting = sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
        return ceil(max(34, fitting.height))
    }

    func restoreClampedContentOffset(_ previous: CGPoint) {
        let maxY = max(0, contentSize.height - bounds.height)
        let clampedY = min(max(0, previous.y), maxY)
        setContentOffset(CGPoint(x: 0, y: clampedY), animated: false)
    }

    func scrollCaretToVisibleSoon() {
        let range = selectedRange
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isDragging, !self.isDecelerating else { return }
            guard range.location <= self.attributedText.length else { return }
            self.ensureTextLayoutUpToDate()
            if let start = self.position(from: self.beginningOfDocument, offset: range.location) {
                let rect = self.caretRect(for: start).insetBy(dx: 0, dy: -6)
                if rect.origin.y.isFinite && rect.height.isFinite && rect.height > 0 {
                    self.scrollRectToVisible(rect, animated: false)
                    return
                }
            }
            self.scrollRangeToVisible(range)
        }
    }

    private func setupPlaceholder() {
        addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            placeholderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            placeholderLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            placeholderLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleKeysmithTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        addGestureRecognizer(tap)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    @objc private func handleKeysmithTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended,
              let onTapKeysmithSpan,
              attributedText.length > 0 else { return }
        let point = recognizer.location(in: self)
        guard let span = keysmithSpan(at: point) else { return }
        onTapKeysmithSpan(span)
    }

    func keysmithSpan(at point: CGPoint) -> KsRewriteSpan? {
        guard attributedText.length > 0 else { return nil }
        guard let textPosition = closestPosition(to: point) else { return nil }
        let offset = offset(from: beginningOfDocument, to: textPosition)
        let candidateIndices = [offset, offset - 1].filter { $0 >= 0 && $0 < attributedText.length }
        for idx in candidateIndices {
            guard let span = attributedText.attribute(.codegKeysmithSpan, at: idx, effectiveRange: nil) as? KsRewriteSpan else {
                continue
            }
            if let startPos = position(from: beginningOfDocument, offset: idx),
               let endPos = position(from: startPos, offset: 1),
               let range = textRange(from: startPos, to: endPos) {
                let rect = firstRect(for: range).insetBy(dx: -8, dy: -8)
                if rect.contains(point) {
                    return span
                }
            }
        }
        return nil
    }

    func resetTypingAttributes() {
        typingAttributes = [
            .font: baseFont,
            .foregroundColor: baseTextColor,
        ]
    }

    func updatePlaceholderVisibility() {
        placeholderLabel.isHidden = attributedText.length > 0
    }

    func serializedText() -> String {
        MentionAttributedCodec.serialize(attributedText)
    }

    func serializedSelection() -> String? {
        guard selectedRange.length > 0,
              selectedRange.location + selectedRange.length <= attributedText.length else {
            return nil
        }
        let slice = attributedText.attributedSubstring(from: selectedRange)
        return MentionAttributedCodec.serialize(slice)
    }

    func maxMentionChipWidth() -> CGFloat {
        let usable = bounds.width > 60
            ? bounds.width - textContainerInset.left - textContainerInset.right - textContainer.lineFragmentPadding * 2 - 8
            : 260
        return max(110, usable)
    }

    override func copy(_ sender: Any?) {
        if let raw = serializedSelection() {
            UIPasteboard.general.string = raw
            return
        }
        super.copy(sender)
    }

    override func cut(_ sender: Any?) {
        guard let raw = serializedSelection() else {
            super.cut(sender)
            return
        }
        UIPasteboard.general.string = raw
        if let textRange = selectedTextRange {
            replace(textRange, withText: "")
        } else {
            let loc = selectedRange.location
            let mutable = NSMutableAttributedString(attributedString: attributedText)
            mutable.deleteCharacters(in: selectedRange)
            attributedText = mutable
            selectedRange = NSRange(location: loc, length: 0)
            resetTypingAttributes()
            delegate?.textViewDidChange?(self)
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponderStandardEditActions.paste(_:)) {
            let pb = UIPasteboard.general
            if pb.hasImages || pb.hasURLs || pb.hasStrings || !pb.itemProviders.isEmpty {
                return true
            }
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        let pb = UIPasteboard.general
        let providers = pb.itemProviders

        let mediaOrFileProviders = providers.filter { provider in
            Self.hasNonPlainTextAttachment(provider)
        }
        if !mediaOrFileProviders.isEmpty {
            Task { @MainActor [weak self] in
                var payloads: [PastedPayload] = []
                for provider in mediaOrFileProviders {
                    if let payload = await Self.loadPayload(from: provider) {
                        payloads.append(payload)
                    }
                }
                if !payloads.isEmpty {
                    self?.onPastePayloads?(payloads)
                } else {
                    self?.performDefaultPaste()
                }
            }
            return
        }

        if pb.hasImages, let images = pb.images, !images.isEmpty {
            var payloads: [PastedPayload] = []
            for img in images {
                if let data = img.jpegData(compressionQuality: 0.9) {
                    payloads.append(PastedPayload(
                        data: data,
                        fileName: "paste-\(UUID().uuidString.prefix(6)).jpg",
                        mimeType: "image/jpeg"
                    ))
                }
            }
            if !payloads.isEmpty {
                onPastePayloads?(payloads)
                return
            }
        }

        super.paste(sender)
    }

    private func performDefaultPaste() {
        super.paste(nil)
    }

    private static func hasNonPlainTextAttachment(_ provider: NSItemProvider) -> Bool {
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            return true
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            return true
        }
        for id in provider.registeredTypeIdentifiers {
            guard let ut = UTType(id) else { continue }
            if ut.conforms(to: .pdf) || ut.conforms(to: .archive) || ut.conforms(to: .movie)
                || ut.conforms(to: .audio) || ut.conforms(to: .spreadsheet) || ut.conforms(to: .presentation)
                || ut.conforms(to: .sourceCode) || ut.conforms(to: .json) || ut.conforms(to: .log) {
                return true
            }
        }
        return false
    }

    private static func loadPayload(from provider: NSItemProvider) async -> PastedPayload? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            if let payload = await loadFileURL(provider: provider) {
                return payload
            }
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            if let data = await loadDataRepresentation(provider: provider, typeIdentifier: UTType.png.identifier) {
                let name = suggestedOrDefault(provider, ext: "png", prefix: "image")
                return PastedPayload(data: data, fileName: name, mimeType: "image/png")
            }
            if let data = await loadDataRepresentation(provider: provider, typeIdentifier: UTType.jpeg.identifier) {
                let name = suggestedOrDefault(provider, ext: "jpg", prefix: "image")
                return PastedPayload(data: data, fileName: name, mimeType: "image/jpeg")
            }
            if let data = await loadDataRepresentation(provider: provider, typeIdentifier: UTType.image.identifier) {
                let name = suggestedOrDefault(provider, ext: "jpg", prefix: "image")
                return PastedPayload(data: data, fileName: name, mimeType: "image/jpeg")
            }
        }

        for id in provider.registeredTypeIdentifiers {
            guard let ut = UTType(id), !ut.conforms(to: .plainText), !ut.conforms(to: .utf8PlainText) else { continue }
            if let data = await loadDataRepresentation(provider: provider, typeIdentifier: id), !data.isEmpty {
                let ext = ut.preferredFilenameExtension ?? "bin"
                let name = suggestedOrDefault(provider, ext: ext, prefix: "file")
                return PastedPayload(data: data, fileName: name, mimeType: ut.preferredMIMEType)
            }
        }
        return nil
    }

    private static func loadFileURL(provider: NSItemProvider) async -> PastedPayload? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.item.identifier) { url, _ in
                guard let url, let data = try? Data(contentsOf: url), !data.isEmpty else {
                    continuation.resume(returning: nil)
                    return
                }
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                let name = url.lastPathComponent.isEmpty ? "file-\(UUID().uuidString.prefix(6))" : url.lastPathComponent
                continuation.resume(returning: PastedPayload(data: data, fileName: name, mimeType: mime))
            }
        }
    }

    private static func loadDataRepresentation(provider: NSItemProvider, typeIdentifier: String) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    private static func suggestedOrDefault(_ provider: NSItemProvider, ext: String, prefix: String) -> String {
        if let suggested = provider.suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines), !suggested.isEmpty {
            if (suggested as NSString).pathExtension.isEmpty {
                return "\(suggested).\(ext)"
            }
            return suggested
        }
        return "\(prefix)-\(UUID().uuidString.prefix(6)).\(ext)"
    }
}
