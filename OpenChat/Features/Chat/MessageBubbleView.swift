import SwiftUI
#if canImport(UIKit)
import UIKit
import Photos
#endif

struct MessageBubbleView: View {
    let message: ChatMessage
    let conversation: Conversation
    var pendingMemoryProposals: [MemoryProposal] = []
    var memoryActionStatus: String? = nil
    var onConfirmMemoryProposals: (() -> Void)? = nil
    var onDismissMemoryProposals: (() -> Void)? = nil
    var pendingSkillProposals: [SkillProposal] = []
    var skillActionStatus: String? = nil
    var onDismissSkillProposals: (() -> Void)? = nil
    var onSkillProposalSaved: (() -> Void)? = nil
    var pendingRuleProposals: [RuleProposal] = []
    var ruleActionStatus: String? = nil
    var onDismissRuleProposals: (() -> Void)? = nil
    var onRuleProposalSaved: ((UUID) -> Void)? = nil
    var isLastMessage: Bool = false
    let onRetry: () -> Void
    var canEdit: Bool = false
    var onBeginEdit: (() -> Void)? = nil
    var canRestoreDraft: Bool = false
    var onRestoreDraft: (() -> Void)? = nil
    var onErrorAction: (() -> Void)? = nil
    var providerName: String? = nil

    #if canImport(UIKit)
    @State private var previewAttachment: ChatImageAttachment?
    @State private var previewDocument: ChatDocumentAttachment?
    @State private var showingTextSelection = false
    @State private var selectionText: String = ""
    @State private var shareAttachment: ChatImageAttachment?
    #endif
    @State private var reviewingSkillProposal: SkillProposal?
    @State private var reviewingRuleProposal: RuleProposal?
    @State private var showingDetails = false

    var body: some View {
        Group {
            switch message.role {
            case .user:
                userBubble
            case .assistant:
                assistantContent
            case .system, .tool:
                EmptyView()
            }
        }
        #if canImport(UIKit)
        .fullScreenCover(item: $previewAttachment) { attachment in
            ImagePreviewView(
                attachments: ImageGallery.attachments(in: conversation.sortedMessages),
                initialID: attachment.id
            )
        }
        .fullScreenCover(item: $previewDocument) { attachment in
            DocumentPreviewView(attachment: attachment)
        }
        .sheet(isPresented: $showingTextSelection) {
            TextSelectionSheet(text: selectionText)
        }
        .sheet(item: $shareAttachment) { attachment in
            if let uiImage = DecodedImageCache.image(for: attachment) {
                ActivityShareSheet(activityItems: [uiImage])
            }
        }
        #endif
        .sheet(isPresented: $showingDetails) {
            MessageDetailsSheet(
                providerName: providerName,
                requestedModel: message.modelID,
                returnedModel: message.returnedModelID,
                responseID: message.responseID,
                requestID: message.requestID,
                duration: responseTimeLabel
            )
        }
    }

