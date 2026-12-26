import SwiftUI

// MARK: - Native SwiftUI Renderer for Codeg `json-render` (`spec` JSON Patch UI Trees)
// Full parity with `@json-render/core` + `@json-render/shadcn` + Codeg Personal Agent spec guide:
// - RFC 6902 JSONL patch streams (`/root`, `/elements/...`, `/state/...`, `/-`, nested array indices)
// - Dynamic lists (`repeat: { statePath, key }`, including nested `{ "$item": ... }` & Rule-13 filtered `visible`)
// - Dynamic expressions (`$state`, `$bindState`, `$item`, `$bindItem`, `$index`, `$template`, `$cond/$then/$else`)
// - Interactive `Tabs`, `Accordion`, `Collapsible`, `Button` (`setState`/`pushState`/`removeState`), `ToggleGroup`, `Table`, `Carousel`

struct JsonRenderSpecDocument {
    struct RepeatSpec {
        let statePathRaw: Any // String pointer like "/items" OR dict `{"$item": "sub"}`
        let keyField: String?
    }

    struct Element {
        let id: String
        let type: String
        let props: [String: Any]
        let children: [String]
        let slots: [String: [String]]
        let visible: Any?
        let repeatSpec: RepeatSpec?
        let on: [String: Any]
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
        var stateRoot: Any = [String: Any]()

        // Case 1: Single full JSON object `{ "root": ..., "elements": ..., "state": ... }`
        if let fullData = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: fullData) as? [String: Any],
           let r = obj["root"] as? String,
           let els = obj["elements"] as? [String: [String: Any]] {
            rootId = r
            rawElements = els
            if let st = obj["state"] as? [String: Any] {
                stateRoot = st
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
                    } else if path == "/elements", let dict = value as? [String: [String: Any]] {
                        rawElements = dict
                    } else if path.hasPrefix("/elements/") {
                        let comps = pointerSegments(String(path.dropFirst("/elements/".count)))
                        if comps.count == 1, let dict = value as? [String: Any] {
                            rawElements[comps[0]] = dict
                        } else if comps.count >= 2 {
                            var elObj: Any = rawElements[comps[0]] ?? [String: Any]()
                            elObj = applyPatchValue(elObj, segments: Array(comps.dropFirst()), value: value, isRemove: false)
                            if let updated = elObj as? [String: Any] {
                                rawElements[comps[0]] = updated
                            }
                        }
                    } else if path == "/state", let dict = value as? [String: Any] {
                        stateRoot = dict
                    } else if path.hasPrefix("/state/") {
                        let comps = pointerSegments(String(path.dropFirst("/state/".count)))
                        if !comps.isEmpty {
                            stateRoot = applyPatchValue(stateRoot, segments: comps, value: value, isRemove: false)
                        }
                    }
                } else if op == "remove" {
                    if path.hasPrefix("/elements/") {
                        let comps = pointerSegments(String(path.dropFirst("/elements/".count)))
                        if comps.count == 1 {
                            rawElements.removeValue(forKey: comps[0])
                        } else if comps.count >= 2, let existing = rawElements[comps[0]] {
                            let updated = applyPatchValue(existing, segments: Array(comps.dropFirst()), value: nil, isRemove: true)
                            if let dict = updated as? [String: Any] {
                                rawElements[comps[0]] = dict
                            }
                        }
                    } else if path.hasPrefix("/state/") {
                        let comps = pointerSegments(String(path.dropFirst("/state/".count)))
                        if !comps.isEmpty {
                            stateRoot = applyPatchValue(stateRoot, segments: comps, value: nil, isRemove: true)
                        }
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
            let children: [String] = {
                if let strs = dict["children"] as? [String] { return strs }
                if let anys = dict["children"] as? [Any] { return anys.compactMap { $0 as? String } }
                return []
            }()
            var slots: [String: [String]] = [:]
            if let rawSlots = dict["slots"] as? [String: Any] {
                for (slotName, rawList) in rawSlots {
                    if let strs = rawList as? [String] {
                        slots[slotName] = strs
                    } else if let anys = rawList as? [Any] {
                        slots[slotName] = anys.compactMap { $0 as? String }
                    }
                }
            }
            let visible = dict["visible"]
            let repeatSpec: RepeatSpec? = {
                if let rep = dict["repeat"] as? [String: Any], let sp = rep["statePath"] ?? rep["path"] {
                    return RepeatSpec(statePathRaw: sp, keyField: rep["key"] as? String)
                }
                if let repStr = dict["repeat"] as? String, !repStr.isEmpty {
                    return RepeatSpec(statePathRaw: repStr, keyField: nil)
                }
                return nil
            }()
            let on = (dict["on"] as? [String: Any]) ?? [:]
            parsedElements[id] = Element(
                id: id,
                type: type,
                props: props,
                children: children,
                slots: slots,
                visible: visible,
                repeatSpec: repeatSpec,
                on: on
            )
        }
        let initialState = (stateRoot as? [String: Any]) ?? [:]
        return JsonRenderSpecDocument(root: resolvedRoot, elements: parsedElements, initialState: initialState)
    }

    static func pointerSegments(_ raw: String) -> [String] {
        raw.split(separator: "/").map { seg in
            String(seg)
                .replacingOccurrences(of: "~1", with: "/")
                .replacingOccurrences(of: "~0", with: "~")
        }
    }

    /// Recursively applies RFC 6902 add/replace/remove across arbitrarily nested dicts AND arrays.
    static func applyPatchValue(_ container: Any, segments: [String], value: Any?, isRemove: Bool) -> Any {
        guard let head = segments.first else {
            return value ?? NSNull()
        }
        let tail = Array(segments.dropFirst())
        let isArrayStep = (head == "-") || (Int(head) != nil && (container is [Any]))

        if isArrayStep {
            var arr = (container as? [Any]) ?? []
            if tail.isEmpty {
                if isRemove {
                    if let idx = Int(head), idx >= 0, idx < arr.count {
                        arr.remove(at: idx)
                    }
                } else if head == "-" {
                    if let value { arr.append(value) }
                } else if let idx = Int(head), idx >= 0 {
                    if let value {
                        if idx < arr.count {
                            arr[idx] = value
                        } else {
                            arr.append(value)
                        }
                    }
                }
                return arr
            } else {
                let idx: Int
                if head == "-" {
                    arr.append(defaultContainer(forNextKey: tail[0]))
                    idx = arr.count - 1
                } else if let parsed = Int(head), parsed >= 0 {
                    while arr.count <= parsed {
                        arr.append(defaultContainer(forNextKey: tail[0]))
                    }
                    idx = parsed
                } else {
                    return arr
                }
                arr[idx] = applyPatchValue(arr[idx], segments: tail, value: value, isRemove: isRemove)
                return arr
            }
        }

        // Dictionary step
        var dict = (container as? [String: Any]) ?? [:]
        if tail.isEmpty {
            if isRemove || value == nil {
                dict.removeValue(forKey: head)
            } else if let value {
                dict[head] = value
            }
            return dict
        }

        let nextKey = tail[0]
        let existing = dict[head] ?? defaultContainer(forNextKey: nextKey)
        dict[head] = applyPatchValue(existing, segments: tail, value: value, isRemove: isRemove)
        return dict
    }

