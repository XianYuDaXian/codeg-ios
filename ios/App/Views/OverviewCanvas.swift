import SwiftUI
import UIKit

struct OverviewCanvas<Card: View>: View {
    @Environment(\.codegPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.overviewPreferences) private var settings
    @ObservedObject var board: OverviewBoard
    let nodes: [OverviewNode]
    let layoutRevision: Int
    let openPreview: (OverviewNode, OverviewCardAnchor) -> Void
    let focused: String?
    @Binding var keyboardLift: CGFloat
    let close: (OverviewNode) -> Void
    @ViewBuilder let card: (OverviewNode, @escaping () -> Void) -> Card
    @State private var layout: [String: OverviewPlacement] = [:]
    @State private var pan: CGSize = .zero
    @State private var zoom: CGFloat = 1
    @State private var front: String?
    @State private var scroll: CGSize = .zero
    @State private var pinch: CGFloat = 1
    @State private var dragOrigin: OverviewPlacement?
    @State private var scaleOrigin: CGFloat?
    @State private var keyboardOverlap: CGFloat = 0
    @State private var keyboardDuration = 0.25

    private var factor: CGFloat { OverviewPan.scale(zoom, pinch) }
    private var motion: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.21) }
    private let cardSize = OverviewPlacement.card
    private var ids: [String] { nodes.map(\.id) }

    private func arrange(_ size: CGSize, reset: Bool = false) {
        if reset {
            layout = [:]
            zoom = max(OverviewPan.minZoom, min(1, (size.width - 56) / cardSize.width))
            pan = CGSize(width: 0, height: min(0, (cardSize.height * settings.scale * zoom - size.height) / 2 + 54))
        }
        OverviewCollision.appendMissing(board.nodes.map(\.id), to: &layout, scale: settings.scale)
    }

    private func fitAll(_ size: CGSize) {
        let visiblePlacements = ids.compactMap { layout[$0] }
        let targets = visiblePlacements.isEmpty ? Array(layout.values) : visiblePlacements
        guard let fit = OverviewViewportFit.compute(placements: targets, viewport: size) else {
            arrange(size, reset: true)
            return
        }
        scroll = .zero
        pinch = 1
        zoom = fit.zoom
        pan = fit.pan
    }

    private func rect(_ key: String, size: CGSize) -> CGRect {
        guard let place = layout[key] else { return .null }
        let scale = place.scale
        let w = cardSize.width * scale * factor, h = cardSize.height * scale * factor
        let x = size.width / 2 + place.center.x * factor + pan.width + scroll.width
        let y = size.height / 2 + place.center.y * factor + pan.height + scroll.height
        return CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)
    }

    private func tint(_ key: String) -> Color {
        let colors: [Color] = [.cyan, .orange, .purple, .mint, .pink, .blue]
        return colors[key.utf8.reduce(0) { ($0 * 31 + Int($1)) % colors.count }]
    }

    private func backdrop(_ frames: [String: CGRect], size: CGSize) -> some View {
        let edges = nodes.compactMap { node -> (CGRect, CGRect, Color)? in
            guard let key = node.parent, let parent = frames[key], let child = frames[node.id],
                  !parent.isNull, !child.isNull else { return nil }
            return (parent, child, tint(key))
        }
        let strideSize = max(14, 24 * factor)
        let margin = OverviewPan.overscan
        let dx = (margin + pan.width + scroll.width).truncatingRemainder(dividingBy: strideSize)
        let dy = (margin + pan.height + scroll.height).truncatingRemainder(dividingBy: strideSize)
        let ink = palette.textTertiary.opacity(0.32)
        let grid = settings.showGrid
        return Canvas { ctx, size in
            if grid {
                var dots = Path()
                for x in stride(from: dx, to: size.width, by: strideSize) {
                    for y in stride(from: dy, to: size.height, by: strideSize) {
                        dots.addEllipse(in: CGRect(x: x, y: y, width: 1.6, height: 1.6))
                    }
                }
                ctx.fill(dots, with: .color(ink))
            }
            ctx.translateBy(x: margin, y: margin)
            for (a, b, color) in edges {
                if abs(a.midX - b.midX) < (a.width + b.width) / 2 {
                    let rail = max(a.maxX, b.maxX) + 14
                    var path = Path()
                    path.move(to: CGPoint(x: a.maxX, y: a.midY))
                    path.addLine(to: CGPoint(x: rail, y: a.midY))
                    path.addLine(to: CGPoint(x: rail, y: b.midY))
                    path.addLine(to: CGPoint(x: b.maxX, y: b.midY))
                    ctx.stroke(path, with: .color(color), lineWidth: 2.5)
                    continue
                }
                let forward = b.midX >= a.midX
                let start = CGPoint(x: forward ? a.maxX : a.minX, y: a.midY)
                let end = CGPoint(x: forward ? b.minX : b.maxX, y: b.midY)
                let bend = (forward ? 1.0 : -1.0) * max(32, abs(end.x - start.x) / 2)
                var line = Path()
                line.move(to: start)
                line.addCurve(to: end, control1: CGPoint(x: start.x + bend, y: start.y),
                              control2: CGPoint(x: end.x - bend, y: end.y))
                ctx.stroke(line, with: .color(color), lineWidth: 2.5)
            }
        }
        .frame(width: size.width + 2 * margin, height: size.height + 2 * margin)
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }

    private func resize(_ node: OverviewNode, _ amount: CGFloat) {
        guard var place = layout[node.id] else { return }
        place.scale = min(1.75, max(0.45, place.scale * amount))
        OverviewCollision.move(node.id, to: place, in: &layout)
        front = node.id
    }

    private func grip(_ node: OverviewNode, x: CGFloat, y: CGFloat) -> some View {
        let corner = x != 0 && y != 0
        let w = cardSize.width, h = cardSize.height
        return OverviewGrip(x: x, y: y)
            .foregroundStyle(palette.appearance == .paper ? Color.gray : Color.white)
            .opacity(Double(settings.gripOpacity) / 100)
            .frame(width: x == 0 ? w - 44 : (corner ? 32 : 14),
                   height: y == 0 ? h - 44 : (corner ? 32 : 14))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { value in
                    guard let origin = dragOrigin ?? layout[node.id] else { return }
                    dragOrigin = origin
                    let delta = CGSize(width: value.translation.width / factor, height: value.translation.height / factor)
                    var target = origin
                    if corner {
                        target = origin.resized(x: x, y: y, translation: delta)
                    } else {
                        target.center.x += delta.width
                        target.center.y += delta.height
                    }
                    OverviewCollision.move(node.id, to: target, in: &layout)
                    front = node.id
                }.onEnded { _ in dragOrigin = nil })
            .position(x: w / 2 + x * (w / 2 - (corner ? 16 : 3)), y: h / 2 + y * (h / 2 - (corner ? 16 : 3)))
            .accessibilityHidden(true)
    }

    private func tile(_ node: OverviewNode, frame: CGRect, origin: CGPoint, globalOrigin: CGPoint) -> some View {
        let open: () -> Void = {
            let anchor = OverviewCardAnchor(
                pageFrame: frame.offsetBy(dx: origin.x, dy: origin.y),
                globalFrame: frame.offsetBy(dx: globalOrigin.x, dy: globalOrigin.y),
                cornerRadius: 23 * (frame.width / cardSize.width)
            )
            openPreview(node, anchor)
        }
        return card(node, open)
        .frame(width: cardSize.width, height: cardSize.height)
        .background(palette.appearance == .paper ? palette.surface : palette.userBubble)
        .clipShape(RoundedRectangle(cornerRadius: 23, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 23, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.8))
        .contextMenu {
            Button(node.assistant == nil ? "打开会话" : "打开个人助手", systemImage: "arrow.up.left.and.arrow.down.right", action: open)
            Button("移除卡片", systemImage: "xmark", role: .destructive) { close(node) }
        }
        .accessibilityAction(named: "移除卡片") { close(node) }
        .overlay {
            ZStack {
                grip(node, x: -1, y: 0)
                grip(node, x: 1, y: 0)
                grip(node, x: 0, y: -1)
                grip(node, x: 0, y: 1)
                grip(node, x: -1, y: -1)
                grip(node, x: 1, y: -1)
                grip(node, x: -1, y: 1)
                grip(node, x: 1, y: 1)
            }
        }
        .simultaneousGesture(MagnifyGesture().onChanged { value in
            guard let current = layout[node.id]?.scale else { return }
            let origin = scaleOrigin ?? current
            scaleOrigin = origin
            resize(node, origin * value.magnification / current)
        }.onEnded { _ in scaleOrigin = nil })
        .scaleEffect(frame.width / cardSize.width)
        .position(x: frame.midX, y: frame.midY)
        .zIndex(front == node.id ? 2 : 1)
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let focusedHeight = focused.flatMap { layout[$0] }.map { cardSize.height * $0.scale * factor } ?? 0
            let lift = OverviewKeyboard.lift(height: size.height, overlap: keyboardOverlap, cardHeight: focusedHeight)
            let frames = Dictionary(uniqueKeysWithValues: ids.map { ($0, rect($0, size: size)) })
            let margin = OverviewPan.overscan
            let viewport = CGRect(origin: .zero, size: size).insetBy(dx: -margin, dy: -margin)
            let origin = geo.frame(in: .named("overview-page")).origin
            let globalOrigin = geo.frame(in: .global).origin
            ZStack {
                OverviewPanLayer(bucket: $scroll, pan: $pan, zoom: $zoom, pinch: $pinch) {
                    ZStack {
                        backdrop(frames, size: size)
                        ForEach(nodes) { node in
                            if let frame = frames[node.id], !frame.isNull,
                               frame.intersects(viewport) || focused == node.id || front == node.id && dragOrigin != nil {
                                tile(
                                    node,
                                    frame: frame,
                                    origin: CGPoint(x: origin.x, y: origin.y - lift),
                                    globalOrigin: CGPoint(x: globalOrigin.x, y: globalOrigin.y - lift)
                                )
                            }
                        }
                    }.frame(width: size.width, height: size.height)
                }
                .offset(y: -lift)
                .animation(reduceMotion ? nil : .easeInOut(duration: keyboardDuration), value: lift)
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button { withAnimation(motion) { fitAll(size) } } label: {
                            Image(systemName: "scope").frame(width: 40, height: 40).background(.regularMaterial, in: Circle())
                        }.accessibilityLabel("缩放以显示全部卡片")
                    }
                }.padding(6).zIndex(4)
            }
            .onAppear {
                layout = board.placements
                pan = board.pan
                zoom = board.zoom
                arrange(size, reset: layout.isEmpty)
            }
            .onChange(of: layoutRevision) { _, _ in arrange(size, reset: true) }
            .onChange(of: board.nodes.map(\.id)) { _, keys in
                let retained = Set(keys)
                layout = layout.filter { retained.contains($0.key) }
                arrange(size)
            }
            .onChange(of: nodes.first?.item.serverId) { _, _ in
                if let id = ids.first, let p = layout[id], !rect(id, size: size).intersects(viewport) {
                    pan = CGSize(width: -p.center.x * zoom, height: -p.center.y * zoom)
                }
            }
            .onChange(of: lift) { _, next in keyboardLift = next }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                keyboardDuration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
                let viewport = geo.frame(in: .global)
                keyboardOverlap = end.intersects(viewport) && end.maxY >= viewport.maxY ? viewport.intersection(end).height : 0
            }
            .onChange(of: focused) { _, key in
                guard let key, let p = layout[key] else { return }
                front = key
                withAnimation(motion) { pan = CGSize(width: -p.center.x * zoom, height: -p.center.y * zoom) }
            }
            .onDisappear { board.placements = layout; board.pan = pan; board.zoom = zoom }
        }.clipped()
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }
}

