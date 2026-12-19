import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ComposerBar: View {
    @ObservedObject var session: ChatSession
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var onOpenFolderPicker: () -> Void
    var onOpenModelConfig: () -> Void

    @FocusState private var isInputFocused: Bool
    @State private var text = ""
    @State private var attachments: [PromptAttachment] = []
    @State private var showAttachSheet = false
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var speechBase = ""
    @State private var applySpeech = false
    @State private var uploadCount = 0
    @State private var loadingPhotos = false
    @State private var pulse = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            parameterStrip

            if model.isRecording {
                HStack(spacing: 8) {
                    Circle()
                        .fill(palette.destructive)
                        .frame(width: 8, height: 8)
                        .opacity(reduceMotion || !pulse ? 1 : 0.35)
                    Text("正在听写… 点击麦克风停止")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.destructive)
                }
                .padding(.horizontal, 4)
                .onAppear { pulse = true }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: pulse)
            }

            if let error = model.speechError, !error.isEmpty {
                Button(error) { model.clearSpeechError() }
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.destructive)
                    .padding(.horizontal, 4)
            }

            if uploadCount > 0 {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(palette.accent)
                    Text("正在上传附件…")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                .padding(.horizontal, 4)
            }

            // Floating Island Input Card
            VStack(alignment: .leading, spacing: 8) {
                if !attachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(attachments) { item in
                                attachmentCard(item)
                            }
                        }
                        .padding(.top, 2)
                    }
                }

                TextField(fieldPrompt, text: $text, axis: .vertical)
                    .focused($isInputFocused)
                    .lineLimit(1...6)
                    .textFieldStyle(.plain)
                    .submitLabel(.return)
                    .font(CodegTheme.body)
                    .foregroundStyle(palette.text)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)

                HStack(spacing: 8) {
                    Button {
                        showAttachSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.text)
                            .frame(width: 36, height: 36)
                            .background(palette.elevated, in: Circle())
                    }
                    .buttonStyle(CodegButtonStyle())
                    .accessibilityLabel("添加文件到对话框")

                    if UIPasteboard.general.hasImages {
                        Button {
                            pasteClipboardImage()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.on.clipboard")
                                    .font(.system(size: 11))
                                Text("粘贴截图")
                                    .font(CodegTheme.micro)
                            }
                            .foregroundStyle(palette.textSecondary)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .overlay(
                                Capsule().stroke(palette.borderStrong, style: StrokeStyle(lineWidth: 0.7, dash: [3, 2]))
                            )
                        }
                        .buttonStyle(CodegButtonStyle())
                    }

                    Spacer()

                    trailingButtons
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: CodegTheme.radiusInput, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CodegTheme.radiusInput, style: .continuous)
                    .stroke(palette.borderStrong, lineWidth: 0.6)
            )
        }
        .sheet(isPresented: $showAttachSheet) {
            AttachmentPickerSheet(
                workspacePath: session.folderPath ?? model.draftFolder?.path,
                workspaceName: activeFolderLabel,
                onPickPhotos: { showPhotoPicker = true },
                onPickFiles: { showFileImporter = true },
                onPasteClipboard: { pasteClipboardImage() },
                onAttachWorkspaceFiles: { items in
                    attachments.append(contentsOf: items)
                },
                onImportInboxItem: { item in
                    Task {
                        uploadCount += 1
                        defer { uploadCount -= 1 }
                        if let att = await model.importInboxItem(item) {
                            attachments.append(att)
                        }
                    }
                }
            )
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, maxSelectionCount: 6, matching: .images)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            importFiles(result)
        }
        .onChange(of: photoItems.count) { _, count in
            guard count > 0, !loadingPhotos else { return }
            loadingPhotos = true
            let batch = photoItems
            Task {
                await loadPhotos(batch)
                photoItems = []
                loadingPhotos = false
            }
        }
        .onChange(of: model.speechTranscript) { _, transcript in
            guard applySpeech else { return }
            if model.isRecording || !transcript.isEmpty {
                text = speechBase + transcript
            }
        }
        .onAppear {
            absorbPendingAttachments()
            handlePendingComposerAction()
        }
        .onChange(of: model.pendingAttachments.count) { _, _ in
            absorbPendingAttachments()
        }
        .onChange(of: model.pendingComposerAction) { _, _ in
            handlePendingComposerAction()
        }
    }

    // MARK: - Parameter & Keysmith Strip

    private var parameterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button(action: onOpenFolderPicker) {
                    HStack(spacing: 5) {
                        Image(systemName: activeFolderIcon)
                            .font(.system(size: 11.5))
                        Text(activeFolderLabel)
                            .font(CodegTheme.caption.weight(.medium))
                            .lineLimit(1)
                        if session.isDraft {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                    }
                    .foregroundStyle(palette.textSecondary)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(palette.elevated, in: Capsule())
                    .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))
                }
                .buttonStyle(CodegButtonStyle())
                .disabled(!session.isDraft)

                if let thinking = activeThinkingLabel, !thinking.isEmpty {
                    Button(action: onOpenModelConfig) {
                        HStack(spacing: 4) {
                            Image(systemName: "brain.head.profile")
                                .font(.system(size: 11))
                            Text("思考：\(thinking)")
                                .font(CodegTheme.caption.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(palette.accentSoft, in: Capsule())
                    }
                    .buttonStyle(CodegButtonStyle())
                }

                if let mode = activeModeLabel, !mode.isEmpty {
                    Button(action: onOpenModelConfig) {
                        HStack(spacing: 4) {
                            Image(systemName: "shield")
                                .font(.system(size: 11))
                            Text(mode)
                                .font(CodegTheme.caption.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(palette.elevated, in: Capsule())
                        .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))
                    }
                    .buttonStyle(CodegButtonStyle())
                }

                // Keysmith (KS) quick switches for Grok & Codex
                if session.isKeysmithEligible {
                    if session.isDraft {
                        let injectOn = session.keysmithStatus?.inject ?? model.draftKeysmithInject
                        Button {
                            let next = !injectOn
                            model.draftKeysmithInject = next
                            Task { await session.toggleKeysmithInject(next) }
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(injectOn ? palette.accent : Color.clear)
                                    .overlay(Circle().stroke(injectOn ? palette.accent : palette.textSecondary, lineWidth: 1.2))
                                    .frame(width: 7, height: 7)
                                Text("KS 提示词")
                                    .font(CodegTheme.caption.weight(.medium))
                            }
                            .foregroundStyle(injectOn ? palette.accent : palette.textSecondary)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(injectOn ? palette.accentSoft : palette.elevated, in: Capsule())
                            .overlay(Capsule().stroke(injectOn ? Color.clear : palette.border, lineWidth: 0.5))
                        }
                        .buttonStyle(CodegButtonStyle())
                        .disabled(session.keysmithBusy)
                    }

                    let rewriteOn = session.keysmithStatus?.rewrite ?? model.draftKeysmithRewrite
                    Button {
                        let next = !rewriteOn
                        model.draftKeysmithRewrite = next
                        Task { await session.toggleKeysmithRewrite(next) }
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(rewriteOn ? palette.accent : Color.clear)
                                .overlay(Circle().stroke(rewriteOn ? palette.accent : palette.textSecondary, lineWidth: 1.2))
                                .frame(width: 7, height: 7)
                            Text("KS 替换")
                                .font(CodegTheme.caption.weight(.medium))
                        }
                        .foregroundStyle(rewriteOn ? palette.accent : palette.textSecondary)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(rewriteOn ? palette.accentSoft : palette.elevated, in: Capsule())
                        .overlay(Capsule().stroke(rewriteOn ? Color.clear : palette.border, lineWidth: 0.5))
                    }
                    .buttonStyle(CodegButtonStyle())
                    .disabled(session.keysmithBusy)
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private var activeFolderLabel: String {
        if let name = session.folderName, !name.isEmpty { return name }
        if session.isDraft, let f = model.draftFolder {
            return f.alias?.isEmpty == false ? f.alias! : f.name
        }
        return "聊天模式"
    }

    private var activeFolderIcon: String {
        activeFolderLabel == "聊天模式" ? "sparkles" : "folder"
    }

    private var activeThinkingLabel: String? {
        if let live = session.currentThinkingLabel, !live.isEmpty { return live }
        if let opt = model.draftAgentOptions?.configOptions.first(where: \.isThinkingOption) {
            if let chosen = model.draftConfigValues[opt.id], case .select(let s) = opt.kind {
                return s.allOptions.first(where: { $0.value == chosen })?.name ?? chosen
            }
            return opt.currentDisplayLabel
        }
        return nil
    }

    private var activeModeLabel: String? {
        if let live = session.currentModeLabel, !live.isEmpty { return live }
        if let modes = model.draftAgentOptions?.modes {
            let cur = model.draftModeId ?? modes.currentModeId
            return modes.availableModes.first(where: { $0.id == cur })?.name ?? cur
        }
        return nil
    }

    @ViewBuilder
    private var trailingButtons: some View {
        if session.isPrompting {
            Button {
                Task { await session.cancel() }
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(palette.destructive, in: Circle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("停止生成")
        } else {
            Button(action: toggleMic) {
                Image(systemName: model.isRecording ? "stop.fill" : "mic.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(model.isRecording ? palette.destructive : palette.text)
                    .frame(width: 36, height: 36)
                    .background(model.isRecording ? palette.destructive.opacity(0.18) : palette.elevated, in: Circle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel(model.isRecording ? "停止语音输入" : "语音输入")

            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(palette.sendForeground)
                    .frame(width: 36, height: 36)
                    .background(palette.sendBackground, in: Circle())
                    .opacity(canSend ? 1 : 0.28)
            }
            .buttonStyle(CodegButtonStyle())
            .disabled(!canSend)
            .accessibilityLabel("发送")
        }
    }

    private func attachmentCard(_ item: PromptAttachment) -> some View {
        HStack(spacing: 8) {
            Image(systemName: item.isImage ? "photo" : "doc.text")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.accent)
                .frame(width: 30, height: 30)
                .background(palette.codeBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(item.name)
                .font(CodegTheme.caption.weight(.medium))
                .foregroundStyle(palette.text)
                .lineLimit(1)
                .frame(maxWidth: 130, alignment: .leading)
            Button {
                attachments.removeAll { $0.id == item.id }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 22, height: 22)
                    .background(palette.surfaceHover, in: Circle())
            }
            .buttonStyle(CodegButtonStyle())
        }
        .padding(.leading, 6)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(palette.border, lineWidth: 0.5)
        )
    }

    private var fieldPrompt: String {
        if !session.isConnected { return "正在连接…" }
        if uploadCount > 0 { return "正在上传附件…" }
        return "发消息…"
    }

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSend: Bool {
        session.isConnected && uploadCount == 0 && !session.isPrompting && (!trimmed.isEmpty || !attachments.isEmpty)
    }

    private func absorbPendingAttachments() {
        let incoming = model.consumePendingAttachments()
        if !incoming.isEmpty {
            attachments.append(contentsOf: incoming)
        }
    }

    private func handlePendingComposerAction() {
        guard let action = model.consumePendingComposerAction() else { return }
        if action == "compose" {
            isInputFocused = true
        } else if action == "voice" {
            if !model.isRecording {
                toggleMic()
            }
        }
    }

    private func toggleMic() {
        if model.isRecording {
            model.stopSpeech()
        } else {
            speechBase = text
            applySpeech = true
            model.startSpeech(sessionId: session.conversationId.map(String.init))
        }
    }

    private func send() {
        guard canSend else { return }
        applySpeech = false
        if model.isRecording { model.stopSpeech() }
        let body = trimmed
        let files = attachments
        text = ""
        attachments = []
        speechBase = ""
        isInputFocused = false
        Task { await session.send(text: body, attachments: files) }
    }

    private func pasteClipboardImage() {
        guard let image = UIPasteboard.general.image,
              let data = image.jpegData(compressionQuality: 0.88) else { return }
        let name = "clipboard-\(UUID().uuidString.prefix(6)).jpg"
        Task {
            uploadCount += 1
            defer { uploadCount -= 1 }
            if let att = await model.uploadAttachment(data: data, fileName: name, mimeType: "image/jpeg") {
                attachments.append(att)
            }
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            if Task.isCancelled { return }
            uploadCount += 1
            defer { uploadCount -= 1 }
            do {
                guard let data = try await item.loadTransferable(type: Data.self), !data.isEmpty else { continue }
                let mime = Self.imageMime(data)
                let name = "photo-\(UUID().uuidString.prefix(8)).\(Self.fileExtension(mime))"
                if let attachment = await model.uploadAttachment(data: data, fileName: name, mimeType: mime) {
                    attachments.append(attachment)
                }
            } catch is CancellationError {
                return
            } catch {
                continue
            }
        }
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        var payloads: [(Data, String, String?)] = []
        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url), !data.isEmpty else { continue }
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
            payloads.append((data, url.lastPathComponent, mime))
        }
        guard !payloads.isEmpty else { return }
        Task {
            for payload in payloads {
                if Task.isCancelled { return }
                uploadCount += 1
                defer { uploadCount -= 1 }
                if let attachment = await model.uploadAttachment(
                    data: payload.0,
                    fileName: payload.1,
                    mimeType: payload.2
                ) {
                    attachments.append(attachment)
                }
            }
        }
    }

    private static func imageMime(_ data: Data) -> String {
        if data.starts(with: [UInt8(0xFF), 0xD8]) { return "image/jpeg" }
        if data.starts(with: [UInt8(0x89), 0x50, 0x4E, 0x47]) { return "image/png" }
        if data.starts(with: [UInt8(0x47), 0x49, 0x46]) { return "image/gif" }
        if data.count >= 12 {
            let brand = data.subdata(in: 4..<12)
            if String(data: brand, encoding: .ascii)?.contains("ftyp") == true {
                return "image/heic"
            }
        }
        return "image/jpeg"
    }

    private static func fileExtension(_ mime: String) -> String {
        switch mime {
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/heic": return "heic"
        default: return "jpg"
        }
    }
}
