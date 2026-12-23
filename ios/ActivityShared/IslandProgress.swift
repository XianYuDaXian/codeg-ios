import SwiftUI

/// Shared by the expanded island and the Lock Screen. Only the newest step may take unused rows.
struct IslandProgress: View {
    let state: CodegActivityAttributes.ContentState
    var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        IslandProgressLayout(state: state, expanded: expanded, reduceMotion: reduceMotion)
    }
}

struct IslandProgressLayout: View {
    let state: CodegActivityAttributes.ContentState
    var expanded = false
    let reduceMotion: Bool

    private var steps: [IslandStep] {
        guard state.activityState == CodegActivityState.running else { return [] }
        if let steps = state.detail?.steps, !steps.isEmpty { return steps }
        return [IslandStep(id: 0, label: state.compactPhase, text: state.displayText)]
    }

    var body: some View {
        GeometryReader { geo in
            let size = state.labStyle?.font ?? 13
            let width = geo.size.width.isFinite ? max(1, geo.size.width) : 1
            let available = geo.size.height.isFinite ? max(1, geo.size.height) : 1
            let capacity = IslandStep.capacity(height: available, fontSize: size)
            let visible = Array(steps.suffix(capacity))
            let height = available / CGFloat(capacity)
            if visible.isEmpty {
                text(state.displayText, width: width, size: size, rows: capacity, height: height, tail: false)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(visible) { step in
                        let age = visible.count - 1 - (visible.firstIndex(of: step) ?? 0)
                        row(step, width: width, size: size, height: height,
                            rows: age == 0 ? capacity - visible.count + 1 : 1, current: age == 0)
                            .opacity(IslandStep.opacity(age: age))
                            .transition(reduceMotion ? .opacity : .push(from: .bottom))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: visible.last?.id)
                .id(state.startedAt)
            }
        }
        .foregroundStyle(.white)
        .clipped()
    }

    private func row(_ step: IslandStep, width: CGFloat, size: CGFloat, height: CGFloat,
                     rows: Int, current: Bool) -> some View {
        let labelWidth = 2 * size + 2
        let tail = step.label == "回复" || step.label == "思考"
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: symbol(step.label))
                .font(.system(size: 10, weight: .medium))
                .frame(width: 15, height: 15).background(Circle().strokeBorder(.white.opacity(0.36), lineWidth: 0.6))
                .foregroundStyle(current ? Color.orange : Color.white)
                .frame(width: 16, height: height)
                .accessibilityHidden(true)
            Text(verbatim: step.label)
                .font(.system(size: size - 1, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(current ? Color.orange : Color.white)
                .frame(width: labelWidth, height: height, alignment: .leading)
            text(step.display(expanded: expanded), width: max(1, width - 28 - labelWidth), size: size,
                 rows: expanded && step.commandPreview != nil ? 1 : rows, height: height, tail: tail)
        }
        .accessibilityElement(children: .combine)
    }

    private func text(_ value: String, width: CGFloat, size: CGFloat, rows: Int, height: CGFloat, tail: Bool) -> some View {
        let lines = IslandTextFlow.lines(value, width: width, fontSize: size, fullRows: rows, followTail: tail)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(lines.indices, id: \.self) { index in
                let line = lines[index]
                Text(verbatim: line.text)
                    .font(.system(size: size)).lineLimit(1).minimumScaleFactor(0.94)
                    .frame(width: width, height: height, alignment: .leading)
                    .mask {
                        if line.fade {
                            LinearGradient(stops: [.init(color: .white, location: state.labStyle?.fade ?? 0.84),
                                                   .init(color: .clear, location: 1)],
                                           startPoint: tail ? .trailing : .leading, endPoint: tail ? .leading : .trailing)
                        } else { Color.white }
                    }
            }
        }
    }

    private func symbol(_ label: String) -> String {
        switch label {
        case "思考": return "lightbulb"
        case "搜索": return "magnifyingglass"
        case "读取": return "doc.text"
        case "编辑": return "pencil"
        case "计划": return "list.bullet"
        case "助手": return "person.2"
        case "回复": return "text.bubble"
        default: return "terminal"
        }
    }
}