    private static func defaultContainer(forNextKey key: String) -> Any {
        if key == "-" || Int(key) != nil { return [Any]() }
        return [String: Any]()
    }
}

// MARK: - Repeat Scope

private struct JsonRenderRepeatScope {
    let item: Any
    let index: Int
    let basePath: String?
}

// MARK: - Main SwiftUI View

struct JsonRenderSpecView: View {
    @Environment(\.codegPalette) private var palette
    @Environment(\.openURL) private var openURL
    let specText: String

    @State private var doc: JsonRenderSpecDocument?
    @State private var stateStore: [String: Any] = [:]
    @State private var userMutatedTopKeys: Set<String> = []
    @State private var localTabs: [String: String] = [:]
    @State private var expandedIds: Set<String> = []

    let streaming: Bool

    init(specText: String, streaming: Bool = false) {
        self.streaming = streaming
        self.specText = specText
        let parsed = JsonRenderSpecDocument.parse(specText)
        _doc = State(initialValue: parsed)
        var initial = parsed?.initialState ?? [:]
        var seededTabs: [String: String] = [:]
        if let parsed {
            for el in parsed.elements.values where el.type == "Tabs" {
                let tabs = ((el.props["tabs"] as? [Any]) ?? []).compactMap { $0 as? [String: Any] }
                let firstVal = (el.props["defaultValue"] as? String)
                    ?? (tabs.first?["value"] as? String)
                guard let seedVal = firstVal, !seedVal.isEmpty else { continue }
                seededTabs[el.id] = seedVal
                if let bp = Self.extractBindPath(el.props["value"]) ?? (el.props["$bindState"] as? String) {
                    let comps = JsonRenderSpecDocument.pointerSegments(bp)
                    if Self.readPointer(initial, segments: comps) == nil, !comps.isEmpty {
                        if let updated = JsonRenderSpecDocument.applyPatchValue(initial, segments: comps, value: seedVal, isRemove: false) as? [String: Any] {
                            initial = updated
                        }
                    }
                }
            }
        }
        _stateStore = State(initialValue: initial)
        _localTabs = State(initialValue: seededTabs)
    }

    private static func extractBindPath(_ raw: Any?) -> String? {
        guard let dict = raw as? [String: Any] else { return nil }
        return (dict["$bindState"] as? String) ?? (dict["$state"] as? String)
    }

    private static func readPointer(_ root: Any, segments: [String]) -> Any? {
        var cur: Any? = root
        for c in segments {
            if let d = cur as? [String: Any] {
                cur = d[c]
            } else if let a = cur as? [Any], let idx = Int(c), idx >= 0, idx < a.count {
                cur = a[idx]
            } else {
                return nil
            }
        }
        return cur
    }

    var body: some View {
        Group {
            if let doc {
                renderElement(id: doc.root, in: doc, scope: nil, depth: 0)
            } else {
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
            // Merge streamed initialState updates while preserving any state paths the user already mutated interactively.
            for (k, v) in parsed.initialState where !userMutatedTopKeys.contains(k) {
                stateStore[k] = v
            }
            // Seed default active tab value into bound state paths so panels gated on
            // `visible: { "$state": "/tab", "eq": ... }` render immediately on first load.
            for el in parsed.elements.values where el.type == "Tabs" {
                let tabs = ((el.props["tabs"] as? [Any]) ?? []).compactMap { $0 as? [String: Any] }
                let firstVal = (el.props["defaultValue"] as? String)
                    ?? (tabs.first?["value"] as? String)
                guard let seedVal = firstVal, !seedVal.isEmpty else { continue }
                if let bp = bindStatePath(el.props["value"]) ?? (el.props["$bindState"] as? String) {
                    if stateValue(at: bp) == nil {
                        setStateValue(seedVal, at: bp, userInitiated: false)
                    }
                }
                if localTabs[el.id] == nil {
                    localTabs[el.id] = seedVal
                }
            }
        }
    }

    // MARK: - Recursive Native SwiftUI Renderer

    private func renderElement(
        id: String,
        in doc: JsonRenderSpecDocument,
        scope: JsonRenderRepeatScope?,
        depth: Int
    ) -> AnyView {
        guard depth < 24, let el = doc.elements[id] else {
            return AnyView(EmptyView())
        }
        // Rule 13: If `repeat` AND `visible` referencing `$item`/`$index` sit on the SAME element,
        // `visible` filters each repeated item rather than hiding the container itself!
        let itemLevelVisibility = el.repeatSpec != nil && referencesItemScope(el.visible)
        if !itemLevelVisibility && !isVisible(el.visible, scope: scope) {
            return AnyView(EmptyView())
        }

        switch el.type {
        case "Card":
            return AnyView(renderCard(el, in: doc, scope: scope, depth: depth))
        case "Tabs":
            return AnyView(renderTabs(el, in: doc, scope: scope, depth: depth))
        case "TabContent", "TabsContent":
            return AnyView(renderTabContent(el, in: doc, scope: scope, depth: depth))
        case "Stack", "VStack", "HStack", "Flex", "Box", "Container", "Section":
            return AnyView(renderStack(el, in: doc, scope: scope, depth: depth))
        case "Grid":
            return AnyView(renderGrid(el, in: doc, scope: scope, depth: depth))
        case "Heading", "Title":
            return AnyView(renderHeading(el, scope: scope))
        case "Text", "Paragraph", "Label", "Caption", "Markdown":
            return AnyView(renderText(el, scope: scope))
        case "Badge", "Tag", "Pill", "Chip":
            return AnyView(renderBadge(el, scope: scope))
        case "Separator", "Divider":
            return AnyView(Divider().overlay(palette.border.opacity(0.75)).padding(.vertical, 4))
        case "Alert", "Callout", "Banner":
            return AnyView(renderAlert(el, in: doc, scope: scope, depth: depth))
        case "Metric", "Stat", "Kpi":
            return AnyView(renderMetric(el, scope: scope))
        case "Progress":
            return AnyView(renderProgress(el, scope: scope))
        case "Spinner":
            return AnyView(renderSpinner(el, scope: scope))
        case "Skeleton":
            return AnyView(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.surface)
                    .frame(height: 18)
            )
        case "Avatar":
            return AnyView(renderAvatar(el, scope: scope))
        case "Image":
            return AnyView(renderImage(el, scope: scope))
        case "Link":
            return AnyView(renderLink(el, scope: scope))
        case "Button":
            return AnyView(renderButton(el, scope: scope))
        case "ToggleGroup", "ButtonGroup":
            return AnyView(renderButtonGroup(el, scope: scope))
        case "Toggle", "Switch", "Checkbox":
            return AnyView(renderToggleControl(el, scope: scope))
        case "Accordion":
            return AnyView(renderAccordion(el, in: doc, scope: scope, depth: depth))
        case "Collapsible", "AccordionItem":
            return AnyView(renderCollapsible(el, in: doc, scope: scope, depth: depth))
        case "Carousel":
            return AnyView(renderCarousel(el, in: doc, scope: scope, depth: depth))
        case "AreaChart", "BarChart", "LineChart", "PieChart", "RadarChart", "RadialChart", "ScatterChart":
            var props = el.props.compactMapValues { resolveValue($0, scope: scope) }
            let height = min(600, max(120, resolvedNumber(props["height"], scope: scope) ?? 250))
            props["height"] = height
            let extra = ["PieChart", "RadarChart", "RadialChart"].contains(el.type) && props["legend"] as? Bool == true
            let chart: [String: Any] = ["type": el.type, "props": props, "streaming": streaming]
            return AnyView(AssistantRenderer(payload: ["chart": chart])
                .frame(maxWidth: .infinity).frame(height: CGFloat(height) + (extra ? 50 : 0)))
        case "Table":
            return AnyView(renderTable(el, scope: scope))
        default:
            return AnyView(renderFallback(el, in: doc, scope: scope, depth: depth))
        }
    }

