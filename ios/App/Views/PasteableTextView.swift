import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PastedPayload {
    let data: Data
    let fileName: String
    let mimeType: String?
}

/// Auto-growing UITextView wrapper supporting native iOS 15+ image & file pasting directly inside the input box.
struct PasteableTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    @Binding var measuredHeight: CGFloat
    var placeholder: String
    var textColor: UIColor
    var placeholderColor: UIColor
    var tintColor: UIColor
    var dimmedSuffixCount: Int = 0
    var highlightCharIndex: Int? = nil
    var onPastePayloads: ([PastedPayload]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> CodegComposerTextView {
        let tv = CodegComposerTextView()
        tv.backgroundColor = .clear
        tv.font = UIFont.systemFont(ofSize: 15.5)
        tv.textColor = textColor
        tv.tintColor = tintColor
        tv.textContainerInset = UIEdgeInsets(top: 6, left: 2, bottom: 6, right: 2)
        tv.textContainer.lineFragmentPadding = 4
        tv.isScrollEnabled = false
        tv.showsVerticalScrollIndicator = false
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.delegate = context.coordinator
        tv.onPastePayloads = { payloads in
            context.coordinator.parent.onPastePayloads(payloads)
        }
        tv.placeholderText = placeholder
        tv.placeholderColor = placeholderColor
        return tv
    }

    func updateUIView(_ uiView: CodegComposerTextView, context: Context) {
        context.coordinator.parent = self
        uiView.tintColor = tintColor
        uiView.placeholderText = placeholder
        uiView.placeholderColor = placeholderColor
        let needsStyledRender = dimmedSuffixCount > 0 || highlightCharIndex != nil
        if needsStyledRender {
            let nsText = text as NSString
            let totalChars = text.count
            let clampedDim = min(max(0, dimmedSuffixCount), totalChars)
            let committedCharEnd = max(0, totalChars - clampedDim)
            let baseFont = uiView.font ?? UIFont.systemFont(ofSize: 15.5)
            let attr = NSMutableAttributedString(
                string: text,
                attributes: [
                    .font: baseFont,
                    .foregroundColor: textColor,
                ]
            )
            if clampedDim > 0, committedCharEnd < totalChars {
                let startIdx = text.index(text.startIndex, offsetBy: committedCharEnd)
                let dimRange = NSRange(startIdx..<text.endIndex, in: text)
                if dimRange.location != NSNotFound && dimRange.length > 0 {
                    attr.addAttribute(.foregroundColor, value: textColor.withAlphaComponent(0.42), range: dimRange)
                }
            }
            if let hi = highlightCharIndex, hi >= 0, hi < totalChars {
                let startIdx = text.index(text.startIndex, offsetBy: max(0, hi - 1))
                let endIdx = text.index(text.startIndex, offsetBy: min(totalChars, hi + 1))
                let hiRange = NSRange(startIdx..<endIdx, in: text)
                if hiRange.location != NSNotFound && hiRange.length > 0 {
                    attr.addAttribute(.foregroundColor, value: tintColor, range: hiRange)
                }
            }
            let prevSelected = uiView.selectedRange
            uiView.attributedText = attr
            if prevSelected.location <= nsText.length {
                uiView.selectedRange = NSRange(location: min(prevSelected.location, nsText.length), length: 0)
            }
            uiView.typingAttributes = [
                .font: baseFont,
                .foregroundColor: textColor,
            ]
            uiView.wasStyledAttributed = true
            uiView.updatePlaceholderVisibility()
            context.coordinator.recalcHeight(uiView)
        } else {
            if uiView.wasStyledAttributed || uiView.text != text {
                let prevSelected = uiView.selectedRange
                uiView.wasStyledAttributed = false
                uiView.textColor = textColor
                uiView.text = text
                let len = (text as NSString).length
                if prevSelected.location <= len {
                    uiView.selectedRange = NSRange(location: prevSelected.location, length: 0)
                }
                uiView.typingAttributes = [
                    .font: uiView.font ?? UIFont.systemFont(ofSize: 15.5),
                    .foregroundColor: textColor,
                ]
                uiView.updatePlaceholderVisibility()
                context.coordinator.recalcHeight(uiView)
            } else {
                uiView.textColor = textColor
            }
        }
        if isFocused, !uiView.isFirstResponder {
            DispatchQueue.main.async { uiView.becomeFirstResponder() }
        } else if !isFocused, uiView.isFirstResponder {
            DispatchQueue.main.async { uiView.resignFirstResponder() }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: PasteableTextView

        init(_ parent: PasteableTextView) {
            self.parent = parent
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused {
                DispatchQueue.main.async { self.parent.isFocused = true }
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused {
                DispatchQueue.main.async { self.parent.isFocused = false }
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text ?? ""
            (textView as? CodegComposerTextView)?.updatePlaceholderVisibility()
            recalcHeight(textView)
        }

        func recalcHeight(_ textView: UITextView) {
            let width = textView.bounds.width > 20 ? textView.bounds.width : 260
            let fitting = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            let minH: CGFloat = 34
            let maxH: CGFloat = 132
            let clamped = min(maxH, max(minH, fitting.height))
            textView.isScrollEnabled = fitting.height > maxH
            if abs(parent.measuredHeight - clamped) > 0.5 {
                DispatchQueue.main.async {
                    self.parent.measuredHeight = clamped
                }
            }
        }
    }
}

final class CodegComposerTextView: UITextView {
    var onPastePayloads: (([PastedPayload]) -> Void)?
    var wasStyledAttributed = false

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

    private func setupPlaceholder() {
        addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            placeholderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            placeholderLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            placeholderLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),
        ])
    }

    func updatePlaceholderVisibility() {
        placeholderLabel.isHidden = !(text ?? "").isEmpty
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

        // 1. Check for copied files or images via NSItemProvider (iOS 15+ Files/Photos/Screenshots/Safari)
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

        // 2. Fallback direct UIPasteboard.images check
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

        // 3. Regular text paste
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
        // Prefer file representation for generic files & original file names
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
