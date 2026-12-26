import CoreImage
import SwiftUI
import UIKit

// MARK: - Native 120Hz UIScrollView Pinch-to-Zoom + Double-Tap Image Viewer

struct ZoomableImageScrollView: UIViewRepresentable {
    let image: UIImage
    var drag: (CGSize, CGPoint?) -> Void
    @Environment(\.photoOrigin) private var origin

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 6.0
        scrollView.bouncesZoom = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(imageView)

        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            imageView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
        ])

        context.coordinator.imageView = imageView
        context.coordinator.scrollView = scrollView

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        scrollView.alwaysBounceVertical = true
        scrollView.alwaysBounceHorizontal = true
        scrollView.bounces = true
        scrollView.panGestureRecognizer.addTarget(context.coordinator, action: #selector(Coordinator.drag(_:)))

        return scrollView
    }

    func updateUIView(_ uiView: UIScrollView, context: Context) {
        context.coordinator.update = drag
        origin?.detail = context.coordinator.imageView
        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
            uiView.setZoomScale(1.0, animated: false)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        weak var scrollView: UIScrollView?
        var update: ((CGSize, CGPoint?) -> Void)?
        private var tracking = false
        private var zoomedPan = false

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            if scrollView.zoomScale == 1, !scrollView.isZooming, scrollView.contentOffset != .zero {
                scrollView.contentOffset = .zero
            }
        }

        @objc func drag(_ pan: UIPanGestureRecognizer) {
            guard let scrollView else { return }
            if pan.state == .began {
                tracking = pan.numberOfTouches == 1
                zoomedPan = scrollView.zoomScale > 1.01
            }
            guard tracking else { return }
            if pan.numberOfTouches > 1 || scrollView.isZooming || pan.state == .cancelled || pan.state == .failed {
                tracking = false
                update?(.zero, .zero)
                return
            }
            let delta = pan.translation(in: scrollView.window)
            let ended = pan.state == .ended
            if ended { tracking = false }
            if zoomedPan {
                // Keep panning a magnified photo; a deliberate long vertical throw still exits.
                guard ended, abs(delta.y) > scrollView.bounds.height * 0.25,
                      abs(delta.y) > abs(delta.x) * 2 else { return }
            }
            update?(CGSize(width: delta.x, height: delta.y), ended ? pan.velocity(in: scrollView.window) : nil)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView, let imageView else { return }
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
    }
}

// MARK: - Fullscreen Image Lightbox (Zoom + Optional Temp Editor Entry)

struct ImageAttachmentLightbox: View {
    let image: UIImage
    let title: String
    var onEditImage: ((UIImage) -> Void)?
    var onClose: () -> Void

    @State private var showEditor = false
    @State private var activeImage: UIImage

    init(image: UIImage, title: String, onEditImage: ((UIImage) -> Void)? = nil, onClose: @escaping () -> Void) {
        self.image = image
        self.title = title
        self.onEditImage = onEditImage
        self.onClose = onClose
        self._activeImage = State(initialValue: image)
    }

    var body: some View {
        PhotoZoomStage(image: activeImage, onClose: onClose) { drag in
            ZoomableImageScrollView(image: activeImage, drag: drag)
        } controls: { close in
            VStack {
                HStack(spacing: 12) {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(.white.opacity(0.16), in: Circle())
                    }

                    Text(title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer()

                    if onEditImage != nil {
                        Button {
                            showEditor = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "pencil.tip.crop.circle")
                                    .font(.system(size: 14, weight: .semibold))
                                Text("编辑")
                                    .font(.system(size: 13.5, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .background(Color(red: 0.88, green: 0.48, blue: 0.32), in: Capsule())
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                Spacer()

                Text("双指捏合或双击缩放 · 上下拖动退出")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.bottom, 16)
            }
        }
        .fullScreenCover(isPresented: $showEditor) {
            ImageAnnotationEditorSheet(
                sourceImage: activeImage,
                onSave: { edited in
                    activeImage = edited
                    showEditor = false
                    onEditImage?(edited)
                },
                onCancel: {
                    showEditor = false
                }
            )
        }
    }
}

// MARK: - Temporary Image Editor (Pen, Arrow, Rect, Mosaic, Rotate, Crop, Undo)

enum ImageEditTool: String, CaseIterable, Identifiable {
    case pen = "画笔"
    case arrow = "箭头"
    case rect = "框选"
    case mosaic = "马赛克"
    case crop = "裁剪"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .pen: return "scribble.variable"
        case .arrow: return "arrow.up.right"
        case .rect: return "rectangle"
        case .mosaic: return "checkerboard.rectangle"
        case .crop: return "crop"
        }
    }
}

private struct ImageStroke: Identifiable {
    let id = UUID()
    let tool: ImageEditTool
    let color: UIColor
    let lineWidth: CGFloat // normalized to image width
    var points: [CGPoint] // normalized 0...1 in image coordinates
}

struct ImageAnnotationEditorSheet: View {
    let sourceImage: UIImage
    var onSave: (UIImage) -> Void
    var onCancel: () -> Void