    /// Renders all child elements of `el`, expanding `el.repeatSpec` (if present) once per matching array item,
    /// and also including any named `slots` children.
    @ViewBuilder
    private func renderChildren(
        of el: JsonRenderSpecDocument.Element,
        in doc: JsonRenderSpecDocument,
        scope: JsonRenderRepeatScope?,
        depth: Int
    ) -> some View {
        let allChildIds = allChildrenIds(of: el)
        if let rep = el.repeatSpec {
            let items = resolveRepeatItems(rep, scope: scope)
            let filterByItem = referencesItemScope(el.visible)
            ForEach(Array(items.enumerated()), id: \.offset) { idx, entry in
                let itemScope = JsonRenderRepeatScope(
                    item: entry.item,
                    index: idx,
                    basePath: entry.basePath
                )
                if !filterByItem || isVisible(el.visible, scope: itemScope) {
                    ForEach(allChildIds, id: \.self) { childId in
                        renderElement(id: childId, in: doc, scope: itemScope, depth: depth + 1)
                    }
                }
            }
        } else {
            ForEach(allChildIds, id: \.self) { childId in
                renderElement(id: childId, in: doc, scope: scope, depth: depth + 1)
            }
        }
    }

    private func allChildrenIds(of el: JsonRenderSpecDocument.Element) -> [String] {
        var ids = el.children
        if !el.slots.isEmpty {
            for key in el.slots.keys.sorted() {
                if let list = el.slots[key] {
                    ids.append(contentsOf: list)
                }
            }
        }
        return ids
    }

    private func resolveRepeatItems(
        _ rep: JsonRenderSpecDocument.RepeatSpec,
        scope: JsonRenderRepeatScope?
    ) -> [(item: Any, basePath: String?)] {
        if let path = rep.statePathRaw as? String {
            guard let arr = stateValue(at: path) as? [Any] else { return [] }
            let cleanBase = path.hasPrefix("/") ? path : "/\(path)"
            return arr.enumerated().map { idx, val in
                (val, "\(cleanBase)/\(idx)")
            }
        }
        if let dict = rep.statePathRaw as? [String: Any] {
            if let field = dict["$item"] as? String, let scope {
                let raw = readItemField(scope.item, field: field)
                guard let arr = raw as? [Any] else { return [] }
                return arr.enumerated().map { idx, val in
                    let bp: String? = scope.basePath.map { base in
                        field.isEmpty ? "\(base)/\(idx)" : "\(base)/\(field)/\(idx)"
                    }
                    return (val, bp)
                }
            }
            if let path = dict["$state"] as? String, let arr = stateValue(at: path) as? [Any] {
                let cleanBase = path.hasPrefix("/") ? path : "/\(path)"
                return arr.enumerated().map { idx, val in
                    (val, "\(cleanBase)/\(idx)")
                }
            }
        }
        return []
    }

    // MARK: Card (Matches Web: Tinted Header + Elevated Body)