enum OverviewKeyboard {
    static func lift(height: CGFloat, overlap: CGFloat, cardHeight: CGFloat) -> CGFloat {
        guard cardHeight > 0, overlap > 0 else { return 0 }
        // On short screens keep the composer above the keyboard even when the title is clipped.
        return max(overlap / 2, (cardHeight - height) / 2 + overlap + 12)
    }
}

// Gesture state lives below the card builder. Between bucket crossings SwiftUI
// translates the existing layer, including the dots and parent/child links.
private struct OverviewPanLayer<Content: View>: View {
    @Binding var bucket: CGSize
    @Binding var pan: CGSize
    @Binding var zoom: CGFloat
    @Binding var pinch: CGFloat
    let content: Content
    @GestureState private var translation: CGSize = .zero
    @GestureState private var magnification: CGFloat = 1

    init(bucket: Binding<CGSize>, pan: Binding<CGSize>, zoom: Binding<CGFloat>, pinch: Binding<CGFloat>,
         @ViewBuilder content: () -> Content) {
        _bucket = bucket
        _pan = pan
        _zoom = zoom
        _pinch = pinch
        self.content = content()
    }

    var body: some View {
        let scale = OverviewPan.scale(zoom, magnification) / OverviewPan.scale(zoom, pinch)
        ZStack {
            Color.clear.contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace: .global)
                    .updating($translation) { value, delta, _ in delta = value.translation }
                    .onChanged { value in
                        let next = OverviewPan.bucket(value.translation)
                        if next != bucket { bucket = next }
                    }
                    .onEnded { value in
                        pan.width += value.translation.width
                        pan.height += value.translation.height
                        bucket = .zero
                    })
                .simultaneousGesture(MagnifyGesture()
                    .updating($magnification) { value, amount, _ in amount = value.magnification }
                    .onChanged { value in
                        let next = OverviewPan.zoomBucket(zoom, value.magnification)
                        if next != pinch { pinch = next }
                    }
                    .onEnded { value in
                        zoom = OverviewPan.scale(zoom, value.magnification)
                        pinch = 1
                    })
            content.scaleEffect(scale)
                .offset(x: translation.width - bucket.width + (1 - scale) * (pan.width + bucket.width),
                        y: translation.height - bucket.height + (1 - scale) * (pan.height + bucket.height))
        }
        .onChange(of: magnification) { _, amount in
            if amount == 1 && pinch != 1 { pinch = 1 }
        }
        .onChange(of: translation) { _, delta in
            if delta == .zero && bucket != .zero { bucket = .zero }
        }
    }
}

private struct OverviewGrip: View {
    let x: CGFloat
    let y: CGFloat

    var body: some View {
        if x == 0 || y == 0 {
            Capsule().frame(width: x == 0 ? 36 : 3, height: y == 0 ? 36 : 3)
                .offset(x: -x * 4, y: -y * 4)
        } else {
            Path { path in
                path.move(to: CGPoint(x: 30, y: 5))
                path.addLine(to: CGPoint(x: 23, y: 5))
                path.addArc(tangent1End: CGPoint(x: 5, y: 5), tangent2End: CGPoint(x: 5, y: 23), radius: 18)
                path.addLine(to: CGPoint(x: 5, y: 30))
            }
            .stroke(style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            .frame(width: 32, height: 32)
            .scaleEffect(x: -x, y: -y)
        }
    }
}