    @State private var workingImage: UIImage
    @State private var selectedTool: ImageEditTool = .pen
    @State private var selectedColorIndex = 0
    @State private var strokeScale: CGFloat = 0.008
    @State private var strokes: [ImageStroke] = []
    @State private var activeStroke: ImageStroke?
    @State private var cropRect: CGRect = CGRect(x: 0.08, y: 0.08, width: 0.84, height: 0.84)
    @State private var imageFrame: CGRect = .zero

    private let paletteColors: [(name: String, ui: UIColor, swift: Color)] = [
        ("红", UIColor(red: 0.96, green: 0.28, blue: 0.25, alpha: 1), Color(red: 0.96, green: 0.28, blue: 0.25)),
        ("橙", UIColor(red: 0.95, green: 0.56, blue: 0.20, alpha: 1), Color(red: 0.95, green: 0.56, blue: 0.20)),
        ("黄", UIColor(red: 0.98, green: 0.82, blue: 0.18, alpha: 1), Color(red: 0.98, green: 0.82, blue: 0.18)),
        ("绿", UIColor(red: 0.22, green: 0.80, blue: 0.42, alpha: 1), Color(red: 0.22, green: 0.80, blue: 0.42)),
        ("蓝", UIColor(red: 0.24, green: 0.58, blue: 0.98, alpha: 1), Color(red: 0.24, green: 0.58, blue: 0.98)),
        ("白", .white, .white),
    ]