    private func renderCard(
        _ el: JsonRenderSpecDocument.Element,
        in doc: JsonRenderSpecDocument,
        scope: JsonRenderRepeatScope?,
        depth: Int
    ) -> some View {
        let title = resolvedString(el.props["title"], scope: scope)
        let description = resolvedString(el.props["description"] ?? el.props["subtitle"], scope: scope)
        let hasHeader = !(title ?? "").isEmpty || !(description ?? "").isEmpty
        let hasBody = !allChildrenIds(of: el).isEmpty

        let cardBody = VStack(alignment: .leading, spacing: 0) {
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

                if hasBody {
                    Divider().overlay(palette.border.opacity(0.75))
                }
            }

            if hasBody {
                VStack(alignment: .leading, spacing: 10) {
                    renderChildren(of: el, in: doc, scope: scope, depth: depth)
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

        if el.on["press"] != nil {
            return AnyView(
                Button {
                    executeEvent(el.on["press"], scope: scope)
                } label: {
                    cardBody
                }
                .buttonStyle(.plain)
            )
        }
        return AnyView(cardBody)
    }

    // MARK: Tabs (Interactive Pill Bar Switching State & Child Panels)

    private func renderTabs(
        _ el: JsonRenderSpecDocument.Element,
        in doc: JsonRenderSpecDocument,
        scope: JsonRenderRepeatScope?,
        depth: Int
    ) -> some View {
        let tabs: [(value: String, label: String)] = {
            guard let arr = resolveValue(el.props["tabs"], scope: scope) as? [Any] else { return [] }
            return arr.compactMap { rawItem -> (String, String)? in
                guard let item = rawItem as? [String: Any],
                      let val = resolvedString(item["value"], scope: scope) else { return nil }
                let lbl = resolvedString(item["label"], scope: scope) ?? val
                return (val, lbl)
            }
        }()
        let boundPath = bindStatePath(el.props["value"]) ?? (el.props["$bindState"] as? String)
        let activeValue: String = {
            if let bp = boundPath, let s = stateValue(at: bp) as? String, !s.isEmpty {
                return s
            }
            if let local = localTabs[el.id], !local.isEmpty {
                return local
            }
            if let def = resolvedString(el.props["defaultValue"], scope: scope), !def.isEmpty {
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
                                        setStateValue(tab.value, at: bp, userInitiated: true)
                                    }
                                    localTabs[el.id] = tab.value
                                    executeEvent(el.on["change"], scope: scope)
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

            if let slotKids = el.slots[activeValue], !slotKids.isEmpty {
                ForEach(slotKids, id: \.self) { childId in
                    renderElement(id: childId, in: doc, scope: scope, depth: depth + 1)
                }
            } else {
                ForEach(el.children, id: \.self) { childId in
                    if let child = doc.elements[childId] {
                        let childTabKey = resolvedString(child.props["value"] ?? child.props["tab"], scope: scope)
                        if let tabVal = childTabKey, !tabs.isEmpty {
                            if tabVal == activeValue {
                                renderElement(id: childId, in: doc, scope: scope, depth: depth + 1)
                            }
                        } else if tabs.contains(where: { $0.value == childId }) {
                            if childId == activeValue {
                                renderElement(id: childId, in: doc, scope: scope, depth: depth + 1)
                            }
                        } else {
                            renderElement(id: childId, in: doc, scope: scope, depth: depth + 1)
                        }
                    }
                }
            }
        }
    }

    private func renderTabContent(
        _ el: JsonRenderSpecDocument.Element,
        in doc: JsonRenderSpecDocument,
        scope: JsonRenderRepeatScope?,
        depth: Int
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            renderChildren(of: el, in: doc, scope: scope, depth: depth)
        }
    }

    // MARK: Stack & Grid

    private func renderStack(
        _ el: JsonRenderSpecDocument.Element,
        in doc: JsonRenderSpecDocument,
        scope: JsonRenderRepeatScope?,
        depth: Int
    ) -> some View {
        let dir = (resolvedString(el.props["direction"], scope: scope) ?? (el.type == "HStack" ? "horizontal" : "vertical")).lowercased()
        let gap = parseSpacing(el.props["gap"])
        let isHorizontal = dir == "horizontal" || dir == "row"
        let wrap = resolvedBool(el.props["wrap"], scope: scope) ?? false
        let alignStr = (resolvedString(el.props["align"], scope: scope) ?? "").lowercased()

        let stackView = Group {
            if isHorizontal {
                if wrap {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: verticalAlignment(alignStr), spacing: gap) {
                            renderChildren(of: el, in: doc, scope: scope, depth: depth)
                        }
                    }
                } else {
                    HStack(alignment: verticalAlignment(alignStr), spacing: gap) {
                        renderChildren(of: el, in: doc, scope: scope, depth: depth)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(alignment: horizontalAlignment(alignStr), spacing: gap) {
                    renderChildren(of: el, in: doc, scope: scope, depth: depth)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        if el.on["press"] != nil {
            return AnyView(
                Button {
                    executeEvent(el.on["press"], scope: scope)
                } label: {
                    stackView
                }
                .buttonStyle(.plain)
            )
        }
        return AnyView(stackView)
    }

    private func verticalAlignment(_ str: String) -> VerticalAlignment {
        switch str {
        case "center": return .center
        case "end", "bottom": return .bottom
        default: return .top
        }
    }

    private func horizontalAlignment(_ str: String) -> HorizontalAlignment {
        switch str {
        case "center": return .center
        case "end", "trailing": return .trailing
        default: return .leading
        }
    }

    private func renderGrid(
        _ el: JsonRenderSpecDocument.Element,
        in doc: JsonRenderSpecDocument,
        scope: JsonRenderRepeatScope?,
        depth: Int
    ) -> some View {
        let colsCount = max(1, min(4, Int(resolvedNumber(el.props["columns"], scope: scope) ?? 2)))
        let gap = parseSpacing(el.props["gap"])
        let gridCols = Array(repeating: GridItem(.flexible(), spacing: gap, alignment: .top), count: colsCount)
        return LazyVGrid(columns: gridCols, alignment: .leading, spacing: gap) {
            renderChildren(of: el, in: doc, scope: scope, depth: depth)
        }
    }

    // MARK: Typography, Badges, Alerts, Metrics

    private func renderHeading(_ el: JsonRenderSpecDocument.Element, scope: JsonRenderRepeatScope?) -> some View {
        let text = resolvedString(el.props["text"] ?? el.props["title"] ?? el.props["content"], scope: scope) ?? ""
        let levelStr = (resolvedString(el.props["level"], scope: scope) ?? "h3").lowercased()
        let fontSize: CGFloat = {
            switch levelStr {
            case "h1", "1": return 19
            case "h2", "2": return 17
            case "h3", "3": return 15.5
            default: return 14.5
            }
        }()
        return Group {
            if !text.isEmpty {
                Text(text)
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, levelStr == "h3" || levelStr == "h2" ? 4 : 2)
            }
        }
    }

    private func renderText(_ el: JsonRenderSpecDocument.Element, scope: JsonRenderRepeatScope?) -> some View {
        let text = resolvedString(el.props["text"] ?? el.props["content"] ?? el.props["value"], scope: scope) ?? ""
        let variant = (resolvedString(el.props["variant"] ?? el.props["tone"] ?? el.props["size"], scope: scope) ?? "body").lowercased()
        let isMuted = variant == "muted" || variant == "caption" || variant == "secondary" || variant == "sm"
        let isCode = variant == "code"
        let isLead = variant == "lead" || variant == "lg"

        return Group {
            if !text.isEmpty {
                if isCode {
                    Text(text)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(palette.text)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(palette.inlineCodeBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(text)
                        .font(.system(size: isMuted ? 12.5 : (isLead ? 15.5 : 14), weight: isLead ? .medium : .regular))
                        .foregroundStyle(isMuted ? palette.textSecondary : palette.text)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func renderBadge(_ el: JsonRenderSpecDocument.Element, scope: JsonRenderRepeatScope?) -> some View {
        let text = resolvedString(el.props["text"] ?? el.props["label"] ?? el.props["value"], scope: scope) ?? ""
        let variant = (resolvedString(el.props["variant"], scope: scope) ?? "default").lowercased()
        let tint: Color = {
            switch variant {
            case "destructive", "danger", "error": return palette.destructive
            case "success": return palette.success
            case "warning": return palette.warning
            case "outline", "secondary": return palette.textSecondary
            default: return palette.accent
            }
        }()
        return Group {
            if !text.isEmpty {
                Text(text)
                    .font(CodegTheme.micro.weight(.semibold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(variant == "outline" ? Color.clear : tint.opacity(0.14), in: Capsule())
                    .overlay(Capsule().stroke(tint.opacity(variant == "outline" ? 0.5 : 0.28), lineWidth: 0.6))
            }
        }
    }

    private func renderAlert(
        _ el: JsonRenderSpecDocument.Element,
        in doc: JsonRenderSpecDocument,
        scope: JsonRenderRepeatScope?,
        depth: Int
    ) -> some View {
        let title = resolvedString(el.props["title"], scope: scope)
        let message = resolvedString(el.props["message"] ?? el.props["description"] ?? el.props["text"], scope: scope)
        let variant = (resolvedString(el.props["type"] ?? el.props["variant"], scope: scope) ?? "info").lowercased()
        let tint: Color = {
            switch variant {
            case "error", "destructive", "danger": return palette.destructive
            case "warning": return palette.warning
            case "success": return palette.success
            default: return Color(red: 0.28, green: 0.52, blue: 0.98)
            }
        }()

        return VStack(alignment: .leading, spacing: 5) {
            if let title, !title.isEmpty {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(tint)
            }
            if let message, !message.isEmpty {
                Text(message)
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.textSecondary)
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !allChildrenIds(of: el).isEmpty {
                renderChildren(of: el, in: doc, scope: scope, depth: depth)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(tint.opacity(0.32), lineWidth: 0.7)
        )
    }

    private func renderMetric(_ el: JsonRenderSpecDocument.Element, scope: JsonRenderRepeatScope?) -> some View {
        let label = resolvedString(el.props["label"] ?? el.props["title"], scope: scope) ?? ""
        let value = resolvedString(el.props["value"], scope: scope) ?? ""
        let delta = resolvedString(el.props["delta"] ?? el.props["change"] ?? el.props["detail"], scope: scope)
        return VStack(alignment: .leading, spacing: 4) {
            if !label.isEmpty {
                Text(label)
                    .font(CodegTheme.micro)
                    .foregroundStyle(palette.textTertiary)
            }
            Text(value)
                .font(.system(size: 20, weight: .bold).monospacedDigit())
                .foregroundStyle(palette.text)
            if let delta, !delta.isEmpty {
                Text(delta)
                    .font(CodegTheme.micro.weight(.medium))
                    .foregroundStyle(delta.hasPrefix("-") ? palette.destructive : palette.success)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
    }

    private func renderProgress(_ el: JsonRenderSpecDocument.Element, scope: JsonRenderRepeatScope?) -> some View {
        let val = resolvedNumber(el.props["value"], scope: scope) ?? 0
        let maxVal = resolvedNumber(el.props["max"], scope: scope) ?? 100
        let ratio = max(0, min(1, maxVal > 0 ? val / maxVal : 0))
        let label = resolvedString(el.props["label"], scope: scope)
        return VStack(alignment: .leading, spacing: 4) {
            if let label, !label.isEmpty {
                HStack {
                    Text(label).font(CodegTheme.caption).foregroundStyle(palette.textSecondary)
                    Spacer()
                    Text("\(Int(ratio * 100))%").font(CodegTheme.micro.monospacedDigit()).foregroundStyle(palette.textTertiary)
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.surface)
                    Capsule().fill(palette.accent).frame(width: geo.size.width * ratio)
                }
            }
            .frame(height: 6)
        }
    }

    private func renderSpinner(_ el: JsonRenderSpecDocument.Element, scope: JsonRenderRepeatScope?) -> some View {
        let label = resolvedString(el.props["label"], scope: scope)
        return HStack(spacing: 8) {
            ProgressView().controlSize(.small).tint(palette.accent)
            if let label, !label.isEmpty {
                Text(label).font(CodegTheme.caption).foregroundStyle(palette.textSecondary)
            }
        }
    }

    private func renderAvatar(_ el: JsonRenderSpecDocument.Element, scope: JsonRenderRepeatScope?) -> some View {
        let name = resolvedString(el.props["name"], scope: scope) ?? "?"
        let initial = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)).uppercased()
        return Text(initial.isEmpty ? "?" : initial)
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(palette.text)
            .frame(width: 28, height: 28)
            .background(palette.surface, in: Circle())
            .overlay(Circle().stroke(palette.border, lineWidth: 0.6))
    }

    private func renderImage(_ el: JsonRenderSpecDocument.Element, scope: JsonRenderRepeatScope?) -> some View {
        let src = resolvedString(el.props["src"], scope: scope) ?? ""
        let alt = resolvedString(el.props["alt"], scope: scope) ?? "图片"
        return Group {
            if let url = URL(string: src), url.scheme == "http" || url.scheme == "https" {
                RenderPhoto(url: url, title: alt)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "photo").foregroundStyle(palette.textTertiary)
                    Text(alt).font(CodegTheme.caption).foregroundStyle(palette.textSecondary)
                }
                .padding(10)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func renderLink(_ el: JsonRenderSpecDocument.Element, scope: JsonRenderRepeatScope?) -> some View {
        let label = resolvedString(el.props["label"] ?? el.props["text"], scope: scope)
            ?? resolvedString(el.props["href"], scope: scope)
            ?? "链接"
        let href = resolvedString(el.props["href"], scope: scope) ?? ""
        return Button {
            if el.on["press"] != nil {
                executeEvent(el.on["press"], scope: scope)
            }
            if let url = URL(string: href), url.scheme == "http" || url.scheme == "https" || url.scheme == "mailto" {
                openURL(url)
            }
        } label: {
            Text(label)
                .font(CodegTheme.caption.weight(.medium))
                .foregroundStyle(palette.accent)
                .underline()
        }
        .buttonStyle(.plain)
    }

    private func renderButton(_ el: JsonRenderSpecDocument.Element, scope: JsonRenderRepeatScope?) -> some View {
        let label = resolvedString(el.props["label"] ?? el.props["text"], scope: scope) ?? "操作"
        let variant = (resolvedString(el.props["variant"], scope: scope) ?? "secondary").lowercased()
        let disabled = resolvedBool(el.props["disabled"], scope: scope) ?? false
        let isPrimary = variant == "primary" || variant == "default"
        let isDanger = variant == "danger" || variant == "destructive"
        return Button {
            executeEvent(el.on["press"], scope: scope)
        } label: {
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isPrimary ? Color.white : (isDanger ? palette.destructive : palette.text))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    isPrimary ? palette.accent : (isDanger ? palette.destructive.opacity(0.14) : palette.surface),
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke(
                        isPrimary ? Color.clear : (isDanger ? palette.destructive.opacity(0.35) : palette.border),
                        lineWidth: 0.6
                    )
                )
        }
        .buttonStyle(CodegButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
    }

    private func renderButtonGroup(_ el: JsonRenderSpecDocument.Element, scope: JsonRenderRepeatScope?) -> some View {
        let items: [(value: String, label: String)] = {
            let raw = resolveValue(el.props["items"] ?? el.props["buttons"], scope: scope) as? [[String: Any]] ?? []
            return raw.compactMap { item in
                guard let val = resolvedString(item["value"], scope: scope) else { return nil }
                let lbl = resolvedString(item["label"], scope: scope) ?? val
                return (val, lbl)
            }
        }()
        let propKey = el.props["selected"] != nil ? "selected" : "value"
        let boundPath = bindStatePath(el.props[propKey])
        let activeVal = (boundPath.flatMap { stateValue(at: $0) as? String })
            ?? localTabs[el.id]
            ?? resolvedString(el.props[propKey], scope: scope)
            ?? items.first?.value ?? ""

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(items, id: \.value) { item in
                    let selected = item.value == activeVal
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            if let bp = boundPath {
                                setStateValue(item.value, at: bp, userInitiated: true)
                            }
                            localTabs[el.id] = item.value
                            executeEvent(el.on["change"], scope: scope)
                        }
                    } label: {
                        Text(item.label)
                            .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? palette.text : palette.textSecondary)
                            .padding(.horizontal, 11)
                            .frame(height: 30)
                            .background(selected ? palette.surface : Color.clear, in: Capsule())
                            .overlay(Capsule().stroke(selected ? palette.borderStrong : palette.border.opacity(0.6), lineWidth: 0.6))
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            }
        }
    }

    private func renderToggleControl(_ el: JsonRenderSpecDocument.Element, scope: JsonRenderRepeatScope?) -> some View {
        let label = resolvedString(el.props["label"], scope: scope) ?? ""
        let propKey = el.props["checked"] != nil ? "checked" : "pressed"
        let boundPath = bindStatePath(el.props[propKey])
        let isOn = (boundPath.flatMap { stateValue(at: $0) as? Bool })
            ?? resolvedBool(el.props[propKey], scope: scope)
            ?? false
        return Button {
            if let bp = boundPath {
                setStateValue(!isOn, at: bp, userInitiated: true)
            }
            executeEvent(el.on["change"], scope: scope)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isOn ? palette.accent : palette.textTertiary)
                Text(label)
                    .font(CodegTheme.secondary)
                    .foregroundStyle(palette.text)
            }
        }
        .buttonStyle(.plain)
    }

    private func renderAccordion(
        _ el: JsonRenderSpecDocument.Element,
        in doc: JsonRenderSpecDocument,
        scope: JsonRenderRepeatScope?,
        depth: Int
    ) -> some View {
        let items = (resolveValue(el.props["items"], scope: scope) as? [[String: Any]]) ?? []
        return VStack(alignment: .leading, spacing: 6) {
            if !items.isEmpty {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                    let title = resolvedString(item["title"], scope: scope) ?? "第 \(idx + 1) 项"
                    let content = resolvedString(item["content"], scope: scope) ?? ""
                    let key = "\(el.id)-acc-\(idx)"
                    let isOpen = expandedIds.contains(key)
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                if isOpen { expandedIds.remove(key) } else { expandedIds.insert(key) }
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Text(title)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(palette.text)
                                    .multilineTextAlignment(.leading)
                                Spacer()
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(palette.textTertiary)
                                    .rotationEffect(.degrees(isOpen ? 180 : 0))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if isOpen && !content.isEmpty {
                            Divider().overlay(palette.border.opacity(0.6))
                            Text(content)
                                .font(CodegTheme.secondary)
                                .foregroundStyle(palette.textSecondary)
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(12)
                        }
                    }
                    .background(palette.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                }
            }
            if !allChildrenIds(of: el).isEmpty {
                renderChildren(of: el, in: doc, scope: scope, depth: depth)
            }
        }
    }

    private func renderCollapsible(
        _ el: JsonRenderSpecDocument.Element,
        in doc: JsonRenderSpecDocument,
        scope: JsonRenderRepeatScope?,
        depth: Int
    ) -> some View {
        let title = resolvedString(el.props["title"] ?? el.props["label"] ?? el.props["trigger"], scope: scope) ?? "详情"
        let defaultOpen = resolvedBool(el.props["defaultOpen"], scope: scope) ?? false
        let stateKey = scope.map { "\(el.id)-\($0.index)" } ?? el.id
        let isOpen = expandedIds.contains(stateKey) != defaultOpen

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    if expandedIds.contains(stateKey) {
                        expandedIds.remove(stateKey)
                    } else {
                        expandedIds.insert(stateKey)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.text)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isOpen {
                Divider().overlay(palette.border.opacity(0.6))
                VStack(alignment: .leading, spacing: 8) {
                    renderChildren(of: el, in: doc, scope: scope, depth: depth)
                }
                .padding(12)
            }
        }
        .background(palette.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
    }

    private func renderCarousel(
        _ el: JsonRenderSpecDocument.Element,
        in doc: JsonRenderSpecDocument,
        scope: JsonRenderRepeatScope?,
        depth: Int
    ) -> some View {
        let items = (resolveValue(el.props["items"], scope: scope) as? [[String: Any]]) ?? []
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    let title = resolvedString(item["title"], scope: scope)
                    let desc = resolvedString(item["description"], scope: scope)
                    VStack(alignment: .leading, spacing: 6) {
                        if let title, !title.isEmpty {
                            Text(title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.text)
                        }
                        if let desc, !desc.isEmpty {
                            Text(desc)
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(12)
                    .frame(width: 220, alignment: .leading)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))
                }
                if !allChildrenIds(of: el).isEmpty {
                    renderChildren(of: el, in: doc, scope: scope, depth: depth)
                }
            }
        }
    }

    private func renderTable(_ el: JsonRenderSpecDocument.Element, scope: JsonRenderRepeatScope?) -> some View {
        let columns: [String] = {
            if let arr = resolveValue(el.props["columns"], scope: scope) as? [Any] {
                return arr.map { resolvedString($0, scope: scope) ?? String(describing: $0) }
            }
            return []
        }()
        let rows: [[Any]] = {
            if let arr = resolveValue(el.props["rows"], scope: scope) as? [[Any]] { return arr }
            if let arr = resolveValue(el.props["rows"], scope: scope) as? [Any] {
                return arr.compactMap { $0 as? [Any] }
            }
            return []
        }()
        let caption = resolvedString(el.props["caption"], scope: scope)

        return VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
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
                                Text(resolvedString(cell, scope: scope) ?? String(describing: cell))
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
            if let caption, !caption.isEmpty {
                Text(caption)
                    .font(CodegTheme.micro)
                    .foregroundStyle(palette.textTertiary)
            }
        }
    }

