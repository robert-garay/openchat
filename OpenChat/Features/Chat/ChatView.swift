import SwiftUI
import SwiftData

struct ChatView: View {
    let conversation: Conversation
    var onToggleTemporary: (() -> Void)?
    var onShowHistory: (() -> Void)?
    var isHistoryDrawerOpen: Bool = false

    @Environment(\.modelContext) private var modelContext
    @Environment(ProviderStore.self) private var providerStore
    @Environment(WebSearchStore.self) private var webSearchStore
    @Environment(RulesStore.self) private var rulesStore
    @Environment(MemoryStore.self) private var memoryStore
    @Environment(SkillsStore.self) private var skillsStore
    @Environment(VoiceModeStore.self) private var voiceModeStore
    @Query(sort: \Skill.name) private var skills: [Skill]
    @State private var viewModel: ChatViewModel?
    @State private var showingModelPicker = false
    @State private var fixingProvider: ConfiguredProvider?
    @State private var showingNewSkill = false
    @State private var showingVoiceMode = false
    /// Shared with the message list so Send re-attaches follow-to-bottom.
    @State private var stickToBottom = true

    var body: some View {
        VStack(spacing: 0) {
            if conversation.isTemporary {
                TemporaryChatBanner()
            }

            if let viewModel {
                ZStack {
                    ChatMessageListView(
                        conversation: conversation,
                        viewModel: viewModel,
                        stickToBottom: $stickToBottom,
                        onFixAPIKey: { providerID in
                            if let provider = providerStore.provider(withID: providerID) {
                                fixingProvider = provider
                            } else {
                                showingModelPicker = true
                            }
                        },
                        onChooseModel: { showingModelPicker = true }
                    )

                    if conversation.messages.isEmpty {
                        WelcomeOverlay()
                    }
                }

                ChatComposerHost(
                    viewModel: viewModel,
                    skills: skillsStore.isEnabled ? SkillResolver.withBuiltIns(skills.map(SkillMatchable.init(skill:))) : [],
                    hasChatRules: !conversation.rules.isEmpty
                        || !conversation.systemPrompt
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .isEmpty,
                    canUseChatRules: rulesStore.useChatRules,
                    conversation: conversation,
                    isFocused: Binding(
                        get: { !isHistoryDrawerOpen },
                        set: { _ in }
                    ),
                    canUseVoiceMode: viewModel.canUseVoiceMode,
                    onStartVoiceMode: { showingVoiceMode = true },
                    onSend: {
                        stickToBottom = true
                        viewModel.send()
                    }
                )
            }
        }
        .fullScreenCover(isPresented: $showingVoiceMode) {
            VoiceModeView(
                conversation: conversation,
                modelContext: modelContext,
                providerStore: providerStore,
                webSearchStore: webSearchStore,
                skillsStore: skillsStore,
                rulesStore: rulesStore,
                memoryStore: memoryStore,
                model: voiceModeStore.modelID,
                voice: voiceModeStore.voice.rawValue
            )
        }
        .navigationTitle(conversation.isTemporary ? "Temporary Chat" : conversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    Haptics.light()
                    onShowHistory?()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .background(Color(.secondarySystemBackground), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Chat history")
            }

            ToolbarItem(placement: .principal) {
                if let viewModel {
                    Button {
                        Haptics.light()
                        showingModelPicker = true
                    } label: {
                        HStack(spacing: 4) {
                            if let provider = viewModel.currentProvider {
                                ProviderLogoView(
                                    logoAssetName: provider.logoAssetName,
                                    symbolName: provider.symbolName,
                                    tint: Color(hex: provider.tint),
                                    size: 16,
                                    cornerRadius: 4
                                )
                            }
                            if conversation.isModelLocked {
                                Image(systemName: "lock.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel("Locked")
                            }
                            Text(viewModel.currentModel?.displayName ?? "Choose Model")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: conversation.messages.isEmpty ? 180 : 240)
                            ModelCapabilitySigns(
                                capabilities: viewModel.currentModel?.capabilities ?? [],
                                limit: 3
                            )
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(.primary)
                    }
                    .accessibilityLabel(
                        conversation.isModelLocked
                            ? "Model locked: \(viewModel.currentModel?.displayName ?? conversation.modelID)"
                            : "Model: \(viewModel.currentModel?.displayName ?? "Choose Model")"
                    )
                    .accessibilityHint("Opens the model picker")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if conversation.messages.isEmpty || conversation.isTemporary {
                    Button {
                        Haptics.light()
                        onToggleTemporary?()
                    } label: {
                        Image(systemName: conversation.isTemporary ? "eye.slash.fill" : "eye.slash")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(conversation.isTemporary ? Color.accentColor : Color.primary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(conversation.isTemporary ? "Exit temporary chat" : "Temporary chat")
                    .accessibilityAddTraits(conversation.isTemporary ? .isSelected : AccessibilityTraits())
                }
            }
        }
        .toolbar(isHistoryDrawerOpen ? .hidden : .visible, for: .navigationBar)
        .onChange(of: isHistoryDrawerOpen) { _, isOpen in
            if isOpen {
                #if canImport(UIKit)
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                #endif
            }
        }
        .sheet(isPresented: $showingModelPicker) {
            modelPickerSheet
        }
        .sheet(isPresented: $showingNewSkill) {
            SkillEditorView(skill: nil, createdFromChatID: conversation.id)
        }
        .alert(
            "Images not supported",
            isPresented: Binding(
                get: { viewModel?.capabilityWarning != nil },
                set: { if !$0 { viewModel?.dismissCapabilityWarning() } }
            )
        ) {
            if viewModel?.canOfferVisionOverride == true {
                Button("Allow images for this model") {
                    viewModel?.enableVisionForCurrentModel()
                }
            }
            Button("OK", role: .cancel) {
                viewModel?.dismissCapabilityWarning()
            }
        } message: {
            Text(viewModel?.capabilityWarning ?? "")
        }
        .alert(
            "Switch model?",
            isPresented: Binding(
                get: { viewModel?.pendingModelSwitch != nil },
                set: { if !$0 { viewModel?.cancelPendingModelSwitch() } }
            )
        ) {
            Button("Cancel", role: .cancel) {
                viewModel?.cancelPendingModelSwitch()
            }
            Button("Switch") {
                viewModel?.confirmPendingModelSwitch()
            }
        } message: {
            Text(viewModel?.pendingModelSwitch?.message ?? "")
        }
        .modifier(SendNoticeModifier(
            notice: viewModel?.sendNotice,
            onDismiss: { viewModel?.dismissSendNotice() },
            onFixAPIKey: { providerID in
                fixingProvider = providerStore.provider(withID: providerID)
                if fixingProvider == nil {
                    showingModelPicker = true
                }
            },
            onChooseModel: { showingModelPicker = true }
        ))
        .sheet(item: $fixingProvider) { provider in
            NavigationStack {
                ProviderDetailView(provider: provider)
            }
        }
        .overlay(alignment: .top) {
            if let viewModel, let message = viewModel.compactStatusMessage {
                CompactStatusToast(message: message)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onAppear {
                        Task {
                            try? await Task.sleep(for: .seconds(2.5))
                            viewModel.dismissCompactStatus()
                        }
                    }
            }
        }
        .animation(Theme.springFast, value: viewModel?.compactStatusMessage)
        .fullScreenCover(item: Binding(
            get: { viewModel?.editingMessage },
            set: { if $0 == nil { viewModel?.cancelEditing() } }
        )) { message in
            if let viewModel {
                EditMessageView(
                    message: message,
                    supportsVision: viewModel.supportsVision,
                    modelDisplayName: viewModel.currentModel?.displayName,
                    trailingMessageCount: conversation.messages(after: message).count,
                    onCancel: {
                        viewModel.cancelEditing()
                    },
                    onSave: { newText, attachments in
                        viewModel.saveEdit(message, newText: newText, attachments: attachments)
                    }
                )
            }
        }
        .task(id: conversation.id) {
            bindViewModel()
        }
        .onDisappear {
            BackgroundGenerationService.shared.clearVisibleConversationID(ifEquals: conversation.id)
        }
    }

    @ViewBuilder
    private var modelPickerSheet: some View {
        if let viewModel {
            ModelPickerSheet(
                currentProviderID: conversation.providerID,
                currentModelID: conversation.modelID,
                isModelLocked: Binding(
                    get: { conversation.isModelLocked },
                    set: { viewModel.setModelLocked($0) }
                ),
                onSelect: viewModel.selectModel
            )
        }
    }

    private func bindViewModel() {
        if viewModel == nil || viewModel?.conversation.id != conversation.id {
            viewModel = ChatViewModel(
                conversation: conversation,
                modelContext: modelContext,
                providerStore: providerStore,
                webSearchStore: webSearchStore,
                rulesStore: rulesStore,
                memoryStore: memoryStore,
                skillsStore: skillsStore,
                voiceModeStore: voiceModeStore
            )
        }
        BackgroundGenerationService.shared.setVisibleConversationID(conversation.id)
        viewModel?.markAllRead()
    }
}

// MARK: - Composer host (isolates composerText observation)

/// Owns bindings into `ChatViewModel` composer state so keystrokes do not
/// invalidate `ChatMessageListView` or the surrounding `ChatView` chrome.
private struct ChatComposerHost: View {
    @Bindable var viewModel: ChatViewModel
    let skills: [SkillMatchable]
    var hasChatRules: Bool = false
    var canUseChatRules: Bool = true
    var conversation: Conversation? = nil
    var isFocused: Binding<Bool> = .constant(false)
    var canUseVoiceMode: Bool = false
    var onStartVoiceMode: (() -> Void)? = nil
    let onSend: () -> Void

    var body: some View {
        MessageComposerView(
            text: $viewModel.composerText,
            attachments: $viewModel.pendingAttachments,
            documentAttachments: $viewModel.pendingDocumentAttachments,
            supportsVision: viewModel.supportsVision,
            supportsFiles: viewModel.supportsFiles,
            modelDisplayName: viewModel.currentModel?.displayName,
            isStreaming: viewModel.isStreaming,
            canUseWebSearch: viewModel.canUseWebSearch,
            isWebSearchArmed: viewModel.isWebSearchArmed,
            webSearchProviders: viewModel.configuredWebSearchProviders,
            selectedWebSearchProvider: viewModel.selectedWebSearchProvider,
            webSearchProviderName: viewModel.webSearchProviderName,
            webSearchLogoAssetName: viewModel.webSearchStoreActiveLogo,
            webSearchSymbolName: viewModel.webSearchStoreActiveSymbol,
            webSearchTintHex: viewModel.webSearchStoreActiveTint,
            onSelectWebSearchProvider: viewModel.selectWebSearchProvider,
            onDisableWebSearch: viewModel.disableWebSearchForChat,
            showCompactChip: viewModel.canShowCompact,
            canCompact: viewModel.canCompactConversation,
            isCompacting: viewModel.isCompacting,
            onCompact: viewModel.compactConversation,
            hasChatRules: hasChatRules,
            canUseChatRules: canUseChatRules,
            conversation: conversation,
            skills: skills,
            canUseVoiceMode: canUseVoiceMode,
            onStartVoiceMode: onStartVoiceMode,
            effortLevel: $viewModel.effortLevel,
            isReasoningEnabled: $viewModel.isReasoningEnabled,
            isFocused: isFocused,
            supportsEffort: viewModel.supportsEffort,
            supportedEffortLevels: viewModel.pickerEffortLevels,
            hasSeparateThinkingToggle: viewModel.hasSeparateThinkingToggle,
            onSetEffortLevel: viewModel.setEffortLevel,
            onSend: onSend,
            onStop: viewModel.cancelStreaming
        )
        .disabled(viewModel.editingMessageID != nil)
        // Observed here, not in `ChatView.body`, so each keystroke only
        // invalidates the composer instead of the whole chat and message list.
        .onChange(of: viewModel.composerText) { _, _ in
            viewModel.persistComposerState()
        }
        .onChange(of: viewModel.pendingAttachments) { _, _ in
            viewModel.persistComposerState()
        }
        .onChange(of: viewModel.selectedWebSearchProvider) { _, _ in
            viewModel.persistComposerState()
        }
        .onChange(of: viewModel.effortLevel) { _, _ in
            viewModel.persistComposerState()
        }
        .onChange(of: viewModel.isReasoningEnabled) { _, _ in
            viewModel.persistComposerState()
        }
    }
}

// MARK: - Message list

private struct ChatMessageListView: View {
    let conversation: Conversation
    let viewModel: ChatViewModel
    @Binding var stickToBottom: Bool
    var onFixAPIKey: (String) -> Void = { _ in }
    var onChooseModel: () -> Void = {}

    /// True while the user is dragging/decelerating the message list.
    @State private var isInteractivelyScrolling = false
    @State private var followScrollTask: Task<Void, Never>?
    /// Last observed content height — used to re-pin after tall markdown lays out.
    @State private var lastContentHeight: CGFloat = 0
    /// iOS 17 scroll-position tracking for stick-to-bottom re-attach.
    @State private var viewportHeight: CGFloat = 0
    @State private var contentBottomY: CGFloat = 0

    var body: some View {
        let sortedMessages = conversation.sortedMessages
        let lastMessageID = sortedMessages.last?.id

        ScrollViewReader { proxy in
            GeometryReader { viewportGeo in
                ScrollView {
                // LazyVStack keeps large threads responsive. Scroll targets the last
                // message first so the bottom bubble materializes before the spacer pin
                // (plain scrollTo-bottom alone can leave a blank viewport).
                VStack(alignment: .leading, spacing: 18) {
                    if sortedMessages.count > 1 {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(sortedMessages.dropLast()) { message in
                                messageRow(message, lastMessageID: lastMessageID)
                                    .id(message.id)
                            }
                        }
                    }

                    // The newest message stays outside the LazyVStack. A long streamed reply is
                    // one very tall row; inside the lazy stack it inflated the estimated height
                    // of every unmaterialized row (content grew from ~130k to ~2M pt), and pinning
                    // to the bottom then landed in estimated empty space: a blank viewport after
                    // the reply finished, and "Jump to latest" stopping short.
                    if let lastMessage = sortedMessages.last {
                        messageRow(lastMessage, lastMessageID: lastMessageID)
                            .id(lastMessage.id)
                    }

                    Color.clear
                        .frame(height: 1)
                        .id(ChatScrollAnchor.bottom)
                }
                .padding(.horizontal, Theme.chatHorizontalPadding)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .background(
                    GeometryReader { geometry in
                        let frame = geometry.frame(in: .named("chatScroll"))
                        Color.clear
                            .preference(key: ChatContentHeightKey.self, value: geometry.size.height)
                            .preference(key: ChatContentBottomKey.self, value: frame.maxY)
                    }
                )
                }
                .coordinateSpace(name: "chatScroll")
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .onPreferenceChange(ChatContentHeightKey.self) { height in
                    handleContentHeightChange(height, proxy: proxy, lastMessageID: lastMessageID)
                }
                .onPreferenceChange(ChatContentBottomKey.self) { bottomY in
                    contentBottomY = bottomY
                    applyLegacyScrollStickiness()
                }
                .modifier(
                    ChatStickToBottomModifier(
                        stickToBottom: $stickToBottom,
                        isInteractivelyScrolling: $isInteractivelyScrolling
                    )
                )
                .overlay(alignment: .bottomTrailing) {
                    if !stickToBottom && !sortedMessages.isEmpty {
                        jumpToLatestButton {
                            jumpToLatest(proxy: proxy, lastMessageID: lastMessageID)
                        }
                        .padding(.trailing, 16)
                        .padding(.bottom, 12)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        .animation(Theme.springFast, value: stickToBottom)
                    }
                }
                .onChange(of: conversation.messages.count) {
                    scheduleFollowScroll(proxy: proxy, lastMessageID: lastMessageID)
                }
                .background {
                    // Streamed tokens re-run only this observer, not this whole body
                    // (sort + ForEach over every message in a long chat).
                    LastMessageContentObserver(message: sortedMessages.last) {
                        scheduleFollowScroll(proxy: proxy, lastMessageID: lastMessageID)
                    }
                }
                .onChange(of: isInteractivelyScrolling) { _, scrolling in
                    if scrolling {
                        followScrollTask?.cancel()
                        followScrollTask = nil
                    } else {
                        applyLegacyScrollStickiness()
                    }
                }
                .task(id: conversation.id) {
                    stickToBottom = true
                    isInteractivelyScrolling = false
                    lastContentHeight = 0
                    followScrollTask?.cancel()
                    // Yield so the first layout pass can size tall markdown before pinning.
                    await Task.yield()
                    scrollToBottom(proxy: proxy, animated: false, lastMessageID: lastMessageID)
                    for delay in [50, 150, 350] as [UInt64] {
                        try? await Task.sleep(for: .milliseconds(delay))
                        guard !Task.isCancelled, stickToBottom, !isInteractivelyScrolling else { return }
                        scrollToBottom(proxy: proxy, animated: false, lastMessageID: lastMessageID)
                    }
                }
                .onAppear { viewportHeight = viewportGeo.size.height }
                .onChange(of: viewportGeo.size.height) { _, height in
                    viewportHeight = height
                }
            }
        }
    }

    /// Re-attaches follow mode on iOS 17 when the user scrolls back near the bottom.
    private func applyLegacyScrollStickiness() {
        if #available(iOS 18.0, *) { return }
        guard viewportHeight > 0 else { return }
        let distanceFromBottom = contentBottomY - viewportHeight
        if distanceFromBottom <= 48 {
            stickToBottom = true
        } else if isInteractivelyScrolling, distanceFromBottom > 72 {
            stickToBottom = false
        }
    }

    private func canRestoreDraft(for message: ChatMessage) -> Bool {
        guard message.role == .user, !viewModel.isStreaming else { return false }
        let sorted = conversation.sortedMessages
        guard sorted.count >= 2 else { return false }
        let assistant = sorted[sorted.count - 1]
        let user = sorted[sorted.count - 2]
        return assistant.role == .assistant
            && assistant.errorMessage != nil
            && user.id == message.id
    }

    private func handleErrorAction(for message: ChatMessage) {
        switch message.errorAction ?? .retry {
        case .fixAPIKey:
            onFixAPIKey(message.providerID ?? conversation.providerID)
        case .chooseModel:
            onChooseModel()
        case .tryAgain, .retry:
            viewModel.regenerateLastReply()
        }
    }

    private func messageRow(_ message: ChatMessage, lastMessageID: UUID?) -> some View {
        MessageBubbleView(
            message: message,
            conversation: conversation,
            pendingMemoryProposals: viewModel.pendingMemoryProposalsByMessageID[message.id] ?? [],
            memoryActionStatus: viewModel.memoryActionStatusByMessageID[message.id],
            onConfirmMemoryProposals: {
                viewModel.confirmMemoryProposals(for: message.id)
            },
            onDismissMemoryProposals: {
                viewModel.dismissMemoryProposals(for: message.id)
            },
            pendingSkillProposals: viewModel.pendingSkillProposalsByMessageID[message.id] ?? [],
            skillActionStatus: viewModel.skillActionStatusByMessageID[message.id],
            onDismissSkillProposals: {
                viewModel.dismissSkillProposals(for: message.id)
            },
            onSkillProposalSaved: {
                viewModel.clearSkillProposalAfterReview(for: message.id)
            },
            pendingRuleProposals: viewModel.pendingRuleProposalsByMessageID[message.id] ?? [],
            ruleActionStatus: viewModel.ruleActionStatusByMessageID[message.id],
            onDismissRuleProposals: {
                viewModel.dismissRuleProposals(for: message.id)
            },
            onRuleProposalSaved: { proposalID in
                viewModel.clearRuleProposalAfterReview(for: message.id, proposalID: proposalID)
            },
            isLastMessage: message.id == lastMessageID,
            onRetry: viewModel.regenerateLastReply,
            canEdit: !viewModel.isStreaming,
            onBeginEdit: {
                viewModel.beginEditing(message)
            },
            canRestoreDraft: canRestoreDraft(for: message),
            onRestoreDraft: {
                viewModel.restoreFailedDraft()
            },
            onErrorAction: {
                handleErrorAction(for: message)
            },
            providerName: viewModel.provider(for: message)?.name
        )
    }

    private func handleContentHeightChange(
        _ height: CGFloat,
        proxy: ScrollViewProxy,
        lastMessageID: UUID?
    ) {
        // Compare with the last observed height, not the tallest ever seen: when a
        // finished reply swaps renderers the content briefly shrinks, then regrows, and
        // a high-water mark skipped those regrowth re-pins and left the view above the end.
        let grew = height > lastContentHeight + 1
        lastContentHeight = height
        guard grew else { return }
        scheduleFollowScroll(proxy: proxy, lastMessageID: lastMessageID)
    }

    private func jumpToLatest(proxy: ScrollViewProxy, lastMessageID: UUID?) {
        stickToBottom = true
        isInteractivelyScrolling = false
        Haptics.light()
        // An animated scrollTo across hundreds of lazy rows targets estimated offsets and
        // stops short; pin directly, then re-pin once the newly materialized rows lay out.
        scrollToBottom(proxy: proxy, animated: false, lastMessageID: lastMessageID)
        followScrollTask?.cancel()
        followScrollTask = Task { @MainActor in
            for delay in [50, 150, 350] as [UInt64] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, stickToBottom, !isInteractivelyScrolling else { return }
                scrollToBottom(proxy: proxy, animated: false, lastMessageID: lastMessageID)
            }
        }
    }

    private func jumpToLatestButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "chevron.down")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.primary)
                .frame(width: 36, height: 36)
                .background(.bar, in: Circle())
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        }
        .accessibilityLabel("Jump to latest message")
    }

    /// Pins to the latest content while following. Coalesces rapid stream tokens
    /// and never animates — animated scrollTo fights the user's pan gesture.
    private func scheduleFollowScroll(proxy: ScrollViewProxy, lastMessageID: UUID?) {
        guard stickToBottom, !isInteractivelyScrolling else { return }
        followScrollTask?.cancel()
        followScrollTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled, stickToBottom, !isInteractivelyScrolling else { return }
            scrollToBottom(proxy: proxy, animated: false, lastMessageID: lastMessageID)
        }
    }

    private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool, lastMessageID: UUID?) {
        let action = {
            // Force the last bubble into the lazy stack before pinning to the spacer.
            if let lastMessageID {
                proxy.scrollTo(lastMessageID, anchor: .bottom)
            }
            proxy.scrollTo(ChatScrollAnchor.bottom, anchor: .bottom)
        }
        if animated {
            withAnimation(Theme.springFast, action)
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction, action)
        }
    }
}