    private var userBubble: some View {
        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 8) {
                if !message.imageAttachments.isEmpty {
                    attachmentGallery(message.imageAttachments, alignment: .trailing)
                }
                if !message.documentAttachments.isEmpty {
                    documentChipRow(message.documentAttachments, alignment: .trailing)
                }
                if !message.content.isEmpty {
                    userBubbleText
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: Theme.bubbleCornerRadius, style: .continuous))
                        #if canImport(UIKit)
                        .contextMenu {
                            Button {
                                UIPasteboard.general.string = message.content
                                Haptics.light()
                            } label: {
                                Label("Copy", systemImage: "doc.on.doc")
                            }

                            if canEdit {
                                Button {
                                    onBeginEdit?()
                                } label: {
                                    Label("Edit", systemImage: "pencil")
                                }
                            }

                            Button {
                                Haptics.light()
                                selectionText = message.content
                                showingTextSelection = true
                            } label: {
                                Label("Select", systemImage: "text.cursor")
                            }
                        }
                        #endif
                }
                if canRestoreDraft {
                    Button("Edit") {
                        onRestoreDraft?()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderless)
                    .accessibilityHint("Puts this message back in the composer")
                }
            }
        }
    }

    /// Renders full markdown normally, except for an explicit `/slash-name` invocation
    /// (which is stored verbatim in `message.content`) — there, the leading token is
    /// tinted to mark it as a skill invocation, and the rest is plain text.
    @ViewBuilder
    private var userBubbleText: some View {
        if let token = leadingSlashToken {
            let remainder = String(message.content.dropFirst(token.count + 1))
            (
                Text("/\(token)")
                    .foregroundStyle(Color.yellow)
                    .fontWeight(.semibold)
                + Text(remainder)
                    .foregroundStyle(.white)
            )
            .font(.body)
            .textSelection(.enabled)
        } else {
            Text(message.content)
                .foregroundStyle(.white)
                .textSelection(.enabled)
        }
    }

    private var leadingSlashToken: String? {
        guard message.content.first == "/" else { return nil }
        let afterSlash = message.content.dropFirst()
        let tokenEnd = afterSlash.firstIndex(where: { $0 == " " || $0.isNewline }) ?? afterSlash.endIndex
        let token = afterSlash[afterSlash.startIndex..<tokenEnd]
        guard !token.isEmpty, token.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
        return String(token)
    }

    private var assistantContent: some View {
        let content = displayContent
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                if !message.imageAttachments.isEmpty {
                    attachmentGallery(message.imageAttachments, alignment: .leading)
                }
                if !message.documentAttachments.isEmpty {
                    documentChipRow(message.documentAttachments, alignment: .leading)
                }

                if message.content.isEmpty && message.isStreaming && message.imageAttachments.isEmpty {
                    TypingIndicatorView()
                        .padding(.top, 6)
                } else if !content.isEmpty {
                    AssistantMarkdownMessageView(message: message, displayContent: Self.displayContent)
                }

                #if canImport(UIKit)
                if !content.isEmpty {
                    HStack(spacing: 4) {
                        CopyChip(content: message.content)
                        if isLastMessage && !message.isStreaming {
                            RegenerateChip(action: onRetry)
                        }
                        Spacer(minLength: 4)
                        if let attributionLabel {
                            Button {
                                showingDetails = true
                            } label: {
                                Text(attributionLabel)
                                    .font(.caption)
                                    .foregroundStyle(modelMismatch ? Color.orange : Color.secondary)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Message details") { showingDetails = true }
                            }
                            .accessibilityLabel(
                                modelMismatch ? "Answered by a different model, \(attributionLabel)" : attributionLabel
                            )
                            .accessibilityHint("Shows message details")
                        }
                    }
                } else if isLastMessage && !message.isStreaming && message.errorMessage == nil {
                    RegenerateChip(action: onRetry)
                }
                #endif

                if !pendingMemoryProposals.isEmpty {
                    memoryConfirmationCard
                } else if let memoryActionStatus, !memoryActionStatus.isEmpty {
                    Text(memoryActionStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !pendingSkillProposals.isEmpty {
                    skillProposalCard
                } else if let skillActionStatus, !skillActionStatus.isEmpty {
                    Text(skillActionStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !pendingRuleProposals.isEmpty {
                    ruleProposalCard
                } else if let ruleActionStatus, !ruleActionStatus.isEmpty {
                    Text(ruleActionStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let errorMessage = message.errorMessage {
                    ChatErrorCardView(
                        cause: ChatErrorCard.displayCause(errorMessage),
                        actionTitle: (message.errorAction ?? .retry).title
                    ) {
                        if let onErrorAction {
                            onErrorAction()
                        } else {
                            onRetry()
                        }
                    }
                }
            }
            Spacer(minLength: 4)
        }
    }

    private var displayContent: String { message.displayContentForRendering() }

    nonisolated static func displayContent(_ message: ChatMessage) -> String {
        message.displayContentForRendering()
    }

    private var responseTimeLabel: String? {
        guard let seconds = message.responseTimeSeconds else { return nil }
        return ReplyAttribution.durationText(seconds)
    }

    private var attributionLabel: String? {
        ReplyAttribution.label(
            returned: message.returnedModelID,
            requested: message.modelID,
            seconds: message.responseTimeSeconds
        )
    }

    private var modelMismatch: Bool {
        ReplyAttribution.mismatches(returned: message.returnedModelID, requested: message.modelID)
    }

    private var memoryConfirmationCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Save to memory?", systemImage: "brain.head.profile")
                .font(.subheadline.weight(.semibold))
            ForEach(pendingMemoryProposals) { proposal in
                Text(proposal.content)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Save") { onConfirmMemoryProposals?() }
                    .buttonStyle(.borderedProminent)
                Button("Discard") { onDismissMemoryProposals?() }
                    .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private var skillProposalCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("New skill drafted", systemImage: "bolt.fill")
                .font(.subheadline.weight(.semibold))
            ForEach(pendingSkillProposals) { proposal in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(proposal.name)
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Text("/\(proposal.slashName)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    if !proposal.description.isEmpty {
                        Text(proposal.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Button("Review") {
                    reviewingSkillProposal = pendingSkillProposals.first
                }
                .buttonStyle(.borderedProminent)
                Button("Discard") { onDismissSkillProposals?() }
                    .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .sheet(item: $reviewingSkillProposal) { proposal in
            SkillEditorView(skill: nil, proposal: proposal, onSaved: onSkillProposalSaved)
        }
    }

    private var ruleProposalCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("New rule proposed", systemImage: "list.bullet.rectangle")
                .font(.subheadline.weight(.semibold))
            ForEach(pendingRuleProposals) { proposal in
                VStack(alignment: .leading, spacing: 2) {
                    Text(proposal.content)
                        .font(.caption)
                    Text(proposal.scope == .global ? "Every chat" : "This chat")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Review") {
                    reviewingRuleProposal = pendingRuleProposals.first
                }
                .buttonStyle(.borderedProminent)
                Button("Discard") { onDismissRuleProposals?() }
                    .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .sheet(item: $reviewingRuleProposal) { proposal in
            RuleReviewSheet(proposal: proposal, conversation: conversation, onSaved: onRuleProposalSaved)
        }
    }

    private func attachmentGallery(_ attachments: [ChatImageAttachment], alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 6) {
            ForEach(attachments) { attachment in
                #if canImport(UIKit)
                if let uiImage = DecodedImageCache.image(for: attachment) {
                    Button {
                        Haptics.light()
                        previewAttachment = attachment
                    } label: {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 260, maxHeight: 320)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Preview image")
                    .accessibilityHint("Opens full screen preview with zoom")
                    .contextMenu {
                        Button {
                            UIPasteboard.general.image = uiImage
                            Haptics.light()
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }

                        Button {
                            shareAttachment = attachment
                        } label: {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }

                        Button {
                            saveToPhotos(uiImage)
                        } label: {
                            Label("Save to Photos", systemImage: "square.and.arrow.down")
                        }

                        if message.role == .user && message.content.isEmpty && canEdit {
                            Button {
                                onBeginEdit?()
                            } label: {
                                Label("Edit", systemImage: "pencil")
                            }
                        }
                    }
                }
                #endif
            }
        }
    }

    private func documentChipRow(_ attachments: [ChatDocumentAttachment], alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 6) {
            ForEach(attachments) { attachment in
                Button {
                    Haptics.light()
                    #if canImport(UIKit)
                    previewDocument = attachment
                    #endif
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        Text(attachment.filename)
                            .font(.subheadline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(Color.primary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Preview document \(attachment.filename)")
                .accessibilityHint("Opens document preview")
            }
        }
    }

    #if canImport(UIKit)
    private func saveToPhotos(_ image: UIImage) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in Haptics.error() }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            } completionHandler: { success, _ in
                Task { @MainActor in
                    success ? Haptics.success() : Haptics.error()
                }
            }
        }
    }
    #endif
}

#if canImport(UIKit)
private struct CopyChip: View {
    let content: String

    var body: some View {
        Button {
            UIPasteboard.general.string = content
            Haptics.light()
        } label: {
            Image(systemName: "doc.on.doc")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Copy message")
    }
}

private struct RegenerateChip: View {
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.light()
            action()
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Regenerate response")
    }
}

private struct TextSelectionSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PlainTextSelectionView(text: text)
                .navigationTitle("Select Text")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

private struct PlainTextSelectionView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.text = text
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.backgroundColor = .clear
        if #available(iOS 18.1, *) {
            textView.writingToolsBehavior = .none
        }
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        textView.text = text
    }
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
