import SwiftUI
import UIKit

/// Manual attachment sheet opened from composer `+`:
/// 1) PhotosPicker  2) Files importer  3) Server Workspace File Reference (@path)  4) Clipboard Image
struct AttachmentPickerSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    var workspacePath: String?
    var workspaceName: String?
    var onPickPhotos: () -> Void
    var onPickFiles: () -> Void
    var onPasteClipboard: () -> Void
    var onAttachWorkspaceFiles: ([PromptAttachment]) -> Void
    var onImportInboxItem: (InboxItem) -> Void

    @State private var showingWorkspaceFiles = false
    @State private var workspaceEntries: [WorkspaceFileEntry] = []
    @State private var selectedPaths: Set<String> = []
    @State private var loadingFiles = false
    @State private var fileSearch = ""
    @State private var loadError: String?

    var body: some View {
        NavigationStack {
            Group {
                if showingWorkspaceFiles {
                    workspaceFilePicker
                } else {
                    mainMenu
                }
            }
            .background(palette.sheetBackground.ignoresSafeArea())
            .navigationTitle(showingWorkspaceFiles ? "引用工作区文件" : "添加文件到对话框")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(showingWorkspaceFiles ? "返回" : "取消") {
                        if showingWorkspaceFiles {
                            showingWorkspaceFiles = false
                            selectedPaths.removeAll()
                        } else {
                            dismiss()
                        }
                    }
                    .foregroundStyle(palette.textSecondary)
                }
                if showingWorkspaceFiles {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(selectedPaths.isEmpty ? "引用" : "引用 (\(selectedPaths.count))") {
                            commitWorkspaceFiles()
                        }
                        .fontWeight(.semibold)
                        .foregroundStyle(palette.accent)
                        .disabled(selectedPaths.isEmpty)
                    }
                }
            }
        }
        .presentationDetents(showingWorkspaceFiles ? [.large] : [.medium])
        .presentationDragIndicator(.visible)
    }

    private var mainMenu: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    tile(
                        icon: "photo.on.rectangle.angled",
                        title: "相册图片",
                        subtitle: "多选截图或照片上传"
                    ) {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            onPickPhotos()
                        }
                    }

                    tile(
                        icon: "doc.fill",
                        title: "本机文件",
                        subtitle: "从 iCloud / 文件选取"
                    ) {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            onPickFiles()
                        }
                    }

                    tile(
                        icon: "folder.badge.plus",
                        title: "引用工作区文件",
                        subtitle: workspacePath != nil ? (workspaceName ?? "浏览服务端代码") : "请先绑定工作区目录",
                        disabled: workspacePath == nil
                    ) {
                        showingWorkspaceFiles = true
                        Task { await loadWorkspaceFiles() }
                    }

                    tile(
                        icon: "doc.on.clipboard",
                        title: "粘贴剪贴板",
                        subtitle: UIPasteboard.general.hasImages ? "检测到 1 张图片" : "粘贴已复制的图片",
                        disabled: !UIPasteboard.general.hasImages
                    ) {
                        dismiss()
                        onPasteClipboard()
                    }
                }

                Text("本机图片与文档会直接上传并挂到当前输入框（单文件上限 20 MB）；服务端工作区文件免上传，直接以路径引用。")
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.textTertiary)
                    .padding(.horizontal, 4)

                // Fallback recovery queue: only shown if a previous background share failed auto-upload.
                if !model.inbox.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("未完成上传的分享暂存 (\(model.inbox.count))")
                            .font(CodegTheme.caption.weight(.semibold))
                            .foregroundStyle(palette.textSecondary)
                            .padding(.leading, 4)

                        VStack(spacing: 0) {
                            ForEach(Array(model.inbox.enumerated()), id: \.element.id) { index, item in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundStyle(palette.text)
                                            .lineLimit(1)
                                        Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                                            .font(CodegTheme.micro)
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                    Spacer()
                                    Button("重新粘贴") {
                                        dismiss()
                                        if item.kind != .file, let text = item.text {
                                            model.pendingInsertText = text
                                            model.dismissInboxItem(item)
                                        } else { onImportInboxItem(item) }
                                    }
                                    .font(CodegTheme.caption.weight(.semibold))
                                    .foregroundStyle(palette.accent)
                                    .disabled(item.oversize)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                if index < model.inbox.count - 1 {
                                    Divider().overlay(palette.border).padding(.leading, 12)
                                }
                            }
                        }
                        .background(palette.groupedCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(palette.border, lineWidth: 0.5)
                        )
                    }
                }
            }
            .padding(16)
        }
    }

    private func tile(
        icon: String,
        title: String,
        subtitle: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(palette.accent)
                    .frame(width: 38, height: 38)
                    .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.text)
                    Text(subtitle)
                        .font(CodegTheme.micro)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(palette.border, lineWidth: 0.5)
            )
        }
        .buttonStyle(CodegButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }

    private var workspaceFilePicker: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.textTertiary)
                TextField("过滤工作区文件名或路径", text: $fileSearch)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.top, 8)

            if let loadError {
                Text(loadError)
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.destructive)
                    .padding(.horizontal, 16)
            }

            if loadingFiles {
                ProgressView("正在读取工作区文件…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredWorkspaceEntries.prefix(200)) { entry in
                            let selected = selectedPaths.contains(entry.path)
                            Button {
                                if selected {
                                    selectedPaths.remove(entry.path)
                                } else {
                                    selectedPaths.insert(entry.path)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: entry.kind == "dir" ? "folder" : "doc.text")
                                        .font(.system(size: 14))
                                        .foregroundStyle(palette.accent)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.name)
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundStyle(palette.text)
                                            .lineLimit(1)
                                        Text(entry.path)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(palette.textTertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 18))
                                        .foregroundStyle(selected ? palette.accent : palette.textTertiary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(CodegButtonStyle())
                            Divider().overlay(palette.border).padding(.leading, 48)
                        }
                    }
                    .background(palette.groupedCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
            }
        }
    }

    private var filteredWorkspaceEntries: [WorkspaceFileEntry] {
        let filesOnly = workspaceEntries.filter { $0.kind != "dir" }
        let needle = fileSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return filesOnly }
        return filesOnly.filter {
            $0.name.lowercased().contains(needle) || $0.path.lowercased().contains(needle)
        }
    }

    private func loadWorkspaceFiles() async {
        guard let path = workspacePath, let client = model.apiClient else { return }
        loadingFiles = true
        loadError = nil
        do {
            workspaceEntries = try await client.listWorkspaceFiles(path: path)
        } catch {
            loadError = error.localizedDescription
        }
        loadingFiles = false
    }

    private func commitWorkspaceFiles() {
        guard let root = workspacePath else { return }
        let sep = root.contains("\\") ? "\\" : "/"
        let cleanRoot = root.hasSuffix(sep) ? String(root.dropLast()) : root
        let picked = workspaceEntries
            .filter { selectedPaths.contains($0.path) }
            .map { entry -> PromptAttachment in
                let rel = sep == "\\" ? entry.path.replacingOccurrences(of: "/", with: "\\") : entry.path
                let fullPath = cleanRoot + sep + rel
                return PromptAttachment(
                    name: entry.name,
                    mimeType: "text/plain",
                    path: fullPath,
                    isImage: false
                )
            }
        dismiss()
        if !picked.isEmpty {
            onAttachWorkspaceFiles(picked)
        }
    }
}
