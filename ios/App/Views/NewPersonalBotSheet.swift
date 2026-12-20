import PhotosUI
import SwiftUI
import UIKit

// MARK: - Bot Avatar Color & Shape Catalog (Exact Web `bot-shapes.ts` / `bot-face-picker.tsx` parity)

enum PABotAvatarCatalog {
    struct ColorChoice: Identifiable {
        let id: String
        let label: String
        let swatch: Color
    }

    struct ShapeChoice: Identifiable {
        let id: String
        let label: String
        let symbol: String
    }

    static let colors: [ColorChoice] = [
        .init(id: "black", label: "黑", swatch: Color(red: 0.22, green: 0.22, blue: 0.24)),
        .init(id: "brown", label: "棕", swatch: Color(red: 0.72, green: 0.42, blue: 0.14)),
        .init(id: "red", label: "红", swatch: Color(red: 0.94, green: 0.34, blue: 0.34)),
        .init(id: "orange", label: "橙", swatch: Color(red: 0.98, green: 0.52, blue: 0.18)),
        .init(id: "yellow", label: "黄", swatch: Color(red: 0.96, green: 0.80, blue: 0.16)),
        .init(id: "green", label: "绿", swatch: Color(red: 0.22, green: 0.78, blue: 0.44)),
        .init(id: "teal", label: "青", swatch: Color(red: 0.14, green: 0.72, blue: 0.66)),
        .init(id: "blue", label: "蓝", swatch: Color(red: 0.28, green: 0.56, blue: 0.98)),
        .init(id: "purple", label: "紫", swatch: Color(red: 0.60, green: 0.42, blue: 0.96)),
        .init(id: "magenta", label: "品红", swatch: Color(red: 0.88, green: 0.36, blue: 0.92)),
        .init(id: "gray", label: "灰", swatch: Color(red: 0.52, green: 0.58, blue: 0.68)),
    ]

    static let shapes: [ShapeChoice] = [
        .init(id: "ring", label: "星环", symbol: "circle.circle"),
        .init(id: "terminal", label: "终端", symbol: "terminal"),
        .init(id: "braces", label: "花括号", symbol: "curlybraces"),
        .init(id: "shield", label: "盾牌", symbol: "shield"),
        .init(id: "chip", label: "芯片", symbol: "cpu"),
        .init(id: "bug", label: "调试", symbol: "ladybug"),
        .init(id: "cursor", label: "指针", symbol: "cursorarrow"),
        .init(id: "gear", label: "齿轮", symbol: "gearshape"),
        .init(id: "file", label: "代码", symbol: "doc.text"),
        .init(id: "magnifier", label: "检索", symbol: "magnifyingglass"),
        .init(id: "package", label: "模块", symbol: "shippingbox"),
        .init(id: "rocket", label: "火箭", symbol: "airplane"),
        .init(id: "mug", label: "咖啡", symbol: "cup.and.saucer"),
    ]

    static let emojis: [String] = [
        "🤖", "🧠", "🦉", "🦊", "🐙", "🐝", "🦄", "🐳",
        "🧑‍💻", "👩‍🔬", "🕵️", "🧙", "🥷", "🧑‍🏫", "🧑‍🎨", "🧑‍🔧",
        "🔍", "🛠️", "🧪", "📝", "📚", "🗂️", "📊",
    ]

    static func color(for name: String?) -> Color {
        let lower = (name ?? "").lowercased()
        if let matched = colors.first(where: { $0.id == lower }) {
            return matched.swatch
        }
        switch lower {
        case "amber", "gold": return Color(red: 0.96, green: 0.65, blue: 0.24)
        case "emerald", "mint": return Color(red: 0.26, green: 0.78, blue: 0.56)
        case "sky", "cyan": return Color(red: 0.30, green: 0.62, blue: 0.98)
        case "violet", "indigo": return Color(red: 0.64, green: 0.48, blue: 0.96)
        case "rose", "pink": return Color(red: 0.94, green: 0.42, blue: 0.52)
        default: return Color(white: 0.88)
        }
    }

    static func symbol(for shape: String?) -> String? {
        guard let shape, !shape.isEmpty, shape != "ring" else { return nil }
        return shapes.first(where: { $0.id == shape })?.symbol
    }