/// Watches only the newest message's text so streaming updates do not
/// invalidate `ChatMessageListView.body`.
private struct LastMessageContentObserver: View {
    let message: ChatMessage?
    let onChange: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: message?.content) {
                onChange()
            }
    }
}

private enum ChatScrollAnchor {
    static let bottom = "chat-bottom-anchor"
}

/// ChatGPT-style stick-to-bottom:
/// - Suppress follow for the whole user drag/deceleration so pans are not yanked
/// - Detach when the user scrolls away from the bottom
/// - Re-attach when they return near the bottom
private struct ChatStickToBottomModifier: ViewModifier {
    @Binding var stickToBottom: Bool
    @Binding var isInteractivelyScrolling: Bool

    private let attachThreshold: CGFloat = 48
    private let detachThreshold: CGFloat = 72

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollPhaseChange { _, phase in
                    switch phase {
                    case .tracking, .interacting, .decelerating:
                        isInteractivelyScrolling = true
                    default:
                        isInteractivelyScrolling = false
                    }
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentSize.height
                        - geometry.contentOffset.y
                        - geometry.containerSize.height
                } action: { _, distanceFromBottom in
                    if distanceFromBottom <= attachThreshold {
                        stickToBottom = true
                    } else if isInteractivelyScrolling, distanceFromBottom > detachThreshold {
                        stickToBottom = false
                    }
                }
        } else {
            // iOS 17: track interactive scroll for detach; re-attach is handled via
            // scroll geometry preferences in `ChatMessageListView`.
            content.simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { _ in
                        isInteractivelyScrolling = true
                    }
                    .onEnded { _ in
                        isInteractivelyScrolling = false
                    }
            )
        }
    }
}

private struct ChatContentBottomKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct ChatContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct CompactStatusToast: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
    }
}

private struct WelcomeOverlay: View {
    var body: some View {
        OpenChatLogoView(size: 72)
    }
}

private struct TemporaryChatBanner: View {
    var body: some View {
        Text("Temporary Chat")
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Theme.contentPadding)
            .padding(.vertical, 10)
            .background(.bar)
    }
}

private struct SendNoticeModifier: ViewModifier {
    let notice: SendNotice?
    let onDismiss: () -> Void
    let onFixAPIKey: (String) -> Void
    let onChooseModel: () -> Void

    func body(content: Content) -> some View {
        content.alert(
            notice?.title ?? "Can't send",
            isPresented: Binding(
                get: { notice != nil },
                set: { if !$0 { onDismiss() } }
            )
        ) {
            Button("Cancel", role: .cancel, action: onDismiss)
            Button(notice?.actionTitle ?? "OK") {
                let current = notice
                onDismiss()
                switch current {
                case .fixAPIKey(let providerID, _):
                    onFixAPIKey(providerID)
                case .modelUnavailable, .none:
                    onChooseModel()
                }
            }
        } message: {
            Text(notice?.message ?? "")
        }
    }
}
