import SwiftUI

struct OverviewCanvas<Card: View>: View {
    @Environment(\.codegPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var board: OverviewBoard
    let nodes: [OverviewNode]
    @Binding var preview: String?
    let focused: String?
    let close: (OverviewNode) -> Void
    @ViewBuilder let card: (OverviewNode, Bool, @escaping () -> Void) -> Card
    @State private var layout: [String: OverviewPlacement] = [:]
    @State private var pan: CGSize = .zero
    @State private var zoom: CGFloat = 1
    @State private var front: String?
    @GestureState private var scroll: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @State private var dragOrigin: OverviewPlacement?
    @State private var scaleOrigin: CGFloat?

    private var factor: CGFloat { min(2, max(0.25, zoom * pinch)) }
    private var motion: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.21) }
    private let cardSize = OverviewPlacement.card
    private var ids: [String] { nodes.map(\.id) }

    private func arrange(_ size: CGSize, reset: Bool = false) {
        if reset {
            layout = [:]
            zoom = max(0.25, min(1, (size.width - 56) / cardSize.width))
            pan = CGSize(width: 0, height: min(0, (cardSize.height * zoom - size.height) / 2 + 16))
        }
        OverviewCollision.appendMissing(board.nodes.map(\.id), to: &layout)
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

    private func backdrop(_ frames: [String: CGRect]) -> some View {
        let edges = nodes.compactMap { node -> (CGRect, CGRect, Color)? in
            guard let key = node.parent, let parent = frames[key], let child = frames[node.id],
                  !parent.isNull, !child.isNull else { return nil }
            return (parent, child, tint(key))
        }
        let strideSize = max(14, 24 * factor)
        let dx = (pan.width + scroll.width).truncatingRemainder(dividingBy: strideSize)
        let dy = (pan.height + scroll.height).truncatingRemainder(dividingBy: strideSize)
        let ink = palette.textTertiary.opacity(0.32)
        return Canvas { ctx, size in
            var dots = Path()
            for x in stride(from: dx, to: size.width, by: strideSize) {
                for y in stride(from: dy, to: size.height, by: strideSize) {
                    dots.addEllipse(in: CGRect(x: x, y: y, width: 1.6, height: 1.6))
                }
            }
            ctx.fill(dots, with: .color(ink))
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
        .contentShape(Rectangle())
        .gesture(DragGesture().updating($scroll) { value, state, _ in state = value.translation }
            .onEnded { value in
                pan.width += value.translation.width
                pan.height += value.translation.height
            })
        .simultaneousGesture(MagnifyGesture().updating($pinch) { value, state, _ in state = value.magnification }
            .onEnded { value in zoom = min(2, max(0.25, zoom * value.magnification)) })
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
        return Color.clear
            .frame(width: x == 0 ? w - 44 : (corner ? 32 : 18),
                   height: y == 0 ? h - 44 : (corner ? 32 : 18))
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
            .position(x: w / 2 + x * (w / 2 - 1), y: h / 2 + y * (h / 2 - 1))
            .accessibilityHidden(true)
    }

    private func tile(_ node: OverviewNode, frame: CGRect) -> some View {
        let open: () -> Void = {
            withAnimation(motion) { preview = node.id; front = node.id }
        }
        return card(node, false, open)
        .frame(width: cardSize.width, height: cardSize.height)
        .environment(\.codegPalette, palette.appearance == .paper ? .warm : palette)
        .background(Color(red: 0.08, green: 0.08, blue: 0.095))
        .clipShape(RoundedRectangle(cornerRadius: 23, style: .continuous))
        .contextMenu {
            Button("打开会话", systemImage: "arrow.up.left.and.arrow.down.right", action: open)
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

    private func detail(_ node: OverviewNode, from frame: CGRect, size: CGSize) -> some View {
        let dismiss: () -> Void = { withAnimation(motion) { preview = nil } }
        return card(node, true, dismiss)
        .frame(width: size.width, height: size.height)
        .background(palette.surface)
        .transition(.scale(scale: frame.width / max(size.width, 1)).combined(with: .offset(
            x: frame.midX - size.width / 2, y: frame.midY - size.height / 2)).combined(with: .opacity))
        .zIndex(10)
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let frames = Dictionary(uniqueKeysWithValues: ids.map { ($0, rect($0, size: size)) })
            let viewport = CGRect(origin: .zero, size: size).insetBy(dx: -32, dy: -32)
            ZStack {
                backdrop(frames).allowsHitTesting(preview == nil)
                ForEach(nodes) { node in
                    if let frame = frames[node.id], !frame.isNull, frame.intersects(viewport) || focused == node.id || front == node.id && dragOrigin != nil {
                        tile(node, frame: frame).allowsHitTesting(preview == nil).accessibilityHidden(preview != nil)
                    }
                }
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button { withAnimation(motion) { arrange(size, reset: true) } } label: {
                            Image(systemName: "scope").frame(width: 40, height: 40).background(.regularMaterial, in: Circle())
                        }.accessibilityLabel("重排并回到中心")
                    }
                }.padding(6).zIndex(4)
                if let preview, let node = nodes.first(where: { $0.id == preview }), let frame = frames[preview], !frame.isNull {
                    detail(node, from: frame, size: size)
                }
            }
            .onAppear {
                layout = board.placements
                pan = board.pan
                zoom = board.zoom
                arrange(size, reset: layout.isEmpty)
            }
            .onChange(of: board.nodes.map(\.id)) { _, keys in
                let retained = Set(keys)
                layout = layout.filter { retained.contains($0.key) }
                if let preview, !retained.contains(preview) { self.preview = nil }
                arrange(size)
            }
            .onChange(of: nodes.first?.item.serverId) { _, _ in
                if let id = ids.first, let p = layout[id], !rect(id, size: size).intersects(viewport) {
                    pan = CGSize(width: -p.center.x * zoom, height: -p.center.y * zoom)
                }
            }
            .onChange(of: focused) { _, key in
                guard preview == nil, let key, let p = layout[key] else { return }
                front = key
                withAnimation(motion) { pan = CGSize(width: -p.center.x * zoom, height: -p.center.y * zoom) }
            }
            .onDisappear { board.placements = layout; board.pan = pan; board.zoom = zoom }
        }.clipped()
    }
}