    init(sourceImage: UIImage, onSave: @escaping (UIImage) -> Void, onCancel: @escaping () -> Void) {
        self.sourceImage = sourceImage
        self.onSave = onSave
        self.onCancel = onCancel
        self._workingImage = State(initialValue: sourceImage.normalizedOrientation())
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            canvasStage
            bottomToolbar
        }
        .background(Color.black.ignoresSafeArea())
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button("取消", action: onCancel)
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.85))
                .frame(minHeight: 40)

            Spacer()

            Button {
                if !strokes.isEmpty { strokes.removeLast() }
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(strokes.isEmpty ? .white.opacity(0.3) : .white)
                    .frame(width: 36, height: 36)
            }
            .disabled(strokes.isEmpty)

            Button {
                rotate90()
            } label: {
                Image(systemName: "rotate.right")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
            }

            Button {
                workingImage = sourceImage.normalizedOrientation()
                strokes = []
                cropRect = CGRect(x: 0.08, y: 0.08, width: 0.84, height: 0.84)
            } label: {
                Text("重置")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 8)
                    .frame(minHeight: 36)
            }

            Button {
                let rendered = renderFinalImage()
                onSave(rendered)
            } label: {
                Text("完成")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(Color(red: 0.88, green: 0.48, blue: 0.32), in: Capsule())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(white: 0.08))
    }

    private var canvasStage: some View {
        GeometryReader { geo in
            let fitted = Self.aspectFitRect(imageSize: workingImage.size, containerSize: geo.size)
            ZStack(alignment: .topLeading) {
                Color.black

                Image(uiImage: workingImage)
                    .resizable()
                    .frame(width: fitted.width, height: fitted.height)
                    .position(x: fitted.midX, y: fitted.midY)

                Canvas { context, _ in
                    let all = activeStroke.map { strokes + [$0] } ?? strokes
                    for stroke in all {
                        drawStrokeOnCanvas(stroke, in: fitted, context: &context)
                    }
                }
                .allowsHitTesting(false)

                if selectedTool == .crop {
                    cropOverlay(in: fitted)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard fitted.width > 1, fitted.height > 1 else { return }
                        let pt = CGPoint(
                            x: min(1, max(0, (value.location.x - fitted.minX) / fitted.width)),
                            y: min(1, max(0, (value.location.y - fitted.minY) / fitted.height))
                        )
                        if selectedTool == .crop {
                            let start = CGPoint(
                                x: min(1, max(0, (value.startLocation.x - fitted.minX) / fitted.width)),
                                y: min(1, max(0, (value.startLocation.y - fitted.minY) / fitted.height))
                            )
                            let minX = min(start.x, pt.x)
                            let minY = min(start.y, pt.y)
                            let w = max(0.08, abs(pt.x - start.x))
                            let h = max(0.08, abs(pt.y - start.y))
                            cropRect = CGRect(x: minX, y: minY, width: min(1 - minX, w), height: min(1 - minY, h))
                        } else {
                            if activeStroke == nil {
                                activeStroke = ImageStroke(
                                    tool: selectedTool,
                                    color: paletteColors[selectedColorIndex].ui,
                                    lineWidth: strokeScale,
                                    points: [pt]
                                )
                            } else if selectedTool == .pen {
                                activeStroke?.points.append(pt)
                            } else {
                                if let first = activeStroke?.points.first {
                                    activeStroke?.points = [first, pt]
                                }
                            }
                        }
                    }
                    .onEnded { _ in
                        if let done = activeStroke {
                            strokes.append(done)
                            activeStroke = nil
                        }
                    }
            )
            .onAppear { imageFrame = fitted }
            .onChange(of: geo.size) { _, _ in imageFrame = fitted }
        }
        .padding(12)
    }

    private func cropOverlay(in fitted: CGRect) -> some View {
        let box = CGRect(
            x: fitted.minX + cropRect.minX * fitted.width,
            y: fitted.minY + cropRect.minY * fitted.height,
            width: cropRect.width * fitted.width,
            height: cropRect.height * fitted.height
        )
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(fitted)
                path.addRect(box)
            }
            .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            Rectangle()
                .stroke(Color.white, lineWidth: 1.8)
                .frame(width: box.width, height: box.height)
                .position(x: box.midX, y: box.midY)
                .allowsHitTesting(false)
        }
    }

    private var bottomToolbar: some View {
        VStack(spacing: 12) {
            if selectedTool == .crop {
                HStack(spacing: 12) {
                    Text("在图片上拖动框选裁剪区域")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                    Spacer()
                    Button("应用裁剪") {
                        applyCrop()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(Color(red: 0.88, green: 0.48, blue: 0.32), in: Capsule())
                }
                .padding(.horizontal, 16)
            } else if selectedTool != .mosaic {
                HStack(spacing: 14) {
                    ForEach(Array(paletteColors.enumerated()), id: \.offset) { idx, item in
                        Button {
                            selectedColorIndex = idx
                        } label: {
                            Circle()
                                .fill(item.swift)
                                .frame(width: 24, height: 24)
                                .overlay(
                                    Circle()
                                        .stroke(.white, lineWidth: selectedColorIndex == idx ? 2.5 : 0.6)
                                        .padding(-3)
                                )
                        }
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        ForEach([0.005, 0.009, 0.015], id: \.self) { size in
                            let dot = CGFloat(size) * 900
                            Button {
                                strokeScale = CGFloat(size)
                            } label: {
                                Circle()
                                    .fill(abs(strokeScale - CGFloat(size)) < 0.001 ? Color.white : Color.white.opacity(0.35))
                                    .frame(width: dot, height: dot)
                                    .frame(width: 24, height: 24)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            } else {
                Text("在图片上拖动矩形区域进行马赛克打码")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.75))
            }

            HStack(spacing: 0) {
                ForEach(ImageEditTool.allCases) { tool in
                    let active = selectedTool == tool
                    Button {
                        selectedTool = tool
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: tool.icon)
                                .font(.system(size: 16, weight: .medium))
                            Text(tool.rawValue)
                                .font(.system(size: 11, weight: active ? .semibold : .regular))
                        }
                        .foregroundStyle(active ? Color(red: 0.88, green: 0.48, blue: 0.32) : .white.opacity(0.75))
                        .frame(maxWidth: .infinity, minHeight: 46)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
        .padding(.top, 10)
        .background(Color(white: 0.09).ignoresSafeArea(edges: .bottom))
    }

    private func drawStrokeOnCanvas(_ stroke: ImageStroke, in rect: CGRect, context: inout GraphicsContext) {
        let pts = stroke.points.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height) }
        let width = max(2, stroke.lineWidth * rect.width)
        let color = Color(stroke.color)

        switch stroke.tool {
        case .pen:
            guard pts.count >= 2 else { return }
            var path = Path()
            path.move(to: pts[0])
            for p in pts.dropFirst() { path.addLine(to: p) }
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        case .rect:
            guard let p0 = pts.first, let p1 = pts.last else { return }
            let box = CGRect(x: min(p0.x, p1.x), y: min(p0.y, p1.y), width: abs(p1.x - p0.x), height: abs(p1.y - p0.y))
            context.stroke(Path(roundedRect: box, cornerRadius: 3), with: .color(color), lineWidth: width)
        case .arrow:
            guard let p0 = pts.first, let p1 = pts.last else { return }
            let path = Self.arrowPath(from: p0, to: p1, headLength: max(14, width * 4.2))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        case .mosaic:
            guard let p0 = pts.first, let p1 = pts.last else { return }
            let box = CGRect(x: min(p0.x, p1.x), y: min(p0.y, p1.y), width: abs(p1.x - p0.x), height: abs(p1.y - p0.y))
            let cell: CGFloat = 10
            var row = 0
            var y = box.minY
            while y < box.maxY {
                var col = 0
                var x = box.minX
                while x < box.maxX {
                    let tile = CGRect(x: x, y: y, width: min(cell, box.maxX - x), height: min(cell, box.maxY - y))
                    let shade = (row + col) % 2 == 0 ? Color.gray.opacity(0.82) : Color(white: 0.25).opacity(0.88)
                    context.fill(Path(tile), with: .color(shade))
                    x += cell
                    col += 1
                }
                y += cell
                row += 1
            }
        case .crop:
            break
        }
    }

    private func rotate90() {
        let base = renderFinalImage()
        let newSize = CGSize(width: base.size.height, height: base.size.width)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let rotated = UIGraphicsImageRenderer(size: newSize, format: format).image { ctx in
            ctx.cgContext.translateBy(x: newSize.width / 2, y: newSize.height / 2)
            ctx.cgContext.rotate(by: .pi / 2)
            base.draw(in: CGRect(x: -base.size.width / 2, y: -base.size.height / 2, width: base.size.width, height: base.size.height))
        }
        workingImage = rotated
        strokes = []
    }

    private func applyCrop() {
        let base = renderFinalImage()
        guard let cg = base.cgImage else { return }
        let pixelRect = CGRect(
            x: cropRect.minX * CGFloat(cg.width),
            y: cropRect.minY * CGFloat(cg.height),
            width: cropRect.width * CGFloat(cg.width),
            height: cropRect.height * CGFloat(cg.height)
        ).integral
        guard pixelRect.width >= 16, pixelRect.height >= 16, let cropped = cg.cropping(to: pixelRect) else { return }
        workingImage = UIImage(cgImage: cropped, scale: 1, orientation: .up)
        strokes = []
        cropRect = CGRect(x: 0.08, y: 0.08, width: 0.84, height: 0.84)
        selectedTool = .pen
    }

    private func renderFinalImage() -> UIImage {
        let size = workingImage.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let hasMosaic = strokes.contains(where: { $0.tool == .mosaic })
        let pixellated: UIImage? = hasMosaic ? Self.makePixellated(workingImage) : nil

        return UIGraphicsImageRenderer(size: size, format: format).image { rendererCtx in
            let cg = rendererCtx.cgContext
            workingImage.draw(in: CGRect(origin: .zero, size: size))

            for stroke in strokes {
                let pts = stroke.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
                let width = max(2, stroke.lineWidth * size.width)
                cg.setStrokeColor(stroke.color.cgColor)
                cg.setLineWidth(width)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)

                switch stroke.tool {
                case .pen:
                    guard pts.count >= 2 else { continue }
                    cg.beginPath()
                    cg.move(to: pts[0])
                    for p in pts.dropFirst() { cg.addLine(to: p) }
                    cg.strokePath()
                case .rect:
                    guard let p0 = pts.first, let p1 = pts.last else { continue }
                    let box = CGRect(x: min(p0.x, p1.x), y: min(p0.y, p1.y), width: abs(p1.x - p0.x), height: abs(p1.y - p0.y))
                    cg.stroke(box)
                case .arrow:
                    guard let p0 = pts.first, let p1 = pts.last else { continue }
                    let path = Self.arrowPath(from: p0, to: p1, headLength: max(18, width * 4.2))
                    cg.addPath(path.cgPath)
                    cg.strokePath()
                case .mosaic:
                    guard let p0 = pts.first, let p1 = pts.last else { continue }
                    let box = CGRect(x: min(p0.x, p1.x), y: min(p0.y, p1.y), width: abs(p1.x - p0.x), height: abs(p1.y - p0.y))
                    if let pixellated {
                        cg.saveGState()
                        cg.clip(to: box)
                        pixellated.draw(in: CGRect(origin: .zero, size: size))
                        cg.restoreGState()
                    }
                case .crop:
                    break
                }
            }
        }
    }

    private static func makePixellated(_ image: UIImage) -> UIImage? {
        guard let ci = CIImage(image: image) else { return nil }
        let filter = CIFilter(name: "CIPixellate")
        filter?.setValue(ci, forKey: kCIInputImageKey)
        let blockSize = max(14, min(image.size.width, image.size.height) / 36)
        filter?.setValue(blockSize, forKey: kCIInputScaleKey)
        guard let output = filter?.outputImage else { return nil }
        let context = CIContext(options: nil)
        guard let cg = context.createCGImage(output, from: ci.extent) else { return nil }
        return UIImage(cgImage: cg, scale: 1, orientation: .up)
    }

    private static func arrowPath(from p0: CGPoint, to p1: CGPoint, headLength: CGFloat) -> Path {
        var path = Path()
        path.move(to: p0)
        path.addLine(to: p1)
        let angle = atan2(p1.y - p0.y, p1.x - p0.x)
        let spread: CGFloat = .pi / 6
        let left = CGPoint(x: p1.x - headLength * cos(angle - spread), y: p1.y - headLength * sin(angle - spread))
        let right = CGPoint(x: p1.x - headLength * cos(angle + spread), y: p1.y - headLength * sin(angle + spread))
        path.move(to: p1)
        path.addLine(to: left)
        path.move(to: p1)
        path.addLine(to: right)
        return path
    }

    private static func aspectFitRect(imageSize: CGSize, containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(x: (containerSize.width - w) / 2, y: (containerSize.height - h) / 2, width: w, height: h)
    }
}

extension UIImage {
    func normalizedOrientation() -> UIImage {
        if imageOrientation == .up { return self }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: size))
        }
    }
}


