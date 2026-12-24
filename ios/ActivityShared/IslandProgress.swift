import SwiftUI
import UIKit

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
    var characterLimit: Int? = nil

    private static let diffAddedColor = Color(red: 0.20, green: 0.78, blue: 0.35)
    private static let diffRemovedColor = Color(red: 1.0, green: 0.27, blue: 0.23)

    private var steps: [IslandStep] {
        guard state.activityState == CodegActivityState.running else { return [] }
        if let steps = state.detail?.steps, !steps.isEmpty { return steps }
        return [IslandStep(id: 0, label: state.compactPhase, text: state.displayText,
                           additions: state.detail?.additions, deletions: state.detail?.deletions)]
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

    func row(_ step: IslandStep, width: CGFloat, size: CGFloat, height: CGFloat,
                     rows: Int, current: Bool, ink: Color = .white, highlight: Color = .orange) -> some View {
        let labelWidth = 2 * size + 2
        let contentWidth = max(1, width - 28 - labelWidth)
        let tail = step.label == "回复" || step.label == "思考"
        let displayText = step.display(expanded: expanded)
        let rowLimit = step.prefersSingleLine(expanded: expanded) ? 1 : rows
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: symbol(step.label))
                .font(.system(size: 10, weight: .medium))
                .frame(width: 15, height: 15).background(Circle().strokeBorder(ink.opacity(0.36), lineWidth: 0.6))
                .foregroundStyle(current ? highlight : ink)
                .frame(width: 16, height: height)
                .accessibilityHidden(true)
            Text(verbatim: step.label)
                .font(.system(size: size - 1, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(current ? highlight : ink)
                .frame(width: labelWidth, height: height, alignment: .leading)
            if step.hasDiff {
                diffRow(path: displayText, additions: step.additions ?? 0, deletions: step.deletions ?? 0,
                        width: contentWidth, size: size, height: height)
            } else {
                text(displayText, width: contentWidth, size: size, rows: rowLimit, height: height, tail: tail)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func diffRow(path: String, additions: Int, deletions: Int,
                         width: CGFloat, size: CGFloat, height: CGFloat) -> some View {
        let badgeWidth = Self.diffBadgeWidth(additions: additions, deletions: deletions, size: size)
        let gap: CGFloat = path.isEmpty ? 0 : 6
        let pathWidth = max(0, width - badgeWidth - gap)
        return HStack(spacing: 6) {
            HStack(spacing: 4) {
                if additions > 0 {
                    Text(verbatim: "+\(additions)")
                        .foregroundStyle(Self.diffAddedColor)
                }
                if deletions > 0 {
                    Text(verbatim: "−\(deletions)")
                        .foregroundStyle(Self.diffRemovedColor)
                }
            }
            .font(.system(size: size, weight: .medium).monospacedDigit())
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(height: height, alignment: .leading)
            if !path.isEmpty, pathWidth > 8 {
                text(path, width: pathWidth, size: size, rows: 1, height: height, tail: false)
            }
        }
        .frame(width: width, height: height, alignment: .leading)
        .clipped()
    }

    private static func diffBadgeWidth(additions: Int, deletions: Int, size: CGFloat) -> CGFloat {
        let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: .medium)
        var parts: [CGFloat] = []
        if additions > 0 {
            let width = ("+\(additions)" as NSString).size(withAttributes: [.font: font]).width
            parts.append(ceil(width) + 1)
        }
        if deletions > 0 {
            let width = ("−\(deletions)" as NSString).size(withAttributes: [.font: font]).width
            parts.append(ceil(width) + 1)
        }
        guard !parts.isEmpty else { return 0 }
        return parts.reduce(0, +) + CGFloat(parts.count - 1) * 4
    }

    private func text(_ value: String, width: CGFloat, size: CGFloat, rows: Int, height: CGFloat, tail: Bool) -> some View {
        let full = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let normalized = characterLimit.map { String(tail ? full.suffix($0) : full.prefix($0)) } ?? full
        let lines = IslandTextFlow.lines(normalized, width: width, fontSize: size, fullRows: rows, followTail: tail)
        let limited = normalized != full
        let fadeStart = state.labStyle?.fade ?? 0.84
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(lines.indices, id: \.self) { index in
                let line = lines[index]
                if rows == 1, line.fade, !tail {
                    Text(verbatim: normalized)
                        .font(.system(size: size))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(width: width, height: height, alignment: .leading)
                        .clipped()
                        .mask {
                            LinearGradient(stops: [.init(color: .white, location: fadeStart),
                                                   .init(color: .clear, location: 1)],
                                           startPoint: .leading, endPoint: .trailing)
                        }
                } else {
                    Text(verbatim: line.text)
                        .font(.system(size: size)).lineLimit(1).minimumScaleFactor(0.94)
                        .frame(width: width, height: height, alignment: .leading)
                        .mask {
                            if line.fade || limited {
                                LinearGradient(stops: [.init(color: .white, location: fadeStart),
                                                       .init(color: .clear, location: 1)],
                                               startPoint: tail ? .trailing : .leading, endPoint: tail ? .leading : .trailing)
                            } else { Color.white }
                        }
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
        case "压缩": return "archivebox"
        case "计划": return "list.bullet"
        case "助手": return "person.2"
        case "回复": return "text.bubble"
        default: return "terminal"
        }
    }
}
