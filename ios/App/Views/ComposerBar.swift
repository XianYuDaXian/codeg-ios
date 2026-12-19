import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ComposerBar: View {
    @ObservedObject var session: ChatSession
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var text = ""
    @State private var attachments: [PromptAttachment] = []
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var showInbox = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var speechBase = ""
    @State private var applySpeech = false
    @State private var uploadCount = 0
    @State private var loadingPhotos = false
    @State private var pulse = false

    var body: some View {
        VStack(alignment: .leading, spacing: CodegTheme.s8) {
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: CodegTheme.s8) {
                        ForEach(attachments) { item in
                            attachmentChip(item)
                        }
                    }
                }
            }
            if model.isRecording {
                HStack(spacing: CodegTheme.s8) {
                    Circle()
                        .fill(CodegTheme.destructive)
                        .frame(width: 8, height: 8)
                        .opacity(reduceMotion || !pulse ? 1 : 0.35)
                        .accessibilityHidden(true)
                    Text("正在听… 点击停止")
                        .font(CodegTheme.caption)
                        .foregroundStyle(CodegTheme.destructive)
                }
                .accessibilityElement(children: .combine)
                .onAppear { pulse = true }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: pulse)
            }
            if let error = model.speechError, !error.isEmpty {
                Button(error) { model.clearSpeechError() }
                    .font(CodegTheme.caption)
                    .foregroundStyle(CodegTheme.destructive)
                    .frame(minHeight: 44, alignment: .leading)
                    .accessibilityHint("关闭语音错误")
            }
            if uploadCount > 0 {
                HStack(spacing: CodegTheme.s8) {
                    ProgressView().controlSize(.small)
                    Text("正在上传…")
                        .font(CodegTheme.caption)
                        .foregroundStyle(CodegTheme.textSecondary)
                }
                .accessibilityElement(children: .combine)
            }
            HStack(alignment: .bottom, spacing: CodegTheme.s8) {
                plusMenu
                TextField(fieldPrompt, text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .textFieldStyle(.plain)
                    .submitLabel(.return)
                    .font(CodegTheme.body)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(minHeight: 44)
                    .background(CodegTheme.surface, in: RoundedRectangle(cornerRadius: CodegTheme.radiusInput, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: CodegTheme.radiusInput, style: .continuous)
                            .stroke(CodegTheme.border, lineWidth: 1)
                    )
                    .accessibilityLabel("消息")
                trailingButtons
            }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, maxSelectionCount: 4, matching: .images)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            importFiles(result)
        }
        .sheet(isPresented: $showInbox) {
            InboxPickerSheet { attachment in
                attachments.append(attachment)
                showInbox = false
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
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
    }

    private var plusMenu: some View {
        Menu {
            Button("照片或视频", systemImage: "photo") {
                showPhotoPicker = true
            }
            Button("文件", systemImage: "doc") {
                showFileImporter = true
            }
            Button("分享收件箱 (\(model.inbox.count))", systemImage: "tray") {
                showInbox = true
            }
            .disabled(model.inbox.isEmpty)
        } label: {
            Image(systemName: "plus")
                .font(CodegTheme.body.weight(.semibold))
                .foregroundStyle(CodegTheme.text)
                .frame(width: 44, height: 44)
                .background(CodegTheme.muted, in: Circle())
                .contentShape(Circle())
        }
        .accessibilityLabel("添加附件")
    }

    @ViewBuilder
    private var trailingButtons: some View {
        if session.isPrompting {
            Button {
                Task { await session.cancel() }
            } label: {
                Image(systemName: "stop.fill")
                    .foregroundStyle(Color.white)
                    .frame(width: 44, height: 44)
                    .background(CodegTheme.destructive, in: Circle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("停止生成")
        } else {
            Button(action: toggleMic) {
                Image(systemName: model.isRecording ? "stop.circle.fill" : "mic.fill")
                    .foregroundStyle(model.isRecording ? CodegTheme.destructive : CodegTheme.text)
                    .frame(width: 44, height: 44)
                    .background(CodegTheme.muted, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel(model.isRecording ? "停止语音输入" : "语音输入")
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(CodegTheme.body.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: 44, height: 44)
                    .background(canSend ? CodegTheme.accent : CodegTheme.muted, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(CodegButtonStyle())
            .disabled(!canSend)
            .accessibilityLabel("发送")
        }
    }

    private func attachmentChip(_ item: PromptAttachment) -> some View {
        HStack(spacing: 6) {
            Image(systemName: item.isImage ? "photo" : "doc")
                .accessibilityHidden(true)
            Text(item.name)
                .font(CodegTheme.caption)
                .lineLimit(1)
                .frame(maxWidth: 140, alignment: .leading)
            Button {
                attachments.removeAll { $0.id == item.id }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("移除 \(item.name)")
        }
        .padding(.leading, 10)
        .foregroundStyle(CodegTheme.text)
        .background(CodegTheme.muted, in: Capsule())
    }

    private var fieldPrompt: String {
        if !session.isConnected { return "正在连接…" }
        if uploadCount > 0 { return "正在上传…" }
        return "发消息…"
    }

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSend: Bool {
        session.isConnected && uploadCount == 0 && !session.isPrompting && (!trimmed.isEmpty || !attachments.isEmpty)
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
        Task { await session.send(text: body, attachments: files) }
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
        Task { await upload(payloads) }
    }

    private func upload(_ payloads: [(Data, String, String?)]) async {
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

struct InboxPickerSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var onAdd: (PromptAttachment) -> Void

    var body: some View {
        NavigationStack {
            List {
                if model.inbox.isEmpty {
                    ContentUnavailableView(
                        "收件箱是空的",
                        systemImage: "tray",
                        description: Text("从其他 App 分享到 Codeg 的文件会出现在这里。")
                    )
                } else {
                    ForEach(model.inbox, id: \.id) { item in
                        HStack(spacing: CodegTheme.s8) {
                            VStack(alignment: .leading, spacing: CodegTheme.s4) {
                                Text(item.name)
                                    .font(CodegTheme.body)
                                    .lineLimit(1)
                                Text(Self.byteCount(item.size))
                                    .font(CodegTheme.caption)
                                    .foregroundStyle(CodegTheme.textSecondary)
                                if item.oversize || item.kind != .file {
                                    Text(item.oversize ? "文件过大" : "只能导入文件")
                                        .font(CodegTheme.caption)
                                        .foregroundStyle(CodegTheme.textSecondary)
                                }
                            }
                            Spacer(minLength: 8)
                            Button("添加") {
                                Task {
                                    if let attachment = await model.importInboxItem(item) {
                                        onAdd(attachment)
                                    }
                                }
                            }
                            .buttonStyle(.borderless)
                            .disabled(item.kind != .file || item.oversize)
                            .frame(minWidth: 44, minHeight: 44)
                        }
                        .swipeActions {
                            Button("删除", role: .destructive) {
                                model.dismissInboxItem(item)
                            }
                        }
                    }
                }
            }
            .navigationTitle("分享收件箱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .frame(minHeight: 44)
                }
            }
            .task { model.refreshInbox() }
        }
    }

    private static func byteCount(_ size: Int64) -> String {
        if size < 1024 { return "\(size) B" }
        if size < 1024 * 1024 { return String(format: "%.1f KB", Double(size) / 1024) }
        return String(format: "%.1f MB", Double(size) / 1_048_576)
    }
}