struct PreviewablePhoto<Thumbnail: View>: View {
    let image: UIImage
    let title: String
    var radius: CGFloat = 10
    var fitted = false
    @ViewBuilder var thumbnail: () -> Thumbnail
    @State private var origin = PhotoOrigin()
    @State private var selection: PhotoOrigin?

    var body: some View {
        Button {
            let captured = origin.capture()
            PhotoOrigin.present { selection = captured }
        } label: { thumbnail() }
            .photoSource(origin, radius: radius, fit: fitted ? image.size : nil)
            .buttonStyle(.plain)
            .accessibilityLabel("预览图片 \(title)")
            .fullScreenCover(item: $selection) { captured in
                ImageAttachmentLightbox(image: image, title: title, onClose: { selection = nil })
                    .environment(\.photoOrigin, captured)
            }
    }
}

struct DraftAttachmentStrip<Chip: View>: View {
    @Binding var items: [PromptAttachment]
    var compact = false
    @ViewBuilder var chip: (PromptAttachment) -> Chip
    @Environment(\.codegPalette) private var palette
    @State private var confirmClear = false
    @State private var strip = PhotoStrip()

    var body: some View {
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(spacing: 8) {
                        ForEach(items) { item in
                            chip(item).fixedSize(horizontal: true, vertical: false).id(item.id)
                        }
                    }
                    .padding(.vertical, compact ? 1 : 4)
                    .environment(\.photoStrip, strip)
                }
                .onAppear { strip.scroll = { id in proxy.scrollTo(id) } }
                .onDisappear { strip.scroll = nil }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("draft.strip")
            Divider().frame(height: compact ? 20 : 32)
            Button { confirmClear = true } label: {
                Image(systemName: "trash")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 40, height: compact ? 32 : 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("清空全部附件")
            .accessibilityIdentifier("draft.clear")
            .alert("清空全部 \(items.count) 个附件？", isPresented: $confirmClear) {
                Button("取消", role: .cancel) {}
                Button("清空附件", role: .destructive) { items.removeAll() }
            } message: { Text("仅从当前输入框移除，原文件会保留。") }
        }
    }
}