    private func renderFallback(
        _ el: JsonRenderSpecDocument.Element,
        in doc: JsonRenderSpecDocument,
        scope: JsonRenderRepeatScope?,
        depth: Int
    ) -> some View {
        let text = resolvedString(el.props["title"] ?? el.props["text"] ?? el.props["label"], scope: scope)
        return VStack(alignment: .leading, spacing: 6) {
            if let text, !text.isEmpty {
                Text(text)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            renderChildren(of: el, in: doc, scope: scope, depth: depth)
        }
    }

    // MARK: - Interactive Event Actions (`setState` / `pushState` / `removeState` / `pa.open`)

    private func executeEvent(_ raw: Any?, scope: JsonRenderRepeatScope?) {
        guard let raw else { return }
        if let arr = raw as? [Any] {
            for item in arr { executeEvent(item, scope: scope) }
            return
        }
        guard let binding = raw as? [String: Any],
              let action = binding["action"] as? String else { return }
        let params = (binding["params"] as? [String: Any]) ?? [:]
        switch action {
        case "setState":
            if let path = params["statePath"] as? String {
                let val = resolveValue(params["value"], scope: scope) ?? NSNull()
                setStateValue(val, at: path, userInitiated: true)
            }
        case "pushState":
            if let path = params["statePath"] as? String {
                var arr = (stateValue(at: path) as? [Any]) ?? []
                if let val = resolveValue(params["value"], scope: scope) {
                    arr.append(val)
                    setStateValue(arr, at: path, userInitiated: true)
                }
                if let clearPath = params["clearStatePath"] as? String {
                    setStateValue("", at: clearPath, userInitiated: true)
                }
            }
        case "removeState":
            if let path = params["statePath"] as? String,
               let idxNum = resolvedNumber(params["index"], scope: scope),
               var arr = stateValue(at: path) as? [Any] {
                let idx = Int(idxNum)
                if idx >= 0, idx < arr.count {
                    arr.remove(at: idx)
                    setStateValue(arr, at: path, userInitiated: true)
                }
            }
        case "pa.open":
            if let urlStr = resolvedString(params["url"], scope: scope),
               let url = URL(string: urlStr),
               url.scheme == "http" || url.scheme == "https" {
                openURL(url)
            }
        default:
            break
        }
    }

    // MARK: - Dynamic Expression, State & Visibility Engine

    private func referencesItemScope(_ raw: Any?) -> Bool {
        guard let raw else { return false }
        if let arr = raw as? [Any] {
            return arr.contains { referencesItemScope($0) }
        }
        if let dict = raw as? [String: Any] {
            if dict["$item"] != nil || dict["$index"] != nil { return true }
            return dict.values.contains { referencesItemScope($0) }
        }
        return false
    }

    private func isVisible(_ raw: Any?, scope: JsonRenderRepeatScope?) -> Bool {
        guard let raw else { return true }
        if let b = raw as? Bool { return b }
        if let arr = raw as? [Any] {
            return arr.allSatisfy { isVisible($0, scope: scope) }
        }
        if let dict = raw as? [String: Any] {
            if let andList = (dict["$and"] as? [Any]) ?? (dict["and"] as? [Any]) {
                let res = andList.allSatisfy { isVisible($0, scope: scope) }
                return (dict["not"] as? Bool == true) ? !res : res
            }
            if let orList = (dict["$or"] as? [Any]) ?? (dict["or"] as? [Any]) {
                let res = orList.contains { isVisible($0, scope: scope) }
                return (dict["not"] as? Bool == true) ? !res : res
            }

            // Subject: `$state` / `path` / `$item` / `$index`
            let hasSubject = dict["$state"] != nil || dict["path"] != nil || dict["$item"] != nil || dict["$index"] != nil
            if hasSubject {
                let current: Any?
                if let statePath = (dict["$state"] as? String) ?? (dict["path"] as? String) {
                    current = stateValue(at: statePath)
                } else if let itemField = dict["$item"] as? String {
                    current = scope.flatMap { readItemField($0.item, field: itemField) }
                } else if dict["$index"] != nil {
                    current = scope?.index
                } else {
                    current = nil
                }

                let invert = (dict["not"] as? Bool) == true
                let baseResult: Bool
                if let eq = dict["eq"] {
                    baseResult = valuesEqual(current, resolveValue(eq, scope: scope))
                } else if let neq = dict["neq"] {
                    baseResult = !valuesEqual(current, resolveValue(neq, scope: scope))
                } else if let gt = dict["gt"] {
                    baseResult = compareNumbers(current, resolveValue(gt, scope: scope)) { $0 > $1 }
                } else if let gte = dict["gte"] {
                    baseResult = compareNumbers(current, resolveValue(gte, scope: scope)) { $0 >= $1 }
                } else if let lt = dict["lt"] {
                    baseResult = compareNumbers(current, resolveValue(lt, scope: scope)) { $0 < $1 }
                } else if let lte = dict["lte"] {
                    baseResult = compareNumbers(current, resolveValue(lte, scope: scope)) { $0 <= $1 }
                } else if let inList = dict["in"] as? [Any] {
                    baseResult = inList.contains { valuesEqual(current, resolveValue($0, scope: scope)) }
                } else {
                    baseResult = isTruthy(current)
                }
                return invert ? !baseResult : baseResult
            }

            if let eqArr = dict["eq"] as? [Any], eqArr.count == 2 {
                return valuesEqual(resolveValue(eqArr[0], scope: scope), resolveValue(eqArr[1], scope: scope))
            }
            if let neqArr = dict["neq"] as? [Any], neqArr.count == 2 {
                return !valuesEqual(resolveValue(neqArr[0], scope: scope), resolveValue(neqArr[1], scope: scope))
            }
            if let notCond = dict["not"] {
                return !isVisible(notCond, scope: scope)
            }
        }
        return true
    }

    private func resolveValue(_ raw: Any?, scope: JsonRenderRepeatScope?) -> Any? {
        guard let raw else { return nil }
        if let dict = raw as? [String: Any] {
            if let path = (dict["$state"] as? String) ?? (dict["$bindState"] as? String) {
                return stateValue(at: path)
            }
            if let field = (dict["$item"] as? String) ?? (dict["$bindItem"] as? String) {
                return scope.flatMap { readItemField($0.item, field: field) }
            }
            if dict["$index"] != nil {
                return scope?.index
            }
            if let cond = dict["$cond"] {
                let branch = isVisible(cond, scope: scope) ? dict["$then"] : dict["$else"]
                return resolveValue(branch, scope: scope)
            }
            if let tpl = dict["$template"] as? String {
                return interpolateTemplate(tpl, scope: scope)
            }
        }
        return raw
    }

    private func interpolateTemplate(_ template: String, scope: JsonRenderRepeatScope?) -> String {
        guard template.contains("${"),
              let regex = try? NSRegularExpression(pattern: #"\$\{([^}]+)\}"#) else {
            return template
        }
        let ns = template as NSString
        let matches = regex.matches(in: template, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return template }
        var out = ""
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            }
            let expr = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let resolved: Any?
            if expr.hasPrefix("/") {
                resolved = stateValue(at: expr)
            } else if let scope, let fromItem = readItemField(scope.item, field: expr) {
                resolved = fromItem
            } else {
                resolved = stateValue(at: "/\(expr)")
            }
            if let resolved, !(resolved is NSNull) {
                out += (resolved as? String) ?? String(describing: resolved)
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            out += ns.substring(from: cursor)
        }
        return out
    }

