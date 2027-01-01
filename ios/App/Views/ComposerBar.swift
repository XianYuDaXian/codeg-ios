import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ComposerBar: View {
    @ObservedObject var session: ChatSession
    @ObservedObject var voiceUI: VoiceUIState
    @ObservedObject var review: DictationReview
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var availableViewportHeight: CGFloat = 0
    var onOpenFolderPicker: () -> Void
    var onOpenModelConfig: () -> Void
    var onOpenAsyncTasks: () -> Void

    @State private var isInputFocused = false
    @State private var inputHeight: CGFloat = 34
    @State private var text = ""
    @State private var quotedText: String?
    @State private var attachments: [PromptAttachment] = []
    @State private var loadedDraftKey: String?
    @State private var showAttachSheet = false
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var speechBase = ""
    @State private var speechRevision: UUID?
    @State private var applySpeech = false
    @State private var speechLiveDraftTail = ""
    @State private var morphDimmedSuffixCount = 0
    @State private var morphHighlightIndex: Int? = nil
    @State private var morphTask: Task<Void, Never>?
    @State private var uploadCount = 0
    @State private var loadingPhotos = false
    @State private var pulse = false
    @State private var previewAttachment: DraftPhotoSelection?
    @State private var showBtwSheet = false
    @State private var showGoalSheet = false
    @State private var activeCommandForm: BuiltInCommandFormSpec? = nil
    @State private var activeCommandFormInitialValues: [String: String] = [:]
    @State private var scrollMetrics: ComposerScrollMetrics = .empty
    @State private var selectedKsTerms: Set<String> = []
    @State private var inspectedKsSpan: KsRewriteSpan? = nil
    @State private var mentionCategory: MentionCategory = .agents
    @State private var cachedMentionFiles: [WorkspaceFileEntry] = []
    @State private var cachedMentionCommits: [GitLogEntry] = []
    @State private var loadedMentionWorkspace: String?
    @State private var cursorUTF16: Int? = nil
    @State private var desiredCursorUTF16: Int? = nil
    @State private var desiredCursorNonce = 0

    private var effectiveAvailableCommands: [AvailableCommandInfo] {
        session.availableCommands.isEmpty
            ? (model.agentOptionsByType[session.agentType]?.availableCommands ?? [])
            : session.availableCommands
    }

    private var knownInvocations: Set<String> {
        model.knownInvocations(for: session.agentType, sessionCommands: session.availableCommands)
    }

    private var suggestionLayout: ComposerSuggestionLayout {
        let isSuggestionOpen = activeSlashMatch != nil || activeMentionQuery != nil
        let hasAux = voiceUI.isRecording || voiceUI.isStoppingSpeech || uploadCount > 0 || (voiceUI.speechError?.isEmpty == false)
        return ComposerSuggestionLayout.compute(
            viewportHeight: availableViewportHeight,
            suggestionActive: isSuggestionOpen,
            hasAttachments: !attachments.isEmpty,
            hasQuote: quotedText?.isEmpty == false,
            hasBackgroundTasks: !session.backgroundTasks.isEmpty,
            hasAuxiliaryBanners: hasAux
        )
    }

    private var inputCard: some View {
        let layout = suggestionLayout
        // Floating Island Input Card
        return VStack(alignment: .leading, spacing: 8) {
            if let unsettled = session.unsettledAgentType {
                unsettledAgentBanner(unsettled)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let nextPick = session.nextAgentPick {
                nextAgentBanner(nextPick)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            if !layout.hideSecondaryRows, let quoted = quotedText, !quoted.isEmpty {
                quotedReplyBanner(quoted)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            if !attachments.isEmpty && !layout.hideAttachments {
                DraftAttachmentStrip(items: $attachments, compact: layout.compactAttachments) { item in
                    if layout.compactAttachments { compactAttachmentPill(item) } else { attachmentCard(item) }
                }
            }

            if let suggestion = session.promptSuggestion, !session.isPrompting,
               text.isEmpty, attachments.isEmpty, quotedText == nil, !voiceUI.isRecording {
                Button {
                    text = suggestion
                    isInputFocused = true
                } label: {
                    Label(suggestion, systemImage: "arrow.up.left")
                        .lineLimit(2).multilineTextAlignment(.leading)
                        .font(CodegTheme.caption).foregroundStyle(palette.accent)
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("采用建议：\(suggestion)")
            }
            let visibleInputHeight = min(inputHeight, layout.maxInputHeight)
            ZStack(alignment: .trailing) {
                PasteableTextView(
                    text: Binding(get: { text }, set: { value in
                        morphTask?.cancel()
                        morphHighlightIndex = nil
                        morphDimmedSuffixCount = 0
                        speechRevision = nil
                        text = value
                    }),
                    isFocused: $isInputFocused,
                    measuredHeight: $inputHeight,
                    maxHeight: layout.maxInputHeight,
                    placeholder: fieldPrompt,
                    textColor: UIColor(palette.text),
                    placeholderColor: UIColor(palette.textTertiary),
                    tintColor: UIColor(palette.accent),
                    isDark: palette.appearance != .paper,
                    dimmedSuffixCount: activeDimmedSuffixCount,
                    highlightCharIndex: morphHighlightIndex,
                    desiredCursorUTF16: desiredCursorUTF16,
                    desiredCursorNonce: desiredCursorNonce,
                    keysmithSpans: selectedKsSpans,
                    knownInvocations: knownInvocations,
                    onTapKeysmithSpan: { span in
                        inspectedKsSpan = span
                    },
                    onCursorChange: { offset in
                        cursorUTF16 = offset
                    },
                    onScrollMetricsChange: { metrics in
                        scrollMetrics = metrics
                    },
                    onDictationPress: model.isSpeechInputAvailable ? handleDictationPress : nil,
                    onPastePayloads: { payloads in
                        uploadPastedPayloads(payloads)
                    }
                )
                .frame(height: visibleInputHeight)

                if scrollMetrics.isOverflowing {
                    let trackHeight = max(12, visibleInputHeight - 10)
                    if let thumb = scrollMetrics.thumbMetrics(trackHeight: trackHeight) {
                        ZStack(alignment: .top) {
                            Capsule()
                                .fill(palette.border.opacity(0.45))
                                .frame(width: 3, height: trackHeight)
                            Capsule()
                                .fill(palette.textTertiary.opacity(0.75))
                                .frame(width: 3, height: thumb.height)
                                .offset(y: thumb.offsetY)
                        }
                        .padding(.trailing, 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
            }
            .padding(.horizontal, 2)
            .popover(item: $inspectedKsSpan) { span in
                KeysmithSpanPopoverView(
                    span: span,
                    onCancelReplacement: (span.original.map { selectedKsTerms.contains($0) } == true) ? {
                        if let term = span.original {
                            toggleKsTerm(term)
                        }
                        inspectedKsSpan = nil
                    } : nil
                )
                .presentationCompactAdaptation(.popover)
            }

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

                Spacer()

                trailingButtons
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: CodegTheme.radiusInput, style: .continuous))
        .overlay {
            let flowActive = !isInputFocused && !session.isCompacting && session.asyncTasks.contains { $0.state == "running" }
            if flowActive {
                ComposerFlowRing(radius: CodegTheme.radiusInput)
            } else {
                RoundedRectangle(cornerRadius: CodegTheme.radiusInput, style: .continuous)
                    .stroke(palette.borderStrong, lineWidth: 0.6)
            }
        }
    }

    private var attachmentContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            let layout = suggestionLayout
            if !layout.hideSecondaryRows && !session.backgroundTasks.isEmpty {
                AsyncTaskBannerStrip(tasks: session.backgroundTasks, onTap: onOpenAsyncTasks)
            }

            // Slash ("/" or Codex "$") command panel or Mention ("@") panel floating right above composer
            if let slashMatch = activeSlashMatch {
                SlashCommandPanel(
                    commands: effectiveAvailableCommands,
                    query: slashMatch.query,
                    agentType: session.agentType,
                    trigger: slashMatch.trigger,
                    listMinHeight: layout.panelListMinHeight,
                    listMaxHeight: layout.panelListMaxHeight
                ) { cmd in
                    handleSlashSelection(cmd)
                }
            } else if let mentionQuery = activeMentionQuery {
                MentionSuggestionPanel(
                    query: mentionQuery,
                    workspaceRoot: session.folderPath ?? model.draftFolder?.path,
                    workspaceFiles: cachedMentionFiles,
                    gitCommits: cachedMentionCommits,
                    listMaxHeight: layout.panelListMaxHeight,
                    listMinHeight: layout.panelListMinHeight,
                    selectedCategory: $mentionCategory
                ) { insertion in
                    replaceTrailingMention(with: insertion)
                }
            }

            // Keysmith rewrite hit preview panel (hidden while "/" or "@" panel is open)
            let ksHits = activeKsHits
            if activeSlashMatch == nil, activeMentionQuery == nil, !ksHits.isEmpty {
                KeysmithRewritePreviewCard(
                    hits: ksHits,
                    selected: selectedKsTerms,
                    onToggleHit: { term in
                        toggleKsTerm(term)
                    },
                    onInspectHit: { hit in
                        inspectedKsSpan = hit.asSpan
                    }
                )
            }

            if !layout.hideSecondaryRows { parameterStrip }

            if voiceUI.isRecording && review.recording == nil {
                HStack(spacing: 8) {
                    Circle()
                        .fill(palette.destructive)
                        .frame(width: 7, height: 7)
                        .opacity(reduceMotion || !pulse ? 1 : 0.35)
                    Text("正在听写… 再次点击波形停止")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.destructive)
                }
                .padding(.horizontal, 4)
                .onAppear { pulse = true }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: pulse)
            } else if voiceUI.isStoppingSpeech {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(palette.accent)
                    Text("正在完成语音转写…")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                .padding(.horizontal, 4)
            } else if speechRevision == voiceUI.speechFinalRevisionToken && voiceUI.isPolishingSpeech && !trimmedSpeechText.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(palette.accent)
                    Text("正在整理排版语音内容…")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.accent)
                }
                .padding(.horizontal, 4)
            }

            if let error = voiceUI.speechError, !error.isEmpty {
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

            inputCard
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
                        if let att = await model.importInboxItem(item, serverID: session.serverId) {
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
    }

    private func handleDictationPress(_ press: DictationPress) {
        review.handle(press, model: model, destination: draftKey,
                      sessionId: session.conversationId.map(String.init), server: session.serverId) {
            guard !session.isCompacting, trimmed.isEmpty else { return false }
            isInputFocused = false
            morphTask?.cancel()
            applySpeech = false
            speechRevision = nil
            return true
        }
    }

    private var canSendDictation: Bool {
        session.isConnected && !session.isCompacting && !loadingPhotos && uploadCount == 0 && trimmed.isEmpty
    }

    private func commitDictation() {
        guard let result = review.takeResult(voiceUI, destination: draftKey, canSend: canSendDictation) else { return }
        speechBase = trimmed.isEmpty ? "" : text + " "
        speechRevision = voiceUI.speechFinalRevisionToken
        text = speechBase + result.text
        if result.action == .send {
            syncKsSelectionAfterEdit()
            if session.isPrompting { sendInterjection() } else { send() }
        } else {
            isInputFocused = true
        }
    }

    private var dictationContent: some View {
        attachmentContent
        .onChange(of: canSendDictation, initial: true) { _, allowed in review.canSend = allowed }
        .onChange(of: review.action) { _, action in
            if action != nil { commitDictation() }
        }
        .onChange(of: session.isCompacting) { _, active in
            guard active else { return }
            isInputFocused = false
            if applySpeech {
                applySpeech = false
                model.cancelSpeech()
            }
        }
        .onChange(of: voiceUI.speechTranscript) { _, transcript in
            guard applySpeech else { return }
            if voiceUI.isSpeechDraftUnrevised {
                speechLiveDraftTail = transcript
                text = speechBase + transcript
            }
        }
        .onChange(of: voiceUI.speechFinalRevisionToken) { _, _ in
            guard applySpeech else { return }
            speechRevision = voiceUI.speechFinalRevisionToken
            let target = voiceUI.speechTranscript
            let oldDraft = speechLiveDraftTail
            applySpeech = false
            speechLiveDraftTail = ""
            runCharacterMorph(from: oldDraft, to: target, prefix: speechBase)
        }
    }

    private var draftContent: some View {
        dictationContent
        .onAppear {
            session.onRecoverDraftText = { recovered in
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    text = recovered
                } else {
                    text = recovered + "\n" + text
                }
                isInputFocused = true
            }
            syncDraftForCurrentKey()
            absorbPendingAttachments()
            handlePendingComposerAction()
            absorbPendingInsertText()
            absorbPendingQuoteText()
            if session.isKeysmithEligible {
                Task { await model.loadKsRules(for: session.agentType) }
            }
        }
        .alert(
            "后台仍有任务运行",
            isPresented: Binding(
                get: { session.pendingBusySwitch?.retrySend == true },
                set: { shown in if !shown { session.dismissBusySwitch() } }
            ),
            presenting: session.pendingBusySwitch
        ) { _ in
            Button("停止任务并继续发送", role: .destructive) {
                Task { await session.confirmBusySwitch() }
            }
            Button("取消", role: .cancel) {
                session.dismissBusySwitch()
            }
        } message: { pending in
            let list = pending.tasks.isEmpty ? "当前智能体仍有后台任务在运行" : pending.tasks.joined(separator: "、")
            Text("切换到 \(model.agentDisplayName(pending.targetAgent)) 需要停止以下后台任务：\(list)")
        }
        .onDisappear {
            review.dismiss(model)
            persistCurrentDraft()
        }
        .onChange(of: draftKey) { _, _ in
            review.dismiss(model)
            syncDraftForCurrentKey()
            absorbPendingAttachments()
        }
        .onChange(of: model.pendingShares.count) { _, _ in
            absorbPendingAttachments()
        }
        .onChange(of: model.pendingComposerAction) { _, _ in
            handlePendingComposerAction()
        }
        .onChange(of: model.pendingComposerActionNonce) { _, _ in
            handlePendingComposerAction()
        }
        .onChange(of: model.pendingInsertText) { _, _ in
            absorbPendingInsertText()
        }
        .onChange(of: model.pendingQuoteText) { _, _ in
            absorbPendingQuoteText()
        }
        .onChange(of: text) { _, _ in
            if trimmedSpeechText.isEmpty {
                speechRevision = nil
                morphTask?.cancel()
            }
            persistCurrentDraft()
            if activeMentionQuery != nil {
                Task { await loadMentionResourcesIfNeeded() }
            }
            syncKsSelectionAfterEdit()
        }
        .onChange(of: session.keysmithStatus?.rewrite ?? false) { _, enabled in
            if enabled {
                Task {
                    await model.loadKsRules(for: session.agentType)
                    syncKsSelectionAfterEdit(forceSyncWhenEmptyHits: true)
                }
            } else {
                selectedKsTerms.removeAll()
                inspectedKsSpan = nil
                session.resetKeysmithSyncCache()
            }
        }
        .onChange(of: session.connectionId) { _, cid in
            guard cid != nil, session.isKeysmithEligible, session.keysmithStatus?.rewrite == true else { return }
            syncKsSelectionAfterEdit(forceSyncWhenEmptyHits: !activeKsHits.isEmpty)
        }
        .onChange(of: model.ksRulesByAgent[session.agentType]) { _, _ in
            syncKsSelectionAfterEdit()
        }
        .onChange(of: quotedText) { _, _ in
            persistCurrentDraft()
        }
        .onChange(of: session.availableCommands) { _, cmds in
            model.recordAdvertisedCommands(cmds, for: session.agentType)
        }
        .onChange(of: attachments) { _, _ in
            persistCurrentDraft()
        }
    }

    var body: some View {
        draftContent
        .sheet(isPresented: $showBtwSheet) {
            SideQuestionSheet(title: session.agentType.lowercased() == "grok" ? "旁问 (/btw)" : "旁问") { question in
                Task { await session.sendBtw(question: question) }
            }
        }
        .sheet(isPresented: $showGoalSheet) {
            if let spec = SlashCommandCatalog.formSpec(forCommand: "goal", agentType: session.agentType) {
                BuiltInCommandFormSheet(spec: spec) { payload in
                    dispatchBuiltInCommandPayload(payload)
                }
            } else {
                GoalControlSheet { kind, objective, budget in
                    Task { await session.sendGoal(actionKind: kind, objective: objective, tokenBudget: budget) }
                }
            }
        }
        .sheet(item: $activeCommandForm) { spec in
            BuiltInCommandFormSheet(spec: spec, initialValues: activeCommandFormInitialValues) { payload in
                dispatchBuiltInCommandPayload(payload)
            }
        }
        .photoOverlay(item: $previewAttachment) { selected in
            DraftPhotoPreview(items: $attachments, selection: $previewAttachment, edit: replaceEditedAttachment)
                .environment(\.photoOrigin, selected.origin)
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
                .accessibilityLabel(session.isDraft ? "选择工作区文件夹" : "当前工作区文件夹")

                if let thinking = activeThinkingLabel, !thinking.isEmpty {
                    Menu {
                        if let option = thinkingOption {
                            configMenuItems(option)
                        }
                    } label: {
                        parameterChip(icon: "brain.head.profile", text: "思考：\(thinking)", accent: true)
                    }
                    .buttonStyle(CodegButtonStyle())
                    .accessibilityLabel("思考强度：\(thinking)")
                }

                if let mode = activeModeLabel, !mode.isEmpty {
                    Menu {
                        if let modes = session.modes {
                            ForEach(modes.availableModes) { item in
                                Button {
                                    Task { await session.setMode(item.id) }
                                } label: {
                                    Label(item.name, systemImage: item.id == modes.currentModeId ? "checkmark" : "circle")
                                }
                            }
                        }
                    } label: {
                        parameterChip(icon: "shield", text: mode, accent: false)
                    }
                    .buttonStyle(CodegButtonStyle())
                    .accessibilityLabel("模式：\(mode)")
                }

                // Keysmith (KS) quick switches for Grok & Codex (always reflect live server status)
                if session.isKeysmithEligible {
                    if session.isDraft {
                        let injectOn = session.keysmithStatus?.inject ?? false
                        Button {
                            let next = !injectOn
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
                            .opacity(session.keysmithStatus == nil ? 0.55 : 1.0)
                        }
                        .buttonStyle(CodegButtonStyle())
                        .disabled(session.keysmithStatus == nil || session.keysmithBusy)
                        .accessibilityLabel("KS 提示词")
                    }

                    let rewriteOn = session.keysmithStatus?.rewrite ?? false
                    Button {
                        let next = !rewriteOn
                        Task {
                            await session.toggleKeysmithRewrite(next)
                            if next {
                                await model.loadKsRules(for: session.agentType)
                            }
                        }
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
                        .opacity(session.keysmithStatus == nil ? 0.55 : 1.0)
                    }
                    .buttonStyle(CodegButtonStyle())
                    .disabled(session.keysmithStatus == nil || session.keysmithBusy)
                    .accessibilityLabel("KS 替换")
                }

                // Side Question ("旁问") & Goal ("目标") quick buttons
                if session.sideQuestionAvailable {
                    Button {
                        showBtwSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "questionmark.circle")
                                .font(.system(size: 13))
                            Text("旁问")
                                .font(CodegTheme.caption.weight(.medium))
                        }
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 9)
                        .frame(height: 30)
                        .background(palette.elevated, in: Capsule())
                        .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))
                    }
                    .buttonStyle(CodegButtonStyle())
                    .accessibilityLabel("旁问")
                }

                if session.agentType == "grok" || session.availableCommands.contains(where: { $0.name.lowercased().contains("goal") }) {
                    Button {
                        showGoalSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "scope")
                                .font(.system(size: 13))
                            Text("目标")
                                .font(CodegTheme.caption.weight(.medium))
                        }
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 9)
                        .frame(height: 30)
                        .background(palette.elevated, in: Capsule())
                        .overlay(Capsule().stroke(palette.border, lineWidth: 0.5))
                    }
                    .buttonStyle(CodegButtonStyle())
                    .accessibilityLabel("目标")
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private var activeSlashMatch: ActiveSlashMatch? {
        MentionParser.activeSlash(
            in: text,
            cursorUTF16: cursorUTF16,
            allowDollarTrigger: session.agentType.lowercased() == "codex",
            knownInvocations: knownInvocations
        )
    }

    private func handleSlashSelection(_ cmd: AvailableCommandInfo) {
        let allowDollar = session.agentType.lowercased() == "codex"
        let isSkillItem = cmd.skill || cmd.name.hasPrefix("$")
        if let spec = SlashCommandCatalog.formSpec(
            forCommand: cmd.name,
            agentType: session.agentType,
            isSkill: isSkillItem
        ) {
            // Remove the live `/query` token cleanly before opening the parameter form.
            let cleared = MentionParser.replacingActiveSlash(
                in: text,
                cursorUTF16: cursorUTF16,
                allowDollarTrigger: allowDollar,
                knownInvocations: knownInvocations,
                with: ""
            )
            text = cleared.text
            cursorUTF16 = cleared.cursorUTF16
            desiredCursorUTF16 = cleared.cursorUTF16
            desiredCursorNonce &+= 1
            isInputFocused = false
            activeCommandFormInitialValues = [:]
            activeCommandForm = spec
            return
        }
        let token = SlashCommandCatalog.normalizedToken(for: cmd.name)
        let updated = MentionParser.replacingActiveSlash(
            in: text,
            cursorUTF16: cursorUTF16,
            allowDollarTrigger: allowDollar,
            knownInvocations: knownInvocations,
            with: "\(token) "
        )
        text = updated.text
        cursorUTF16 = updated.cursorUTF16
        desiredCursorUTF16 = updated.cursorUTF16
        desiredCursorNonce &+= 1
    }

    private func dispatchBuiltInCommandPayload(_ payload: BuiltInCommandSubmitPayload) {
        isInputFocused = false
        switch payload {
        case .grokGoal(let kind, let objective, let budget):
            Task { await session.sendGoal(actionKind: kind, objective: objective, tokenBudget: budget) }
        case .grokBtw(let question):
            Task { await session.sendBtw(question: question) }
        case .promptText(let commandText):
            let trimmedCmd = commandText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedCmd.isEmpty else { return }
            Task { await session.send(text: trimmedCmd, attachments: []) }
        }
    }

    private var activeMentionQuery: String? {
        MentionParser.activeMention(in: text, cursorUTF16: cursorUTF16)?.query
    }

    private var activePreviewRules: [KsPreviewRule] {
        guard session.isKeysmithEligible else { return [] }
        return model.ksPreviewRules(for: session.agentType)
    }

    private var activeKsHits: [KsRewriteHit] {
        guard session.isKeysmithEligible else { return [] }
        let rewriteOn = session.keysmithStatus?.rewrite ?? false
        guard rewriteOn, !text.isEmpty else { return [] }
        return KeysmithRewriteEngine.findRewriteHits(in: text, rules: activePreviewRules)
    }

    private var selectedKsSpans: [KsRewriteSpan] {
        KeysmithRewriteEngine.selectedSpans(from: activeKsHits, selected: selectedKsTerms)
    }

    private func toggleKsTerm(_ term: String) {
        if selectedKsTerms.contains(term) {
            selectedKsTerms.remove(term)
        } else {
            selectedKsTerms.insert(term)
        }
        let next = selectedKsTerms
        let rules = activePreviewRules
        Task { await session.syncKeysmithSelection(selected: next, rules: rules) }
    }

    private func syncKsSelectionAfterEdit(forceSyncWhenEmptyHits: Bool = false) {
        guard session.isKeysmithEligible, session.keysmithStatus?.rewrite == true else {
            if !selectedKsTerms.isEmpty { selectedKsTerms.removeAll() }
            return
        }
        let rules = activePreviewRules
        let hits = KeysmithRewriteEngine.findRewriteHits(in: text, rules: rules)
        let next = KeysmithRewriteEngine.syncSelection(current: selectedKsTerms, hits: hits)
        if next != selectedKsTerms {
            selectedKsTerms = next
        }
        // Mirror Web message-input.tsx:1120: only touch backend skips when hits exist (or explicitly toggled on)
        // so an in-flight previous prompt's rules aren't wiped prematurely.
        if !hits.isEmpty || forceSyncWhenEmptyHits {
            Task { await session.syncKeysmithSelection(selected: next, rules: rules) }
        }
    }

    private func replaceTrailingMention(with insertion: String) {
        let updated = MentionParser.replacingActiveMention(in: text, cursorUTF16: cursorUTF16, with: insertion)
        text = updated.text
        cursorUTF16 = updated.cursorUTF16
        desiredCursorUTF16 = updated.cursorUTF16
        desiredCursorNonce &+= 1
    }

    private func absorbPendingInsertText() {
        guard let snippet = model.pendingInsertText, !snippet.isEmpty else { return }
        model.pendingInsertText = nil
        if text.isEmpty {
            text = snippet
        } else if text.hasSuffix(" ") || text.hasSuffix("\n") {
            text += snippet
        } else {
            text += " " + snippet
        }
    }

    private func absorbPendingQuoteText() {
        guard let excerpt = model.pendingQuoteText, !excerpt.isEmpty else { return }
        model.pendingQuoteText = nil
        withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.86)) {
            quotedText = excerpt
        }
        isInputFocused = true
    }

    private func nextAgentBanner(_ pick: NextPick) -> some View {
        let targetName = model.agentDisplayName(pick.agentType)
        let badge = session.nextAgentOption?.carried?.shortBadge
        return HStack(spacing: 8) {
            Button(action: onOpenModelConfig) {
                HStack(spacing: 6) {
                    DesktopAgentIcon(agent: pick.agentType, size: 14)
                        .foregroundStyle(palette.accent)
                    Text("下条切换为 \(targetName)")
                        .font(CodegTheme.caption.weight(.semibold))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                    if let badge, !badge.isEmpty {
                        Text(badge)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(palette.accentSoft, in: Capsule())
                    }
                    Spacer(minLength: 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                Task { await session.cancelNextAgentSwitch() }
            } label: {
                Text("撤回")
                    .font(CodegTheme.caption.weight(.semibold))
                    .foregroundStyle(palette.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(palette.elevated, in: Capsule())
            }
            .buttonStyle(CodegButtonStyle())
            .disabled(session.isSwitchingAgent)
            .accessibilityLabel("撤回下一条消息切换智能体")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(palette.accentSoft.opacity(0.45), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(palette.accent.opacity(0.32), lineWidth: 0.6)
        )
    }

    private func unsettledAgentBanner(_ targetAgent: String) -> some View {
        let targetName = model.agentDisplayName(targetAgent)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.warning)
                Text("上一次切往 \(targetName) 的消息状态未确认")
                    .font(CodegTheme.caption.weight(.semibold))
                    .foregroundStyle(palette.text)
            }
            HStack(spacing: 8) {
                Button("继续用 \(targetName)") {
                    Task { await session.settleUnsettledAgentSwitch(goesOn: true) }
                }
                .font(CodegTheme.micro.weight(.semibold))
                .foregroundStyle(palette.sendForeground)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(palette.accent, in: Capsule())
                .disabled(session.isSwitchingAgent)

                Button("撤回并恢复消息") {
                    Task { await session.settleUnsettledAgentSwitch(goesOn: false) }
                }
                .font(CodegTheme.micro.weight(.semibold))
                .foregroundStyle(palette.text)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(palette.elevated, in: Capsule())
                .disabled(session.isSwitchingAgent)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(palette.warning.opacity(0.45), lineWidth: 0.7)
        )
    }

    private func quotedReplyBanner(_ excerpt: String) -> some View {
        let preview = CodegPlainText.cleanSummary(excerpt, maxChars: 140)
        return HStack(alignment: .top, spacing: 8) {
            Capsule()
                .fill(palette.accent)
                .frame(width: 3)
                .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: "text.quote")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Text("引用内容")
                        .font(CodegTheme.micro.weight(.semibold))
                        .foregroundStyle(palette.accent)
                }
                Text(preview.isEmpty ? excerpt : preview)
                    .font(CodegTheme.caption)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    quotedText = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(palette.surfaceHover, in: Circle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("移除引用")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(palette.border, lineWidth: 0.6)
        )
    }

    private func composePayloadWithQuote(_ body: String) -> String {
        guard let quoted = quotedText?.trimmingCharacters(in: .whitespacesAndNewlines), !quoted.isEmpty else {
            return body
        }
        let formattedQuote = quoted
            .components(separatedBy: "\n")
            .map { "> \($0)" }
            .joined(separator: "\n")
        return body.isEmpty ? formattedQuote : "\(formattedQuote)\n\n\(body)"
    }

    private func loadMentionResourcesIfNeeded() async {
        if model.personalBots.isEmpty {
            await model.refreshPersonalBots()
        }
        guard let root = session.folderPath ?? (session.serverId == model.activeServerId ? model.draftFolder?.path : nil),
              !root.isEmpty, loadedMentionWorkspace != root else { return }
        let client = session.client
        loadedMentionWorkspace = root
        async let files = try? client.listWorkspaceFiles(path: root)
        async let commits = try? client.gitLog(path: root, limit: 30)
        let (f, c) = await (files, commits)
        if let f { cachedMentionFiles = f }
        if let c { cachedMentionCommits = c.entries }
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

    private var thinkingOption: SessionConfigOptionInfo? {
        session.configOptions.first(where: \.isThinkingOption)
            ?? model.agentOptionsByType[session.agentType]?.configOptions.first(where: \.isThinkingOption)
    }

    @ViewBuilder
    private func configMenuItems(_ option: SessionConfigOptionInfo) -> some View {
        if case .select(let info) = option.kind {
            ForEach(info.allOptions) { item in
                Button {
                    if session.isDraft { model.draftConfigValues[option.id] = item.value }
                    Task { await session.setConfigOption(id: option.id, value: item.value) }
                } label: {
                    Label(item.name, systemImage: selectedConfigValue(option) == item.value ? "checkmark" : "circle")
                }
            }
        }
    }

    private func parameterChip(icon: String, text: String, accent: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 11))
            Text(text).font(CodegTheme.caption.weight(.medium)).lineLimit(1)
        }
        .foregroundStyle(accent ? palette.accent : palette.textSecondary)
        .padding(.horizontal, 10).frame(height: 30)
        .background(accent ? palette.accentSoft : palette.elevated, in: Capsule())
        .overlay(Capsule().stroke(palette.border, lineWidth: accent ? 0 : 0.5))
    }

    private func selectedConfigValue(_ option: SessionConfigOptionInfo) -> String {
        if session.isDraft, let value = model.draftConfigValues[option.id] { return value }
        if let held = session.heldConfigValues[option.id], !held.isEmpty { return held }
        if case .select(let info) = option.kind { return info.currentValue }
        return ""
    }

    private var activeThinkingLabel: String? {
        if let live = session.currentThinkingLabel, !live.isEmpty { return live }
        guard session.isDraft, let opts = model.agentOptionsByType[session.agentType],
              let opt = opts.configOptions.first(where: \.isThinkingOption) else {
            return nil
        }
        if session.agentType == model.draftAgentType,
           let chosen = model.draftConfigValues[opt.id],
           case .select(let s) = opt.kind,
           let matched = s.allOptions.first(where: { $0.value == chosen }) {
            return matched.name
        }
        return opt.currentDisplayLabel
    }

    private var activeModeLabel: String? {
        if let live = session.currentModeLabel, !live.isEmpty { return live }
        guard session.isDraft, let modes = model.agentOptionsByType[session.agentType]?.modes else {
            return nil
        }
        if session.agentType == model.draftAgentType,
           let cur = model.draftModeId,
           let matched = modes.availableModes.first(where: { $0.id == cur }) {
            return matched.name
        }
        return modes.availableModes.first(where: { $0.id == modes.currentModeId })?.name ?? modes.currentModeId
    }

    @ViewBuilder
    private var trailingButtons: some View {
        if speechRevision == voiceUI.speechFinalRevisionToken && voiceUI.isPolishingSpeech && !trimmedSpeechText.isEmpty {
            ProgressView()
                .controlSize(.mini)
                .tint(palette.accent)
                .frame(width: 36, height: 36)
                .background(palette.accentSoft, in: Circle())
                .accessibilityLabel("正在精炼语音文字")
                .transition(.scale(scale: 0.85).combined(with: .opacity))
        } else if let swap = speechSwap {
            Button {
                morphTask?.cancel()
                morphHighlightIndex = nil
                morphDimmedSuffixCount = 0
                text = swap.replacement
            } label: {
                Image(systemName: swap.restore ? "arrow.uturn.backward" : "sparkles")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .frame(width: 36, height: 36)
                    .background(palette.accentSoft, in: Circle())
                    .overlay(Circle().stroke(palette.accent.opacity(0.45), lineWidth: 0.8))
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel(swap.restore ? "还原语音原文" : "替换为精炼后的语音文字")
            .transition(.scale(scale: 0.85).combined(with: .opacity))
        }

        if model.isSpeechInputAvailable || voiceUI.isRecording {
            VoiceWaveformButton(isRecording: voiceUI.isRecording, action: toggleMic)
        }

        if session.isPrompting {
            if canInterject {
                Button(action: sendInterjection) {
                    Image(systemName: session.agentType == "antigravity" ? "bolt.fill" : "paperplane.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.sendForeground)
                        .frame(width: 36, height: 36)
                        .background(palette.accent, in: Circle())
                }
                .buttonStyle(CodegButtonStyle())
                .accessibilityLabel(session.feedbackUsesNote ? "发送备注" : "插话发送")
                .transition(.scale(scale: 0.85).combined(with: .opacity))
            }

            Button {
                Task { await session.cancel() }
            } label: {
                Group {
                    if session.isCancelling {
                        ProgressView()
                            .tint(.white)
                            .controlSize(.small)
                    } else {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 36, height: 36)
                .background(palette.destructive.opacity(session.isCancelling ? 0.72 : 1), in: Circle())
            }
            .buttonStyle(CodegButtonStyle())
            .disabled(session.isCancelling)
            .accessibilityLabel(session.isCancelling ? "正在停止生成" : "停止生成")
        } else {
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

    @ViewBuilder
    private func compactAttachmentPill(_ item: PromptAttachment) -> some View {
        HStack(spacing: 5) {
            if item.isImage, let data = item.previewData, let thumb = UIImage(data: data) {
                DraftPhotoButton(id: item.id, radius: 6) { origin in
                    previewAttachment = DraftPhotoSelection(id: item.id, origin: origin)
                } label: {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 24, height: 24)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .accessibilityLabel("预览图片 \(item.name)")
            } else {
                Image(systemName: item.isImage ? "photo" : "doc.text")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.accent)
            }
            Text(item.name)
                .font(CodegTheme.micro.weight(.medium))
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: 72, alignment: .leading)
            Button {
                attachments.removeAll { $0.id == item.id }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(palette.textTertiary)
                    .frame(width: 18, height: 18)
                    .background(palette.surfaceHover, in: Circle())
            }
            .buttonStyle(CodegButtonStyle())
            .accessibilityLabel("移除附件 \(item.name)")
        }
        .padding(.leading, 4)
        .padding(.trailing, 5)
        .frame(height: 30)
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(palette.border, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private func attachmentCard(_ item: PromptAttachment) -> some View {
        if item.isImage, let data = item.previewData, let thumb = UIImage(data: data) {
            ZStack(alignment: .topTrailing) {
                DraftPhotoButton(id: item.id, radius: 12) { origin in
                    previewAttachment = DraftPhotoSelection(id: item.id, origin: origin)
                } label: {
                    ZStack(alignment: .bottomTrailing) {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(palette.borderStrong, lineWidth: 0.6)
                            )

                        Image(systemName: "pencil")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(Color.black.opacity(0.65), in: Circle())
                            .padding(4)
                    }
                }
                .accessibilityLabel("预览或编辑图片 \(item.name)")

                Button {
                    attachments.removeAll { $0.id == item.id }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 18, height: 18)
                        .background(Color.black.opacity(0.72), in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 0.5))
                }
                .buttonStyle(CodegButtonStyle())
                .accessibilityLabel("移除附件 \(item.name)")
                .offset(x: 4, y: -4)
            }
            .padding(.top, 4)
            .padding(.trailing, 4)
        } else {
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
                .accessibilityLabel("移除附件 \(item.name)")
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
    }

    private func replaceEditedAttachment(_ original: PromptAttachment, with editedImage: UIImage) {
        guard let data = editedImage.jpegData(compressionQuality: 0.9) else { return }
        let baseName = (original.name as NSString).deletingPathExtension
        let newName = "\(baseName)-edited.jpg"
        Task {
            uploadCount += 1
            defer { uploadCount -= 1 }
            if let uploaded = await model.uploadAttachment(serverID: session.serverId, data: data, fileName: newName, mimeType: "image/jpeg") {
                if let idx = attachments.firstIndex(where: { $0.id == original.id }) {
                    attachments[idx] = PromptAttachment(id: original.id, name: uploaded.name,
                        mimeType: uploaded.mimeType, path: uploaded.path, isImage: uploaded.isImage, previewData: uploaded.previewData)
                }
            }
        }
    }

    private var fieldPrompt: String {
        if !session.isConnected { return "正在连接…" }
        if uploadCount > 0 { return "正在上传附件…" }
        if session.isPrompting { return "输入内容可实时插话…" }
        return "发消息…"
    }

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSend: Bool {
        session.isConnected && uploadCount == 0 && !session.isPrompting && (!trimmed.isEmpty || !attachments.isEmpty || quotedText != nil)
    }

    private var canInterject: Bool {
        session.isConnected && !session.isCompacting && uploadCount == 0 && session.isPrompting && (!trimmed.isEmpty || !attachments.isEmpty || quotedText != nil)
    }

    private func absorbPendingAttachments() {
        guard loadedDraftKey == draftKey else { return }
        for share in model.consumeShares(server: session.serverId, session: session.conversationId.map(String.init)) {
            attachments.append(contentsOf: share.files)
            if !share.text.isEmpty { text = text.isEmpty ? share.text : text + "\n" + share.text }
        }
    }

    private var draftKey: String {
        let sid = session.serverId.uuidString
        if let cid = session.conversationId {
            return "conv:\(sid):\(cid)"
        }
        return "draft:\(sid):\(session.agentType):\(session.folderId ?? 0)"
    }

    private func syncDraftForCurrentKey() {
        let targetKey = draftKey
        if let prev = loadedDraftKey, prev != targetKey {
            model.saveDraft(
                ComposerWindowDraft(text: text, quotedText: quotedText, attachments: attachments),
                forKey: prev
            )
        }
        if loadedDraftKey != targetKey {
            loadedDraftKey = targetKey
            let restored = model.loadDraft(forKey: targetKey)
            text = restored.text
            quotedText = restored.quotedText
            attachments = restored.attachments
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-testAttachments") {
                let image = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 240)).image { ctx in
                    UIColor.systemOrange.setFill()
                    ctx.fill(CGRect(x: 0, y: 0, width: 180, height: 240))
                }
                attachments = (1...12).map { PromptAttachment(name: "image-\($0).jpg", mimeType: "image/jpeg",
                    path: "fixture-\($0)", isImage: true, previewData: image.jpegData(compressionQuality: 0.8)) }
                attachments.insert(PromptAttachment(name: "notes.txt", mimeType: "text/plain", path: "notes", isImage: false), at: 1)
            }
            #endif
        }
    }

    private func persistCurrentDraft() {
        guard let key = loadedDraftKey, key == draftKey else { return }
        model.saveDraft(
            ComposerWindowDraft(text: text, quotedText: quotedText, attachments: attachments),
            forKey: key
        )
    }

    private func handlePendingComposerAction() {
        guard let action = model.consumePendingComposerAction() else { return }
        if action == "compose" {
            isInputFocused = true
        } else if action == "voice" {
            Task { @MainActor in
                // Yield briefly and wait if speech config is still loading after background/Dynamic Island wake.
                for attempt in 0..<8 {
                    let delay: UInt64 = attempt == 0 ? 180_000_000 : 150_000_000
                    try? await Task.sleep(nanoseconds: delay)
                    if voiceUI.isRecording { return }
                    if model.isSpeechInputAvailable {
                        toggleMic()
                        return
                    }
                }
            }
        }
    }

    private func uploadPastedPayloads(_ payloads: [PastedPayload]) {
        guard !payloads.isEmpty else { return }
        Task {
            for payload in payloads {
                if Task.isCancelled { return }
                uploadCount += 1
                defer { uploadCount -= 1 }
                if let att = await model.uploadAttachment(
                    serverID: session.serverId,
                    data: payload.data,
                    fileName: payload.fileName,
                    mimeType: payload.mimeType
                ) {
                    attachments.append(att)
                }
            }
        }
    }

    private var activeDimmedSuffixCount: Int {
        if morphDimmedSuffixCount > 0 { return morphDimmedSuffixCount }
        if applySpeech && voiceUI.isSpeechDraftUnrevised {
            return max(0, text.count - speechBase.count)
        }
        return 0
    }

    private var trimmedSpeechText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var speechSwap: SpeechSwap? {
        guard speechRevision == voiceUI.speechFinalRevisionToken else { return nil }
        return SpeechSwap(text: text, prefix: speechBase, original: voiceUI.speechTranscript,
                          polished: voiceUI.polishedSpeechCandidate)
    }

    private func runCharacterMorph(from oldTail: String, to newTail: String, prefix: String) {
        morphTask?.cancel()
        morphTask = nil
        if reduceMotion || newTail.isEmpty {
            text = prefix + newTail
            morphDimmedSuffixCount = 0
            morphHighlightIndex = nil
            return
        }
        let targetChars = Array(newTail)
        let oldChars = Array(oldTail)
        let total = targetChars.count
        let stepSize = max(1, total / 24)
        morphTask = Task { @MainActor in
            var revealed = 0
            while revealed < total {
                if Task.isCancelled { return }
                revealed = min(total, revealed + stepSize)
                let committedPart = String(targetChars[0..<revealed])
                let remainingDraft = revealed < oldChars.count ? String(oldChars[revealed..<oldChars.count]) : ""
                text = prefix + committedPart + remainingDraft
                morphDimmedSuffixCount = remainingDraft.count
                morphHighlightIndex = prefix.count + revealed - 1
                try? await Task.sleep(nanoseconds: 22_000_000)
            }
            if !Task.isCancelled {
                text = prefix + newTail
                morphDimmedSuffixCount = 0
                morphHighlightIndex = nil
            }
        }
    }

    private func toggleMic() {
        morphTask?.cancel()
        morphTask = nil
        morphDimmedSuffixCount = 0
        morphHighlightIndex = nil
        if voiceUI.isRecording {
            model.stopSpeech()
        } else {
            speechRevision = nil
            speechBase = text.isEmpty ? "" : (text.hasSuffix(" ") || text.hasSuffix("\n") ? text : text + " ")
            speechLiveDraftTail = ""
            applySpeech = true
            model.startSpeech(sessionId: session.conversationId.map(String.init), before: speechBase)
        }
    }

    private func send() {
        guard canSend else { return }
        if attachments.isEmpty && quotedText == nil {
            if case .openForm(let spec, let initialValues) = SlashCommandCatalog.interceptBeforeSend(
                rawText: trimmed,
                agentType: session.agentType,
                availableCommands: effectiveAvailableCommands
            ) {
                text = ""
                cursorUTF16 = nil
                isInputFocused = false
                model.clearDraft(forKey: draftKey)
                activeCommandFormInitialValues = initialValues
                activeCommandForm = spec
                return
            }
        }
        applySpeech = false
        if voiceUI.isRecording { model.stopSpeech() }
        morphTask?.cancel()
        speechRevision = nil
        model.clearPolishedSpeechCandidate()
        let body = composePayloadWithQuote(trimmed)
        let files = attachments
        let ksRewriteOn = session.isKeysmithEligible && (session.keysmithStatus?.rewrite ?? false)
        let ksSelected = ksRewriteOn ? selectedKsTerms : []
        let ksRules = ksRewriteOn ? activePreviewRules : []
        let ksSpans = ksRewriteOn
            ? KeysmithRewriteEngine.spansForSentText(body, rules: ksRules, selected: ksSelected)
            : nil
        text = ""
        selectedKsTerms.removeAll()
        inspectedKsSpan = nil
        cursorUTF16 = nil
        quotedText = nil
        attachments = []
        speechBase = ""
        isInputFocused = false
        model.clearDraft(forKey: draftKey)
        Task {
            await session.send(
                text: body,
                attachments: files,
                ksSelectedTerms: ksSelected,
                ksRules: ksRules,
                ksOptimisticSpans: ksSpans
            )
        }
    }

    private func sendInterjection() {
        guard canInterject else { return }
        applySpeech = false
        if voiceUI.isRecording { model.stopSpeech() }
        morphTask?.cancel()
        speechRevision = nil
        model.clearPolishedSpeechCandidate()
        let body = composePayloadWithQuote(trimmed)
        let files = attachments
        let ksRewriteOn = session.isKeysmithEligible && (session.keysmithStatus?.rewrite ?? false)
        let ksSelected = ksRewriteOn ? selectedKsTerms : []
        let ksRules = ksRewriteOn ? activePreviewRules : []
        let ksSpans = ksRewriteOn
            ? KeysmithRewriteEngine.spansForSentText(body, rules: ksRules, selected: ksSelected)
            : nil
        text = ""
        selectedKsTerms.removeAll()
        inspectedKsSpan = nil
        cursorUTF16 = nil
        quotedText = nil
        attachments = []
        speechBase = ""
        isInputFocused = false
        let key = draftKey
        model.clearDraft(forKey: key)
        Task {
            let accepted = await session.sendFeedback(
                text: body,
                attachments: files,
                ksSelectedTerms: ksSelected,
                ksRules: ksRules,
                ksOptimisticSpans: ksSpans
            )
            guard !accepted, draftKey == key, text.isEmpty, attachments.isEmpty, quotedText == nil else { return }
            text = body
            attachments = files
            selectedKsTerms = ksSelected
            persistCurrentDraft()
        }
    }

    private func pasteClipboardImage() {
        guard let image = UIPasteboard.general.image,
              let data = image.jpegData(compressionQuality: 0.88) else { return }
        let name = "clipboard-\(UUID().uuidString.prefix(6)).jpg"
        Task {
            uploadCount += 1
            defer { uploadCount -= 1 }
            if let att = await model.uploadAttachment(serverID: session.serverId, data: data, fileName: name, mimeType: "image/jpeg") {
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
                if let attachment = await model.uploadAttachment(serverID: session.serverId, data: data, fileName: name, mimeType: mime) {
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
        let key = draftKey
        let server = session.serverId
        uploadCount += 1
        Task {
            defer { uploadCount -= 1 }
            for url in urls {
                guard !Task.isCancelled, key == draftKey else { return }
                if let file = await model.uploadPickedFile(url, server: server), key == draftKey {
                    attachments.append(file)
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
