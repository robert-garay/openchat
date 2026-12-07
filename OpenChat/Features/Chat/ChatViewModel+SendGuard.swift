import Foundation

extension ChatViewModel {
    func dismissSendNotice() {
        sendNotice = nil
    }

    /// Writes the composer into the chat before returning, so a blocked send cannot drop it.
    func keepUnsentDraft() {
        conversation.draftMessage = composerText
        conversation.draftAttachments = pendingAttachments
        try? modelContext.save()
    }

    /// Puts the failed user turn back in the composer. Removes the exchange only when
    /// the assistant turn has no text, so a partial reply is not discarded.
    func restoreFailedDraft() {
        let sorted = conversation.sortedMessages
        guard sorted.count >= 2 else { return }
        let assistant = sorted[sorted.count - 1]
        let user = sorted[sorted.count - 2]
        guard assistant.role == .assistant, assistant.errorMessage != nil, user.role == .user else { return }

        let composerEmpty = composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && pendingAttachments.isEmpty
            && pendingDocumentAttachments.isEmpty
        guard composerEmpty else {
            beginEditing(user)
            return
        }

        composerText = user.content
        pendingAttachments = user.imageAttachments
        pendingDocumentAttachments = user.documentAttachments
        conversation.draftMessage = user.content
        conversation.draftAttachments = user.imageAttachments

        guard assistant.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            try? modelContext.save()
            return
        }

        modelContext.delete(assistant)
        modelContext.delete(user)
        conversation.messages.removeAll { $0.id == assistant.id || $0.id == user.id }
        conversation.updatedAt = .now
        try? modelContext.save()
    }

    func sendInput() -> SendPreflight.Input {
        let raw = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let provider = currentProvider
        let hasKey = provider.flatMap { providerStore.apiKey(for: $0) } != nil
        return SendPreflight.Input(
            hasContent: !raw.isEmpty || !pendingAttachments.isEmpty || !pendingDocumentAttachments.isEmpty,
            isStreaming: isStreaming,
            hasImages: !pendingAttachments.isEmpty,
            hasDocuments: !pendingDocumentAttachments.isEmpty,
            supportsVision: supportsVision,
            supportsFiles: supportsFiles,
            providerFound: provider != nil,
            providerID: provider?.id ?? conversation.providerID,
            providerName: provider?.name ?? "the selected provider",
            modelID: conversation.modelID,
            modelFound: currentModel != nil,
            requiresAPIKey: provider?.requiresAPIKey ?? false,
            hasAPIKey: hasKey,
            isModelLocked: conversation.isModelLocked
        )
    }

    /// Provider, model, and key, ignoring whatever is in the composer.
    func modelAvailabilityNotice() -> SendNotice? {
        var input = sendInput()
        input.hasContent = true
        input.isStreaming = false
        input.hasImages = false
        input.hasDocuments = false
        guard case .blocked(let notice) = SendPreflight.evaluate(input) else { return nil }
        return notice
    }

    func setModelLocked(_ locked: Bool) {
        guard conversation.isModelLocked != locked else { return }
        conversation.isModelLocked = locked
        conversation.updatedAt = .now
        try? modelContext.save()
    }
}
