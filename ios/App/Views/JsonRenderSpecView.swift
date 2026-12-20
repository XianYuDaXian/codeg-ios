import SwiftUI

// MARK: - Native SwiftUI Renderer for Codeg `json-render` (`spec` JSON Patch UI Trees)

struct JsonRenderSpecDocument {
    struct Element {
        let id: String
        let type: String
        let props: [String: Any]
        let children: [String]
        let visible: Any?
    }

    let root: String
    let elements: [String: Element]
    let initialState: [String: Any]

    /// Parses RFC 6902 JSONL patch streams (e.g. `{"op":"add","path":"/root","value":"main"}`)
    /// or a plain JSON object `{ root, elements, state }`.
    static func parse(_ raw: String) -> JsonRenderSpecDocument? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var rootId: String?
        var rawElements: [String: [String: Any]] = [:]
        var state: [String: Any] = [:]

        // Case 1: Single full JSON object `{ "root": ..., "elements": ..., "state": ... }`
        if let fullData = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: fullData) as? [String: Any],
           let r = obj["root"] as? String,
           let els = obj["elements"] as? [String: [String: Any]] {
            rootId = r
            rawElements = els
            if let st = obj["state"] as? [String: Any] {
                state = st
            }
        } else {
            // Case 2: JSONL RFC 6902 patch stream (one JSON patch per line)
            let lines = trimmed.components(separatedBy: .newlines)
            for rawLine in lines {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard line.hasPrefix("{"),
                      let data = line.data(using: .utf8),
                      let patch = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let op = patch["op"] as? String,
                      let path = patch["path"] as? String else {
                    continue
                }
                let value = patch["value"]
                if op == "add" || op == "replace" {
                    if path == "/root", let r = value as? String {
                        rootId = r
                    } else if path.hasPrefix("/elements/") {
                        let rest = String(path.dropFirst("/elements/".count))
                        let comps = rest.split(separator: "/").map(String.init)
                        if comps.count == 1, let dict = value as? [String: Any] {
                            rawElements[comps[0]] = dict
                        } else if comps.count >= 2 {
                            var el = rawElements[comps[0]] ?? [:]
                            setNested(&el, path: Array(comps.dropFirst()), value: value)
                            rawElements[comps[0]] = el
                        }
                    } else if path == "/state", let dict = value as? [String: Any] {
                        state = dict
                    } else if path.hasPrefix("/state/") {
                        let rest = String(path.dropFirst("/state/".count))
                        let comps = rest.split(separator: "/").map(String.init)
                        if !comps.isEmpty {
                            setNested(&state, path: comps, value: value)
                        }
                    }
                } else if op == "remove" {
                    if path.hasPrefix("/elements/") {
                        let key = String(path.dropFirst("/elements/".count))
                        rawElements.removeValue(forKey: key)
                    } else if path.hasPrefix("/state/") {
                        let key = String(path.dropFirst("/state/".count))
                        state.removeValue(forKey: key)
                    }
                }
            }
        }

        guard let resolvedRoot = rootId ?? rawElements.keys.first, !rawElements.isEmpty else {
            return nil
        }

        var parsedElements: [String: Element] = [:]
        for (id, dict) in rawElements {
            let type = (dict["type"] as? String) ?? "Box"
            let props = (dict["props"] as? [String: Any]) ?? [:]
            let children = (dict["children"] as? [String]) ?? []
            let visible = dict["visible"]
            parsedElements[id] = Element(id: id, type: type, props: props, children: children, visible: visible)
        }
        return JsonRenderSpecDocument(root: resolvedRoot, elements: parsedElements, initialState: state)
    }

    private static func setNested(_ dict: inout [String: Any], path: [String], value: Any?) {
        guard let first = path.first else { return }
        if path.count == 1 {
            if let value {
                dict[first] = value
            } else {
                dict.removeValue(forKey: first)
            }
            return
        }
        let nextKey = path[1]
        if path.count == 2 && (nextKey == "-" || Int(nextKey) != nil) {
            var arr = (dict[first] as? [Any]) ?? []
            if nextKey == "-", let value {
                arr.append(value)
            } else if let idx = Int(nextKey), idx >= 0 {
                if let value {
                    if idx < arr.count {
                        arr[idx] = value
                    } else {
                        arr.append(value)
                    }
                } else if idx < arr.count {
                    arr.remove(at: idx)
                }
            }
            dict[first] = arr
            return
        }
        var child = (dict[first] as? [String: Any]) ?? [:]
        setNested(&child, path: Array(path.dropFirst()), value: value)
        dict[first] = child
    }
}