    static func defaultAvatar(for uid: String) -> PABotAvatar {
        let nonRing = shapes.filter { $0.id != "ring" }
        var hash: UInt64 = 0xcbf29ce484222325
        for b in uid.utf8 {
            hash ^= UInt64(b)
            hash = hash &* 0x100000001b3
        }
        let shape = nonRing[Int(hash % UInt64(nonRing.count))].id
        let color = colors[Int((hash >> 8) % UInt64(colors.count))].id
        return PABotAvatar(kind: "face", color: color, shape: shape)
    }
}

// MARK: - Full-Parity New Personal Bot Sheet (Web `NewBotDialog` + `BotFacePicker` + `useAgentConfig`)

struct NewPersonalBotSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    var onCreated: (Int?) -> Void

    enum FaceTab: String, CaseIterable {
        case bot = "造型"
        case text = "文字/表情"
        case upload = "上传图片"
    }

    @State private var uid = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    @State private var name = ""
    @State private var persona = ""
    @State private var avatar: PABotAvatar?
    @State private var showFacePicker = false
    @State private var faceTab: FaceTab = .bot
    @State private var customEmojiInput = ""
    @State private var avatarPhotoItem: PhotosPickerItem?

    @State private var useSameAsBrain = true
    @State private var customAgentType = ""
    @State private var optionsSnapshot: AgentOptionsSnapshot?
    @State private var loadingOptions = false
    @State private var optionsError: String?
    @State private var pickedModeId: String?
    @State private var pickedConfigValues: [String: String] = [:]

    @State private var creating = false
    @State private var error: String?

    private var enabledAgents: [AcpAgentInfo] {
        model.agents.filter(\.enabled).sorted { $0.sortOrder < $1.sortOrder }
    }

    private var defaultAvatar: PABotAvatar {
        PABotAvatarCatalog.defaultAvatar(for: uid)
    }

    private var shownAvatar: PABotAvatar {
        avatar ?? defaultAvatar
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    heroHeader
                    if showFacePicker {
                        facePickerCard
                    }
                    formFields
                    if let error {
                        Text(error)
                            .font(CodegTheme.caption)
                            .foregroundStyle(palette.destructive)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    createButton
                }
                .padding(16)
            }
            .background(palette.sheetBackground.ignoresSafeArea())
            .navigationTitle("新建个人助手")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onChange(of: avatarPhotoItem) { _, item in
                guard let item else { return }
                Task { await loadAvatarPhoto(item) }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    // MARK: Hero Header & Name Input

    private var heroHeader: some View {
        VStack(spacing: 12) {
            Button {
                withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.86)) {
                    showFacePicker.toggle()
                }
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    PersonalAgentAvatarView(
                        avatar: shownAvatar,
                        name: name.isEmpty ? "新助手" : name,
                        isPrimary: false,
                        size: 74
                    )
                    Image(systemName: showFacePicker ? "chevron.up" : "pencil")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(palette.text)
                        .frame(width: 24, height: 24)
                        .background(palette.elevated, in: Circle())
                        .overlay(Circle().stroke(palette.borderStrong, lineWidth: 0.8))
                        .offset(x: 4, y: 4)
                }
            }
            .buttonStyle(CodegButtonStyle())

            Text(showFacePicker ? "点击收起头像设置" : "点击头像自定义造型、颜色、表情或照片")
                .font(CodegTheme.micro)
                .foregroundStyle(palette.textTertiary)

            TextField("给助手起个名字（最多 40 字）", text: $name)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(palette.text)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
                .frame(height: 46)
                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(palette.borderStrong, lineWidth: 0.7))
                .onChange(of: name) { _, next in
                    if next.count > 40 { name = String(next.prefix(40)) }
                }
        }
        .padding(.top, 4)
    }

    // MARK: Face Picker Card (Web `BotFacePicker` 3-tab parity)

    private var facePickerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ForEach(FaceTab.allCases, id: \.self) { tab in
                    let active = faceTab == tab
                    Button {
                        faceTab = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(CodegTheme.caption.weight(active ? .semibold : .medium))
                            .foregroundStyle(active ? palette.text : palette.textSecondary)
                            .padding(.horizontal, 11)
                            .frame(height: 30)
                            .background(active ? palette.surface : Color.clear, in: Capsule())
                    }
                    .buttonStyle(CodegButtonStyle())
                }
                Spacer()
                if avatar != nil {
                    Button("恢复默认") {
                        avatar = nil
                    }
                    .font(CodegTheme.micro.weight(.medium))
                    .foregroundStyle(palette.textTertiary)
                }
            }

            Divider().overlay(palette.border)

            switch faceTab {
            case .bot:
                botShapeAndColorPicker
            case .text:
                textAndEmojiPicker
            case .upload:
                uploadImagePicker
            }
        }
        .padding(14)
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.6))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private var botShapeAndColorPicker: some View {
        let curColor = shownAvatar.color ?? defaultAvatar.color ?? "blue"
        let curShape = shownAvatar.shape ?? defaultAvatar.shape ?? "terminal"
        return VStack(alignment: .leading, spacing: 12) {
            colorPaletteRow(selected: curColor) { pickedColor in
                avatar = PABotAvatar(kind: "face", color: pickedColor, shape: curShape)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                ForEach(PABotAvatarCatalog.shapes) { shape in
                    let picked = shownAvatar.kind == "face" && curShape == shape.id
                    Button {
                        avatar = PABotAvatar(kind: "face", color: curColor, shape: shape.id)
                    } label: {
                        VStack(spacing: 4) {
                            PersonalAgentAvatarView(
                                avatar: PABotAvatar(kind: "face", color: curColor, shape: shape.id),
                                name: name,
                                isPrimary: false,
                                size: 34
                            )
                            Text(shape.label)
                                .font(.system(size: 10, weight: picked ? .semibold : .regular))
                                .foregroundStyle(picked ? palette.accent : palette.textSecondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(picked ? palette.accentSoft : palette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(picked ? palette.accent : Color.clear, lineWidth: 1))
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            }
        }
    }

    private var textAndEmojiPicker: some View {
        let curColor = shownAvatar.color ?? defaultAvatar.color ?? "blue"
        return VStack(alignment: .leading, spacing: 12) {
            colorPaletteRow(selected: curColor) { pickedColor in
                if shownAvatar.kind == "emoji", let em = shownAvatar.emoji, !em.isEmpty {
                    avatar = PABotAvatar(kind: "emoji", color: pickedColor, emoji: em)
                } else {
                    avatar = PABotAvatar(kind: "monogram", color: pickedColor)
                }
            }

            HStack(spacing: 8) {
                let isMono = shownAvatar.kind == "monogram"
                Button {
                    avatar = PABotAvatar(kind: "monogram", color: curColor)
                } label: {
                    HStack(spacing: 6) {
                        Text(String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)).isEmpty ? "助" : String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)))
                            .font(.system(size: 13, weight: .bold))
                        Text("使用名称首字")
                            .font(CodegTheme.caption.weight(.medium))
                    }
                    .foregroundStyle(isMono ? palette.accentForeground : palette.text)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(isMono ? palette.accent : palette.surface, in: Capsule())
                }
                .buttonStyle(CodegButtonStyle())

                TextField("或输入任意 Emoji", text: $customEmojiInput)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.text)
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .onChange(of: customEmojiInput) { _, val in
                        let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let first = trimmed.first {
                            avatar = PABotAvatar(kind: "emoji", color: curColor, emoji: String(first))
                        }
                    }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 8), spacing: 6) {
                ForEach(PABotAvatarCatalog.emojis, id: \.self) { em in
                    let picked = shownAvatar.kind == "emoji" && shownAvatar.emoji == em
                    Button {
                        avatar = PABotAvatar(kind: "emoji", color: curColor, emoji: em)
                    } label: {
                        Text(em)
                            .font(.system(size: 20))
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(picked ? palette.accentSoft : palette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(picked ? palette.accent : Color.clear, lineWidth: 1))
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            }
        }
    }

    private var uploadImagePicker: some View {
        VStack(spacing: 10) {
            PhotosPicker(selection: $avatarPhotoItem, matching: .images) {
                HStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 15, weight: .semibold))
                    Text(shownAvatar.kind == "image" ? "重新从相册选择照片" : "从相册选择照片作为头像")
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(palette.accent)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            Text("图片会自动居中裁剪为正方形并压缩后上传。")
                .font(CodegTheme.micro)
                .foregroundStyle(palette.textTertiary)
        }
    }

    private func colorPaletteRow(selected: String, onPick: @escaping (String) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(PABotAvatarCatalog.colors) { item in
                    let active = selected == item.id
                    Button {
                        onPick(item.id)
                    } label: {
                        Circle()
                            .fill(item.swatch)
                            .frame(width: 24, height: 24)
                            .overlay(
                                Circle()
                                    .stroke(Color.white, lineWidth: active ? 2 : 0)
                                    .padding(2)
                            )
                            .overlay(
                                Circle()
                                    .stroke(active ? palette.accent : palette.border, lineWidth: active ? 1.8 : 0.6)
                            )
                    }
                    .buttonStyle(CodegButtonStyle())
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: Form Fields (Persona + Work Execution Engine & Full Agent Options)

    private var formFields: some View {
        VStack(alignment: .leading, spacing: 16) {
            fieldSection("职责 / 人设描述（可选）") {
                VStack(alignment: .leading, spacing: 6) {
                    TextEditor(text: $persona)
                        .font(.system(size: 14))
                        .foregroundStyle(palette.text)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 84)
                        .padding(10)
                        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))
                        .onChange(of: persona) { _, next in
                            if next.count > 1000 { persona = String(next.prefix(1000)) }
                        }
                    HStack {
                        Text("可留空：助手会先自我介绍，并在后续协作中沉淀人设。")
                            .font(CodegTheme.micro)
                            .foregroundStyle(palette.textTertiary)
                        Spacer()
                        Text("\(persona.count)/1000")
                            .font(CodegTheme.micro.monospacedDigit())
                            .foregroundStyle(palette.textTertiary)
                    }
                }
            }

            fieldSection("工作执行引擎") {
                engineSelector
            }
        }
    }

    private var engineSelector: some View {
        VStack(spacing: 10) {
            engineOption(
                title: "与主助手相同（推荐）",
                subtitle: "自动复制主助手当前的大脑引擎与全部参数选项",
                selected: useSameAsBrain
            ) {
                useSameAsBrain = true
            }

            engineOption(
                title: "自定义智能体与参数",
                subtitle: "独立指定底层智能体、模式、模型、思考强度及各项开关",
                selected: !useSameAsBrain
            ) {
                useSameAsBrain = false
                if customAgentType.isEmpty, let first = enabledAgents.first {
                    selectCustomAgent(first.agentType)
                }
            }

            if !useSameAsBrain {
                VStack(alignment: .leading, spacing: 12) {
                    if !enabledAgents.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(enabledAgents) { agent in
                                    agentChip(agent)
                                }
                            }
                        }
                    }

                    if loadingOptions && optionsSnapshot == nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.mini).tint(palette.accent)
                            Text("正在读取智能体可调参数…")
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else if let optionsError {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(palette.warning)
                            Text(optionsError)
                                .font(CodegTheme.caption)
                                .foregroundStyle(palette.textSecondary)
                            Spacer()
                            Button("重试") {
                                Task { await probeAgentOptions(agentType: customAgentType, configValues: pickedConfigValues) }
                            }
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.accent)
                        }
                        .padding(12)
                        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else if let snap = optionsSnapshot {
                        agentOptionsList(snap)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    @ViewBuilder
    private func agentOptionsList(_ snap: AgentOptionsSnapshot) -> some View {
        let hasModes = (snap.modes?.availableModes.isEmpty == false)
        let hasConfigs = !snap.configOptions.isEmpty
        if hasModes || hasConfigs {
            VStack(spacing: 0) {
                if let modes = snap.modes, !modes.availableModes.isEmpty {
                    let currentId = pickedModeId ?? modes.currentModeId
                    let currentLabel = modes.availableModes.first(where: { $0.id == currentId })?.name ?? currentId
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("运行模式")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(palette.text)
                            if let desc = modes.availableModes.first(where: { $0.id == currentId })?.description, !desc.isEmpty {
                                Text(desc)
                                    .font(CodegTheme.micro)
                                    .foregroundStyle(palette.textTertiary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 8)
                        Menu {
                            ForEach(modes.availableModes) { mode in
                                Button {
                                    pickedModeId = mode.id
                                } label: {
                                    HStack {
                                        Text(mode.name)
                                        if mode.id == currentId {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(currentLabel)
                                    .font(CodegTheme.caption.weight(.semibold))
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(palette.accentSoft, in: Capsule())
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)

                    if hasConfigs {
                        Divider().overlay(palette.border.opacity(0.6))
                    }
                }

                ForEach(Array(snap.configOptions.enumerated()), id: \.element.id) { idx, opt in
                    configOptionRow(opt)
                    if idx < snap.configOptions.count - 1 {
                        Divider().overlay(palette.border.opacity(0.6))
                    }
                }
            }
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(palette.border, lineWidth: 0.6))
            .overlay(alignment: .topTrailing) {
                if loadingOptions {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(palette.accent)
                        .padding(8)
                }
            }
        }
    }

    @ViewBuilder
    private func configOptionRow(_ opt: SessionConfigOptionInfo) -> some View {
        switch opt.kind {
        case .select(let sel):
            let all = sel.allOptions
            let curVal = pickedConfigValues[opt.id] ?? sel.currentValue
            let curName = all.first(where: { $0.value == curVal })?.name ?? (curVal.isEmpty ? "默认" : curVal)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(opt.name)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.text)
                    if let desc = opt.description, !desc.isEmpty {
                        Text(desc)
                            .font(CodegTheme.micro)
                            .foregroundStyle(palette.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if all.isEmpty {
                    Text(curName)
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textTertiary)
                } else {
                    Menu {
                        ForEach(all) { choice in
                            Button {
                                pickedConfigValues[opt.id] = choice.value
                                if opt.isModelOption {
                                    Task { await probeAgentOptions(agentType: customAgentType, configValues: pickedConfigValues) }
                                }
                            } label: {
                                HStack {
                                    Text(choice.name)
                                    if choice.value == curVal {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(curName)
                                .font(CodegTheme.caption.weight(.semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(palette.accentSoft, in: Capsule())
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

        case .boolean(let b):
            let isOn = Binding<Bool>(
                get: {
                    if let raw = pickedConfigValues[opt.id] { return raw == "true" }
                    return b.currentValue
                },
                set: { next in
                    pickedConfigValues[opt.id] = next ? "true" : "false"
                }
            )
            Toggle(isOn: isOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(opt.name)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.text)
                    if let desc = opt.description, !desc.isEmpty {
                        Text(desc)
                            .font(CodegTheme.micro)
                            .foregroundStyle(palette.textTertiary)
                            .lineLimit(1)
                    }
                }
            }
            .tint(palette.accent)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
    }

    private func agentChip(_ agent: AcpAgentInfo) -> some View {
        let picked = customAgentType == agent.agentType
        return Button {
            selectCustomAgent(agent.agentType)
        } label: {
            Text(model.agentDisplayName(agent.agentType))
                .font(CodegTheme.caption.weight(picked ? .semibold : .medium))
                .foregroundStyle(picked ? palette.accentForeground : palette.text)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(picked ? palette.accent : palette.elevated, in: Capsule())
                .overlay(Capsule().stroke(picked ? Color.clear : palette.border, lineWidth: 0.5))
        }
        .buttonStyle(CodegButtonStyle())
    }

    private var createButton: some View {
        let isEmptyName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Button {
            Task { await createNow() }
        } label: {
            HStack(spacing: 8) {
                if creating {
                    ProgressView().controlSize(.small).tint(palette.accentForeground)
                }
                Text(creating ? "正在创建…" : "创建并进入对话")
                    .font(.system(size: 15.5, weight: .semibold))
            }
            .foregroundStyle(palette.accentForeground)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(palette.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(CodegButtonStyle())
        .disabled(creating || isEmptyName)
        .opacity(isEmptyName ? 0.5 : 1)
    }

    private func fieldSection<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(CodegTheme.caption.weight(.semibold))
                .foregroundStyle(palette.textSecondary)
            content()
        }
    }

    private func engineOption(title: String, subtitle: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17))
                    .foregroundStyle(selected ? palette.accent : palette.textTertiary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.text)
                    Text(subtitle)
                        .font(CodegTheme.micro)
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
            }
            .padding(12)
            .background(selected ? palette.accentSoft : palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(selected ? palette.accent.opacity(0.45) : palette.border, lineWidth: 0.6))
        }
        .buttonStyle(CodegButtonStyle())
    }

    // MARK: Actions

    private func selectCustomAgent(_ nextType: String) {
        guard customAgentType != nextType || optionsSnapshot == nil else { return }
        customAgentType = nextType
        optionsSnapshot = nil
        optionsError = nil
        pickedModeId = nil
        pickedConfigValues = [:]
        Task { await probeAgentOptions(agentType: nextType, configValues: nil) }
    }

    private func probeAgentOptions(agentType: String, configValues: [String: String]?) async {
        guard let client = model.apiClient, !agentType.isEmpty else { return }
        loadingOptions = true
        optionsError = nil
        defer { loadingOptions = false }
        do {
            let snap = try await client.describeAgentOptions(agentType: agentType, workingDir: nil, configValues: configValues)
            guard customAgentType == agentType else { return }
            optionsSnapshot = snap
            if pickedModeId == nil, let m = snap.modes?.currentModeId, !m.isEmpty {
                pickedModeId = m
            }
            for opt in snap.configOptions {
                switch opt.kind {
                case .select(let sel):
                    let cur = pickedConfigValues[opt.id]
                    let valid = cur.map { v in sel.allOptions.contains(where: { $0.value == v }) } ?? false
                    if !valid {
                        if !sel.currentValue.isEmpty {
                            pickedConfigValues[opt.id] = sel.currentValue
                        } else if let first = sel.allOptions.first?.value {
                            pickedConfigValues[opt.id] = first
                        }
                    }
                case .boolean(let b):
                    if pickedConfigValues[opt.id] == nil {
                        pickedConfigValues[opt.id] = b.currentValue ? "true" : "false"
                    }
                }
            }
        } catch {
            if customAgentType == agentType {
                optionsError = error.localizedDescription
            }
        }
    }

    private func loadAvatarPhoto(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let uiImage = UIImage(data: data) else { return }
        let normalized = uiImage.normalizedOrientation()
        let side = min(normalized.size.width, normalized.size.height)
        let origin = CGPoint(x: (normalized.size.width - side) / 2, y: (normalized.size.height - side) / 2)
        let targetSize = CGSize(width: 256, height: 256)
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let cropped = renderer.image { _ in
            let scale = 256.0 / max(1, side)
            normalized.draw(in: CGRect(
                x: -origin.x * scale,
                y: -origin.y * scale,
                width: normalized.size.width * scale,
                height: normalized.size.height * scale
            ))
        }
        if let jpeg = cropped.jpegData(compressionQuality: 0.84) {
            let dataUrl = "data:image/jpeg;base64,\(jpeg.base64EncodedString())"
            avatar = PABotAvatar(kind: "image", dataUrl: dataUrl)
        }
    }

    private func createNow() async {
        guard let client = model.apiClient else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        creating = true
        error = nil
        defer { creating = false }

        var modeId: String? = nil
        var modeLabel: String? = nil
        var finalValues: [String: String] = [:]
        var optionSnapshots: [[String: Any]] = []

        if !useSameAsBrain {
            if let snap = optionsSnapshot {
                if let modes = snap.modes, !modes.availableModes.isEmpty {
                    let chosen = pickedModeId ?? modes.currentModeId
                    modeId = chosen
                    modeLabel = modes.availableModes.first(where: { $0.id == chosen })?.name ?? chosen
                }
                for opt in snap.configOptions {
                    switch opt.kind {
                    case .select(let sel):
                        guard !sel.allOptions.isEmpty else { continue }
                        let val = pickedConfigValues[opt.id] ?? sel.currentValue
                        guard !val.isEmpty else { continue }
                        let valLabel = sel.allOptions.first(where: { $0.value == val })?.name ?? val
                        finalValues[opt.id] = val
                        optionSnapshots.append([
                            "id": opt.id,
                            "kind": "select",
                            "name": opt.name,
                            "value_label": valLabel,
                        ])
                    case .boolean(let b):
                        let val = pickedConfigValues[opt.id] ?? (b.currentValue ? "true" : "false")
                        finalValues[opt.id] = val
                        optionSnapshots.append([
                            "id": opt.id,
                            "kind": "boolean",
                            "name": opt.name,
                            "value_label": val == "true" ? "开启" : "关闭",
                        ])
                    }
                }
            }
        }

        do {
            let made = try await client.createPersonalAgentBot(
                name: trimmedName,
                uid: uid,
                avatar: avatar,
                persona: persona,
                workAgentType: useSameAsBrain ? nil : (customAgentType.isEmpty ? nil : customAgentType),
                workAgentLabel: useSameAsBrain ? nil : model.agentDisplayName(customAgentType),
                workModeId: modeId,
                workModeLabel: modeLabel,
                workConfigValues: finalValues,
                workOptionSnapshots: optionSnapshots
            )
            await model.refreshPersonalBots()
            dismiss()
            onCreated(made.bot?.id)
        } catch let api as CodegAPIError {
            error = api.message
        } catch {
            self.error = error.localizedDescription
        }
    }
}