struct DraftPhotoSelection: Identifiable {
    let id: UUID
    let origin: PhotoOrigin
}

struct DraftPhotoButton<Label: View>: View {
    let id: UUID
    let radius: CGFloat
    let open: (PhotoOrigin) -> Void
    @Environment(\.photoStrip) private var strip
    @ViewBuilder var label: () -> Label
    @State private var origin = PhotoOrigin()

    var body: some View {
        Button {
            let captured = origin.capture()
            let strip = self.strip
            captured.selectPage = { [weak captured, weak strip] key in
                guard let strip, let captured else { return }
                strip.scroll?(key)
                captured.refreshTarget = { [weak captured, weak strip] in
                    guard let source = strip?.sources[key], let captured else { return }
                    captured.frame.origin.x = source.frame.minX
                    captured.radius = source.radius
                }
            }
            PhotoOrigin.present { open(captured) }
        } label: { label() }
            .onAppear { strip?.sources[id] = origin }
            .onDisappear { strip?.sources[id] = nil }
            .photoSource(origin, radius: radius)
            .buttonStyle(CodegButtonStyle())
    }
}

struct DraftPhotoPreview: View {
    @Binding var items: [PromptAttachment]
    @Binding var selection: DraftPhotoSelection?
    let edit: (PromptAttachment, UIImage) -> Void
    // Freeze the page-to-ID mapping while uploads finish or the draft changes.
    @State private var pages: [(item: PromptAttachment, image: UIImage)] = []

    var body: some View {
        Group {
            if !pages.isEmpty {
                ImageGalleryLightbox(images: pages.map(\.image), titles: pages.map(\.item.name),
                    initialIndex: pages.firstIndex { $0.item.id == selection?.id } ?? 0,
                    onPage: { index in selection?.origin.selectPage?(pages[index].item.id) },
                    onEditImageAt: { index, image in edit(pages[index].item, image) },
                    onDeleteImageAt: { index in
                        let id = pages[index].item.id
                        items.removeAll { $0.id == id }
                        PhotoOrigin.present { selection = nil }
                    }, onClose: { selection = nil })
            } else {
                Color.clear.ignoresSafeArea().onAppear {
                    pages = items.compactMap { item in
                        guard item.isImage, let data = item.previewData, let image = UIImage(data: data) else { return nil }
                        return (item, image)
                    }
                    if !pages.contains(where: { $0.item.id == selection?.id }) { PhotoOrigin.present { selection = nil } }
                }
            }
        }
        .presentationBackground(.clear)
    }
}