struct JsonRenderSpecView: View {
    @Environment(\.codegPalette) private var palette
    let specText: String

    @State private var doc: JsonRenderSpecDocument?
    @State private var stateStore: [String: Any] = [:]
    @State private var localTabs: [String: String] = [:]
    @State private var expandedIds: Set<String> = []

    var body: some View {
        Group {
            if let doc {
                renderElement(id: doc.root, in: doc, depth: 0)
            } else {
                // Incomplete streaming spec: show clean loading skeleton instead of ugly JSON lines
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini).tint(palette.accent)
                    Text("正在生成交互卡片…")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(palette.border, lineWidth: 0.6))
            }
        }
        .onAppear { syncParsed(specText) }
        .onChange(of: specText) { _, next in syncParsed(next) }
    }

    private func syncParsed(_ raw: String) {
        let parsed = JsonRenderSpecDocument.parse(raw)
        doc = parsed
        if let parsed {
            for (k, v) in parsed.initialState where stateStore[k] == nil {
                stateStore[k] = v
            }
            // Seed default active tab value into bound state paths so sibling/child panels gated on
            // `visible: { "$state": "/tab", "eq": ... }` render immediately on first load (matching Web Tabs).
            for el in parsed.elements.values where el.type == "Tabs" {
                let tabs = (el.props["tabs"] as? [[String: Any]]) ?? []
                let firstVal = (el.props["defaultValue"] as? String)
                    ?? (tabs.first?["value"] as? String)
                guard let seedVal = firstVal, !seedVal.isEmpty else { continue }
                if let bp = bindStatePath(el.props["value"]) ?? (el.props["$bindState"] as? String) {
                    if stateValue(at: bp) == nil {
                        setStateValue(seedVal, at: bp)
                    }
                }
                if localTabs[el.id] == nil {
                    localTabs[el.id] = seedVal
                }
            }
        }
    }

    // MARK: - Recursive Native SwiftUI Renderer

    private func renderElement(id: String, in doc: JsonRenderSpecDocument, depth: Int) -> AnyView {
        guard depth < 16, let el = doc.elements[id], isVisible(el.visible) else {
            return AnyView(EmptyView())
        }
        let type = el.type

        switch type {
        case "Card":
            return AnyView(renderCard(el, in: doc, depth: depth))
        case "Tabs":
            return AnyView(renderTabs(el, in: doc, depth: depth))
        case "TabContent", "TabsContent":
            return AnyView(renderTabContent(el, in: doc, depth: depth))
        case "Stack", "VStack", "HStack", "Flex", "Box", "Container", "Section":
            return AnyView(renderStack(el, in: doc, depth: depth))
        case "Grid":
            return AnyView(renderGrid(el, in: doc, depth: depth))
        case "Heading", "Title":
            return AnyView(renderHeading(el))
        case "Text", "Paragraph", "Label", "Caption", "Markdown":
            return AnyView(renderText(el))
        case "Badge", "Tag", "Pill", "Chip":
            return AnyView(renderBadge(el))
        case "Separator", "Divider":
            return AnyView(Divider().overlay(palette.border.opacity(0.75)).padding(.vertical, 4))
        case "Alert", "Callout", "Banner":
            return AnyView(renderAlert(el, in: doc, depth: depth))
        case "Metric", "Stat", "Kpi":
            return AnyView(renderMetric(el))
        case "Progress":
            return AnyView(renderProgress(el))
        case "Link":
            return AnyView(renderLink(el))
        case "Collapsible", "Accordion", "AccordionItem":
            return AnyView(renderCollapsible(el, in: doc, depth: depth))
        case "Table":
            return AnyView(renderTable(el))
        default:
            return AnyView(renderFallback(el, in: doc, depth: depth))
        }
    }

    // MARK: Card (Matches Web Screenshot 3: Tinted Header + Elevated Body)

    private func renderCard(_ el: JsonRenderSpecDocument.Element, in doc: JsonRenderSpecDocument, depth: Int) -> some View {
        let title = resolvedString(el.props["title"])
        let description = resolvedString(el.props["description"] ?? el.props["subtitle"])
        let hasHeader = !(title ?? "").isEmpty || !(description ?? "").isEmpty

        return VStack(alignment: .leading, spacing: 0) {
            if hasHeader {
                VStack(alignment: .leading, spacing: 4) {
                    if let title, !title.isEmpty {
                        Text(title)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let description, !description.isEmpty {
                        Text(description)
                            .font(CodegTheme.caption)
                            .foregroundStyle(palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface.opacity(0.85))

                Divider().overlay(palette.border.opacity(0.75))
            }

            if !el.children.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(el.children, id: \.self) { childId in
                        renderElement(id: childId, in: doc, depth: depth + 1)
                    }
                }
                .padding(14)
            }
        }
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(palette.borderStrong.opacity(0.85), lineWidth: 0.7)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: Tabs (Interactive Pill Bar Switching State / Child TabContent!)

    private func renderTabs(_ el: JsonRenderSpecDocument.Element, in doc: JsonRenderSpecDocument, depth: Int) -> some View {
        let tabs: [(value: String, label: String)] = {
            guard let arr = el.props["tabs"] as? [[String: Any]] else { return [] }
            return arr.compactMap { item in
                guard let val = item["value"] as? String else { return nil }
                let lbl = (item["label"] as? String) ?? val
                return (val, lbl)
            }
        }()
        let boundPath = bindStatePath(el.props["value"])
        let activeValue: String = {
            if let bp = boundPath, let s = stateValue(at: bp) as? String, !s.isEmpty {
                return s
            }
            if let local = localTabs[el.id], !local.isEmpty {
                return local
            }
            if let def = resolvedString(el.props["defaultValue"]), !def.isEmpty {
                return def
            }
            return tabs.first?.value ?? ""
        }()

        return VStack(alignment: .leading, spacing: 12) {
            if !tabs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(tabs, id: \.value) { tab in
                            let selected = tab.value == activeValue
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    if let bp = boundPath {
                                        setStateValue(tab.value, at: bp)
                                    }
                                    localTabs[el.id] = tab.value
                                }
                            } label: {
                                Text(tab.label)
                                    .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? palette.text : palette.textSecondary)
                                    .padding(.horizontal, 13)
                                    .frame(height: 32)
                                    .background(selected ? palette.surface : Color.clear, in: Capsule())
                                    .overlay(
                                        Capsule().stroke(selected ? palette.borderStrong : Color.clear, lineWidth: 0.6)
                                    )
                            }
                            .buttonStyle(CodegButtonStyle())
                        }
                    }
                    .padding(3)
                    .background(palette.background.opacity(0.65), in: Capsule())
                    .overlay(Capsule().stroke(palette.border.opacity(0.7), lineWidth: 0.5))
                }
            }

            ForEach(el.children, id: \.self) { childId in
                if let child = doc.elements[childId] {
                    // Match TabContent / panel by `value`, `tab`, or childId matching a declared tab value
                    let childTabKey = resolvedString(child.props["value"] ?? child.props["tab"])
                    if let tabVal = childTabKey, !tabs.isEmpty {
                        if tabVal == activeValue {
                            renderElement(id: childId, in: doc, depth: depth + 1)
                        }
                    } else if tabs.contains(where: { $0.value == childId }) {
                        if childId == activeValue {
                            renderElement(id: childId, in: doc, depth: depth + 1)
                        }
                    } else {
                        renderElement(id: childId, in: doc, depth: depth + 1)
                    }
                }
            }
        }
    }

    private func renderTabContent(_ el: JsonRenderSpecDocument.Element, in doc: JsonRenderSpecDocument, depth: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(el.children, id: \.self) { childId in
                renderElement(id: childId, in: doc, depth: depth + 1)
            }
        }
    }

    // MARK: Stack & Grid

    private func renderStack(_ el: JsonRenderSpecDocument.Element, in doc: JsonRenderSpecDocument, depth: Int) -> some View {
        let dir = (resolvedString(el.props["direction"]) ?? (el.type == "HStack" ? "horizontal" : "vertical")).lowercased()
        let gap = parseSpacing(el.props["gap"])
        let isHorizontal = dir == "horizontal" || dir == "row"
        let wrap = (el.props["wrap"] as? Bool) ?? false

        return Group {
            if isHorizontal {
                if wrap {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .center, spacing: gap) {
                            ForEach(el.children, id: \.self) { childId in
                                renderElement(id: childId, in: doc, depth: depth + 1)
                            }
                        }
                    }
                } else {
                    HStack(alignment: .center, spacing: gap) {
                        ForEach(el.children, id: \.self) { childId in
                            renderElement(id: childId, in: doc, depth: depth + 1)
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: gap) {
                    ForEach(el.children, id: \.self) { childId in
                        renderElement(id: childId, in: doc, depth: depth + 1)
                    }
                }
            }
        }
    }

    private func renderGrid(_ el: JsonRenderSpecDocument.Element, in doc: JsonRenderSpecDocument, depth: Int) -> some View {
        let cols = max(1, min(3, (el.props["columns"] as? Int) ?? (el.props["cols"] as? Int) ?? 2))
        let gap = parseSpacing(el.props["gap"])
        let items = Array(repeating: GridItem(.flexible(), spacing: gap), count: cols)
        return LazyVGrid(columns: items, alignment: .leading, spacing: gap) {
            ForEach(el.children, id: \.self) { childId in
                renderElement(id: childId, in: doc, depth: depth + 1)
            }
        }
    }

    // MARK: Typography & Badges

    private func renderHeading(_ el: JsonRenderSpecDocument.Element) -> some View {
        let text = resolvedString(el.props["text"] ?? el.props["title"] ?? el.props["children"]) ?? ""
        let level = (el.props["level"] as? String)?.lowercased() ?? "h3"
        let size: CGFloat = {
            switch level {
            case "h1": return 18
            case "h2": return 16.5
            case "h4": return 14
            default: return 15
            }
        }()
        return Text(text)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(palette.text)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func renderText(_ el: JsonRenderSpecDocument.Element) -> some View {
        let content = resolvedString(el.props["text"] ?? el.props["content"] ?? el.props["label"] ?? el.props["value"]) ?? ""
        let variant = (resolvedString(el.props["variant"] ?? el.props["tone"] ?? el.props["color"]) ?? "").lowercased()
        let isMuted = variant.contains("muted") || variant.contains("secondary") || variant.contains("caption")
        let isBold = variant.contains("bold") || (el.props["bold"] as? Bool == true)
        let fontSize: CGFloat = (variant.contains("caption") || variant.contains("sm") || variant.contains("xs")) ? 12.5 : 14.5

        return Text(content)
            .font(.system(size: fontSize, weight: isBold ? .semibold : .regular))
            .foregroundStyle(isMuted ? palette.textSecondary : palette.text)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func renderBadge(_ el: JsonRenderSpecDocument.Element) -> some View {
        let text = resolvedString(el.props["text"] ?? el.props["label"] ?? el.props["value"]) ?? ""
        let variant = (resolvedString(el.props["variant"]) ?? "").lowercased()
        let fg: Color = {
            switch variant {
            case "destructive", "danger", "error": return palette.destructive
            case "success": return palette.success
            case "warning": return palette.warning
            case "default", "primary": return palette.accent
            default: return palette.textSecondary
            }
        }()
        let bg: Color = {
            switch variant {
            case "destructive", "danger", "error": return palette.destructive.opacity(0.14)
            case "success": return palette.success.opacity(0.14)
            case "warning": return palette.warning.opacity(0.14)
            case "default", "primary": return palette.accentSoft
            default: return palette.surface
            }
        }()
        return Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(bg, in: Capsule())
            .overlay(Capsule().stroke(palette.border.opacity(0.7), lineWidth: 0.5))
    }

    private func renderAlert(_ el: JsonRenderSpecDocument.Element, in doc: JsonRenderSpecDocument, depth: Int) -> some View {
        let title = resolvedString(el.props["title"])
        let message = resolvedString(el.props["message"] ?? el.props["description"] ?? el.props["text"])
        let variant = (resolvedString(el.props["variant"] ?? el.props["type"]) ?? "info").lowercased()
        let infoBlue = Color(red: 0.34, green: 0.56, blue: 0.98)
        let tint: Color = variant.contains("error") || variant.contains("destructive")
            ? palette.destructive
            : (variant.contains("warn") ? palette.warning : (variant.contains("success") ? palette.success : infoBlue))

        return VStack(alignment: .leading, spacing: 4) {
            if let title, !title.isEmpty {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(tint)
            }
            if let message, !message.isEmpty {
                Text(message)
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(el.children, id: \.self) { childId in
                renderElement(id: childId, in: doc, depth: depth + 1)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(tint.opacity(0.32), lineWidth: 0.6))
    }

    private func renderMetric(_ el: JsonRenderSpecDocument.Element) -> some View {
        let label = resolvedString(el.props["label"] ?? el.props["title"]) ?? ""
        let value = resolvedString(el.props["value"]) ?? "—"
        let detail = resolvedString(el.props["detail"] ?? el.props["delta"] ?? el.props["subtitle"])
        return VStack(alignment: .leading, spacing: 4) {
            if !label.isEmpty {
                Text(label).font(CodegTheme.micro).foregroundStyle(palette.textSecondary)
            }
            Text(value).font(.system(size: 20, weight: .bold).monospacedDigit()).foregroundStyle(palette.text)
            if let detail, !detail.isEmpty {
                Text(detail).font(CodegTheme.micro).foregroundStyle(palette.textTertiary)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
    }

    private func renderProgress(_ el: JsonRenderSpecDocument.Element) -> some View {
        let val = (el.props["value"] as? NSNumber)?.doubleValue ?? 0
        let maxVal = (el.props["max"] as? NSNumber)?.doubleValue ?? 100
        let ratio = max(0, min(1, maxVal > 0 ? val / maxVal : 0))
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(palette.surface).frame(height: 6)
                Capsule().fill(palette.accent).frame(width: max(4, geo.size.width * ratio), height: 6)
            }
        }
        .frame(height: 6)
    }

    private func renderLink(_ el: JsonRenderSpecDocument.Element) -> some View {
        let label = resolvedString(el.props["label"] ?? el.props["text"]) ?? "打开链接"
        let href = resolvedString(el.props["href"] ?? el.props["url"]) ?? ""
        return Group {
            if let url = URL(string: href), !href.isEmpty {
                Link(destination: url) {
                    HStack(spacing: 4) {
                        Text(label).font(CodegTheme.caption.weight(.medium))
                        Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(palette.accent)
                }
            } else {
                Text(label).font(CodegTheme.caption).foregroundStyle(palette.accent)
            }
        }
    }

    private func renderCollapsible(_ el: JsonRenderSpecDocument.Element, in doc: JsonRenderSpecDocument, depth: Int) -> some View {
        let title = resolvedString(el.props["title"] ?? el.props["label"]) ?? "详情"
        let isOpen = expandedIds.contains(el.id)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    if isOpen { expandedIds.remove(el.id) } else { expandedIds.insert(el.id) }
                }
            } label: {
                HStack {
                    Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(palette.text)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())

            if isOpen {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(el.children, id: \.self) { childId in
                        renderElement(id: childId, in: doc, depth: depth + 1)
                    }
                }
                .padding(.leading, 8)
            }
        }
    }

    private func renderTable(_ el: JsonRenderSpecDocument.Element) -> some View {
        let columns = (el.props["columns"] as? [Any])?.compactMap { col -> String? in
            if let s = col as? String { return s }
            if let d = col as? [String: Any] { return (d["label"] as? String) ?? (d["key"] as? String) }
            return nil
        } ?? []
        let rows = (el.props["rows"] as? [[Any]]) ?? []
        return ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                if !columns.isEmpty {
                    HStack(spacing: 12) {
                        ForEach(Array(columns.enumerated()), id: \.offset) { _, col in
                            Text(col)
                                .font(CodegTheme.micro.weight(.semibold))
                                .foregroundStyle(palette.textSecondary)
                                .frame(minWidth: 72, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(palette.surface)
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                    Divider().overlay(palette.border.opacity(0.6))
                    HStack(spacing: 12) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(String(describing: cell))
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.text)
                                .frame(minWidth: 72, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .id(rIdx)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.5))
        }
    }

    private func renderFallback(_ el: JsonRenderSpecDocument.Element, in doc: JsonRenderSpecDocument, depth: Int) -> some View {
        let text = resolvedString(el.props["title"] ?? el.props["text"] ?? el.props["label"])
        return VStack(alignment: .leading, spacing: 6) {
            if let text, !text.isEmpty {
                Text(text)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(el.children, id: \.self) { childId in
                renderElement(id: childId, in: doc, depth: depth + 1)
            }
        }
    }

    // MARK: - State & Visibility Helpers

    private func isVisible(_ raw: Any?) -> Bool {
        guard let raw else { return true }
        if let b = raw as? Bool { return b }
        if let arr = raw as? [Any] {
            return arr.allSatisfy { isVisible($0) }
        }
        if let dict = raw as? [String: Any] {
            if let statePath = (dict["$state"] as? String) ?? (dict["path"] as? String) {
                let current = stateValue(at: statePath)
                if let eq = dict["eq"] {
                    return stringEqual(current, resolveOperand(eq))
                }
                if let neq = dict["neq"] {
                    return !stringEqual(current, resolveOperand(neq))
                }
                if let inList = dict["in"] as? [Any] {
                    return inList.contains { stringEqual(current, resolveOperand($0)) }
                }
                if let notFlag = dict["not"] as? Bool, notFlag {
                    return !isTruthy(current)
                }
                return isTruthy(current)
            }
            if let eqArr = dict["eq"] as? [Any], eqArr.count == 2 {
                return stringEqual(resolveOperand(eqArr[0]), resolveOperand(eqArr[1]))
            }
            if let neqArr = dict["neq"] as? [Any], neqArr.count == 2 {
                return !stringEqual(resolveOperand(neqArr[0]), resolveOperand(neqArr[1]))
            }
            if let andList = (dict["$and"] as? [Any]) ?? (dict["and"] as? [Any]) {
                return andList.allSatisfy { isVisible($0) }
            }
            if let orList = (dict["$or"] as? [Any]) ?? (dict["or"] as? [Any]) {
                return orList.contains { isVisible($0) }
            }
            if let notCond = dict["not"] {
                return !isVisible(notCond)
            }
        }
        return true
    }

    private func resolveOperand(_ raw: Any) -> Any? {
        if let dict = raw as? [String: Any],
           let path = (dict["$state"] as? String) ?? (dict["$bindState"] as? String) ?? (dict["path"] as? String) {
            return stateValue(at: path)
        }
        return raw
    }

    private func bindStatePath(_ raw: Any?) -> String? {
        guard let dict = raw as? [String: Any] else { return nil }
        return (dict["$bindState"] as? String) ?? (dict["$state"] as? String)
    }

    private func resolvedString(_ raw: Any?) -> String? {
        if let s = raw as? String { return s }
        if let n = raw as? NSNumber { return n.stringValue }
        if let dict = raw as? [String: Any], let path = (dict["$state"] as? String) ?? (dict["$bindState"] as? String) {
            if let v = stateValue(at: path) {
                return (v as? String) ?? String(describing: v)
            }
        }
        return nil
    }

    private func stateValue(at pointer: String) -> Any? {
        let comps = pointer.split(separator: "/").map(String.init)
        var cur: Any? = stateStore
        for c in comps {
            if let d = cur as? [String: Any] {
                cur = d[c]
            } else {
                return nil
            }
        }
        return cur
    }

    private func setStateValue(_ value: Any, at pointer: String) {
        let comps = pointer.split(separator: "/").map(String.init)
        guard !comps.isEmpty else { return }
        Self.assignNested(&stateStore, path: comps, value: value)
    }

    private static func assignNested(_ dict: inout [String: Any], path: [String], value: Any) {
        guard let first = path.first else { return }
        if path.count == 1 {
            dict[first] = value
            return
        }
        var child = (dict[first] as? [String: Any]) ?? [:]
        assignNested(&child, path: Array(path.dropFirst()), value: value)
        dict[first] = child
    }

    private func stringEqual(_ a: Any?, _ b: Any?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return String(describing: a) == String(describing: b)
    }

    private func isTruthy(_ v: Any?) -> Bool {
        guard let v else { return false }
        if let b = v as? Bool { return b }
        if let s = v as? String { return !s.isEmpty }
        if let n = v as? NSNumber { return n.doubleValue != 0 }
        return true
    }

    private func parseSpacing(_ raw: Any?) -> CGFloat {
        if let s = raw as? String {
            switch s.lowercased() {
            case "xs": return 4
            case "sm": return 6
            case "md": return 10
            case "lg": return 14
            case "xl": return 18
            default: return CGFloat(Double(s) ?? 10)
            }
        }
        if let n = raw as? NSNumber { return CGFloat(n.doubleValue) }
        return 10
    }
}

// MARK: - Split Markdown Text Into Regular Markdown + Native `spec` UI Cards

enum MarkdownSpecSegment: Identifiable {
    case markdown(id: String, text: String)
    case spec(id: String, text: String)

    var id: String {
        switch self {
        case .markdown(let id, _): return id
        case .spec(let id, _): return id
        }
    }

    static func split(_ input: String) -> [MarkdownSpecSegment] {
        // Ultra-fast path: no spec fence present
        if !input.contains("```spec") && !input.contains("```json-render") {
            return [.markdown(id: "md-0", text: input)]
        }

        let lines = input.components(separatedBy: "\n")
        var segments: [MarkdownSpecSegment] = []
        var buffer: [String] = []
        var inSpec = false
        var idx = 0

        func flushBuffer() {
            let joined = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            buffer.removeAll(keepingCapacity: true)
            guard !joined.isEmpty else { return }
            if inSpec {
                segments.append(.spec(id: "spec-\(idx)", text: joined))
            } else {
                segments.append(.markdown(id: "md-\(idx)", text: joined))
            }
            idx += 1
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !inSpec {
                if trimmed == "```spec" || trimmed.hasPrefix("```spec ") || trimmed == "```json-render" {
                    flushBuffer()
                    inSpec = true
                } else {
                    buffer.append(line)
                }
            } else {
                if trimmed == "```" {
                    flushBuffer()
                    inSpec = false
                } else {
                    buffer.append(line)
                }
            }
        }
        flushBuffer()
        return segments
    }
}