    private func readItemField(_ item: Any, field: String) -> Any? {
        let trimmed = field.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "/" { return item }
        let parts = trimmed.split(whereSeparator: { $0 == "/" || $0 == "." }).map(String.init)
        var cur: Any? = item
        for p in parts {
            if let d = cur as? [String: Any] {
                cur = d[p]
            } else if let a = cur as? [Any], let idx = Int(p), idx >= 0, idx < a.count {
                cur = a[idx]
            } else {
                return nil
            }
        }
        return cur
    }

    private func bindStatePath(_ raw: Any?) -> String? {
        guard let dict = raw as? [String: Any] else { return nil }
        return (dict["$bindState"] as? String) ?? (dict["$state"] as? String)
    }

    private func resolvedString(_ raw: Any?, scope: JsonRenderRepeatScope?) -> String? {
        guard let val = resolveValue(raw, scope: scope), !(val is NSNull) else { return nil }
        if let s = val as? String { return s }
        if let n = val as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                return n.boolValue ? "true" : "false"
            }
            return n.stringValue
        }
        return nil
    }

    private func resolvedBool(_ raw: Any?, scope: JsonRenderRepeatScope?) -> Bool? {
        guard let val = resolveValue(raw, scope: scope) else { return nil }
        if let b = val as? Bool { return b }
        if let n = val as? NSNumber { return n.boolValue }
        if let s = val as? String {
            let lower = s.lowercased()
            if lower == "true" { return true }
            if lower == "false" { return false }
        }
        return nil
    }

    private func resolvedNumber(_ raw: Any?, scope: JsonRenderRepeatScope?) -> Double? {
        guard let val = resolveValue(raw, scope: scope) else { return nil }
        if let n = val as? NSNumber { return n.doubleValue }
        if let s = val as? String { return Double(s) }
        return nil
    }

    private func stateValue(at pointer: String) -> Any? {
        let comps = JsonRenderSpecDocument.pointerSegments(pointer)
        var cur: Any? = stateStore
        for c in comps {
            if let d = cur as? [String: Any] {
                cur = d[c]
            } else if let a = cur as? [Any], let idx = Int(c), idx >= 0, idx < a.count {
                cur = a[idx]
            } else {
                return nil
            }
        }
        return cur
    }

    private func setStateValue(_ value: Any, at pointer: String, userInitiated: Bool) {
        let comps = JsonRenderSpecDocument.pointerSegments(pointer)
        guard let topKey = comps.first else { return }
        if userInitiated {
            userMutatedTopKeys.insert(topKey)
        }
        let updated = JsonRenderSpecDocument.applyPatchValue(stateStore, segments: comps, value: value, isRemove: false)
        if let dict = updated as? [String: Any] {
            stateStore = dict
        }
    }

    private func valuesEqual(_ a: Any?, _ b: Any?) -> Bool {
        if a == nil && b == nil { return true }
        guard let a, let b else { return false }
        if a is NSNull && b is NSNull { return true }
        if let ba = a as? Bool, let bb = b as? Bool { return ba == bb }
        if let na = toDouble(a), let nb = toDouble(b) { return na == nb }
        return String(describing: a) == String(describing: b)
    }

    private func compareNumbers(_ a: Any?, _ b: Any?, op: (Double, Double) -> Bool) -> Bool {
        guard let na = toDouble(a), let nb = toDouble(b) else { return false }
        return op(na, nb)
    }

    private func toDouble(_ v: Any?) -> Double? {
        guard let v else { return nil }
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    private func isTruthy(_ v: Any?) -> Bool {
        guard let v, !(v is NSNull) else { return false }
        if let b = v as? Bool { return b }
        if let s = v as? String { return !s.isEmpty }
        if let n = v as? NSNumber { return n.doubleValue != 0 }
        if let a = v as? [Any] { return !a.isEmpty }
        return true
    }

    private func parseSpacing(_ raw: Any?) -> CGFloat {
        if let s = raw as? String {
            switch s.lowercased() {
            case "none", "0": return 0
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
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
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


private struct RenderPhoto: View {
    let url: URL
    let title: String
    @State private var image: UIImage?
    @Environment(\.codegPalette) private var palette

    var body: some View {
        Group {
            if let image {
                PreviewablePhoto(image: image, title: title) {
                    Image(uiImage: image).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            } else {
                Label(title, systemImage: "photo").font(CodegTheme.caption)
                    .foregroundStyle(palette.textSecondary).padding(10)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .task(id: url) {
            image = nil
            if let (data, _) = try? await URLSession.shared.data(from: url), !Task.isCancelled {
                image = UIImage(data: data)
            }
        }
    }
}
