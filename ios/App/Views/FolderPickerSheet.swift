import SwiftUI

struct FolderPickerSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    var selectedFolderId: Int?
    var onSelect: (Int?) -> Void

    @State private var search = ""
    @State private var browsing = false
    @State private var currentPath = ""
    @State private var entries: [DirectoryEntry] = []
    @State private var loadingEntries = false
    @State private var browseError: String?
    @State private var showCreateAlert = false
    @State private var newDirName = ""

    var body: some View {
        NavigationStack {
            Group {
                if browsing {
                    directoryBrowser
                } else {
                    workspaceList
                }
            }
            .background(palette.sheetBackground.ignoresSafeArea())
            .navigationTitle(browsing ? "浏览服务器目录" : "选择工作区文件夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(browsing ? "返回" : "关闭") {
                        if browsing {
                            browsing = false
                        } else {
                            dismiss()
                        }
                    }
                    .foregroundStyle(palette.textSecondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if browsing {
                        Button("新建目录") {
                            newDirName = ""
                            showCreateAlert = true
                        }
                        .foregroundStyle(palette.accent)
                    } else {
                        Button("浏览目录") {
                            browsing = true
                            Task { await loadInitialDirectory() }
                        }
                        .foregroundStyle(palette.accent)
                    }
                }
            }
            .alert("在当前路径新建目录", isPresented: $showCreateAlert) {
                TextField("文件夹名称", text: $newDirName)
                Button("创建") {
                    Task { await createNewDirectory() }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(currentPath)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var workspaceList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.textTertiary)
                    TextField("搜索工作区名称、路径或 Git 分支", text: $search)
                        .font(.system(size: 14))
                        .foregroundStyle(palette.text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(palette.border, lineWidth: 0.5)
                )

                VStack(alignment: .leading, spacing: 8) {
                    Text("通用模式")
                        .font(CodegTheme.caption.weight(.semibold))
                        .foregroundStyle(palette.textSecondary)
                        .padding(.leading, 4)

                    Button {
                        onSelect(nil)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(palette.accent)
                                .frame(width: 34, height: 34)
                                .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("聊天模式（不绑定目录）")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(palette.text)
                                Text("纯对话、翻译、查资料，不读写项目代码")
                                    .font(CodegTheme.caption)
                                    .foregroundStyle(palette.textSecondary)
                            }
                            Spacer()
                            if selectedFolderId == nil {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                            }
                        }
                        .padding(12)
                        .background(palette.groupedCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(palette.border, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(CodegButtonStyle())
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("服务端工作区（\(model.activeServer?.name ?? "当前服务器")）")
                        .font(CodegTheme.caption.weight(.semibold))
                        .foregroundStyle(palette.textSecondary)
                        .padding(.leading, 4)

                    if filteredFolders.isEmpty {
                        Text("没有匹配的工作区，可点右上角「浏览目录」打开新文件夹。")
                            .font(CodegTheme.secondary)
                            .foregroundStyle(palette.textTertiary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(filteredFolders.enumerated()), id: \.element.id) { index, folder in
                                folderRow(folder)
                                if index < filteredFolders.count - 1 {
                                    Divider()
                                        .overlay(palette.border)
                                        .padding(.leading, 56)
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

    private func folderRow(_ folder: FolderDetail) -> some View {
        let title = (folder.alias?.isEmpty == false ? folder.alias! : folder.name)
        let isSelected = selectedFolderId == folder.id
        return Button {
            onSelect(folder.id)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(palette.accent)
                    .frame(width: 32, height: 32)
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                        if let branch = folder.gitBranch, !branch.isEmpty {
                            Text(branch)
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(palette.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(palette.inlineCodeBackground, in: Capsule())
                                .lineLimit(1)
                        }
                    }
                    Text(folder.path)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 6)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(CodegButtonStyle())
    }

    private var directoryBrowser: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Button {
                        Task { await navigateUp() }
                    } label: {
                        Image(systemName: "arrow.up.left")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.text)
                            .frame(width: 32, height: 32)
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(CodegButtonStyle())

                    Text(currentPath.isEmpty ? "加载中…" : currentPath)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                        .truncationMode(.head)

                    Spacer()

                    Button("绑定此目录") {
                        Task {
                            if let opened = await model.openServerFolder(path: currentPath) {
                                onSelect(opened.id)
                                dismiss()
                            }
                        }
                    }
                    .font(CodegTheme.caption.weight(.semibold))
                    .foregroundStyle(palette.accentForeground)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(palette.accent, in: Capsule())
                    .disabled(currentPath.isEmpty)
                }
                .padding(10)
                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                if let browseError {
                    Text(browseError)
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.destructive)
                }

                if loadingEntries {
                    ProgressView("正在读取目录…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            HStack(spacing: 10) {
                                Button {
                                    Task { await loadDirectory(entry.path) }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "folder")
                                            .foregroundStyle(palette.accent)
                                        Text(entry.name)
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundStyle(palette.text)
                                            .lineLimit(1)
                                        Spacer()
                                        if entry.hasChildren {
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 11))
                                                .foregroundStyle(palette.textTertiary)
                                        }
                                    }
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(CodegButtonStyle())

                                Button("选择") {
                                    Task {
                                        if let opened = await model.openServerFolder(path: entry.path) {
                                            onSelect(opened.id)
                                            dismiss()
                                        }
                                    }
                                }
                                .font(CodegTheme.caption.weight(.semibold))
                                .foregroundStyle(palette.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(palette.accentSoft, in: Capsule())
                            }
                            .padding(.horizontal, 12)
                            if index < entries.count - 1 {
                                Divider().overlay(palette.border).padding(.leading, 38)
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
            .padding(16)
        }
    }

    private var filteredFolders: [FolderDetail] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let nonChat = model.folders.filter { $0.kind != "chat" }
        guard !needle.isEmpty else { return nonChat }
        return nonChat.filter { f in
            f.name.lowercased().contains(needle)
                || (f.alias ?? "").lowercased().contains(needle)
                || f.path.lowercased().contains(needle)
                || (f.gitBranch ?? "").lowercased().contains(needle)
        }
    }

    private func loadInitialDirectory() async {
        guard let client = model.apiClient else { return }
        loadingEntries = true
        browseError = nil
        do {
            let start: String
            if let existing = model.draftFolder?.path, !existing.isEmpty {
                start = existing
            } else {
                start = try await client.getHomeDirectory()
            }
            await loadDirectory(start)
        } catch {
            browseError = error.localizedDescription
            loadingEntries = false
        }
    }

    private func loadDirectory(_ path: String) async {
        guard let client = model.apiClient else { return }
        loadingEntries = true
        browseError = nil
        do {
            let list = try await client.listDirectoryEntries(path: path)
            currentPath = path
            entries = list
        } catch {
            browseError = error.localizedDescription
        }
        loadingEntries = false
    }

    private func navigateUp() async {
        let trimmed = currentPath.trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
        guard !trimmed.isEmpty else { return }
        if currentPath.contains("\\") {
            let parts = trimmed.split(separator: "\\")
            guard parts.count > 1 else { return }
            let parent = parts.dropLast().joined(separator: "\\")
            await loadDirectory(parent.hasSuffix(":") ? parent + "\\" : parent)
        } else {
            let url = URL(fileURLWithPath: currentPath).deletingLastPathComponent()
            await loadDirectory(url.path)
        }
    }

    private func createNewDirectory() async {
        let name = newDirName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !currentPath.isEmpty, let client = model.apiClient else { return }
        do {
            let created = try await client.createDirectory(parentPath: currentPath, name: name)
            await loadDirectory(created)
        } catch {
            browseError = error.localizedDescription
        }
    }
}
