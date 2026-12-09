import Foundation
import SwiftData

@Model
final class Conversation {
    var id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var providerID: String
    var modelID: String
    var systemPrompt: String
    var isTemporary: Bool = false
    /// When true, auto title generation must not overwrite a user rename.
    var hasCustomTitle: Bool = false
    /// Pinned chats stay at the top of the sidebar list.
    var isPinned: Bool = false
    /// Structured summary of compacted older messages.
    var compactedSummary: String = ""
    /// Last message ID included in `compactedSummary`.
    var compactedThroughMessageID: UUID?
    /// Last web search provider used in this chat (nil means search was off).
    var lastUsedWebSearchProviderID: String?
    /// Unsent composer text saved for this chat.
    var draftMessage: String = ""
    /// JSON-encoded `[ChatImageAttachment]` for unsent composer images.
    var draftAttachmentsData: Data?
    /// Persisted raw value of `EffortLevel` for this chat. Defaults to `medium`.
    var effortLevelRawValue: String = EffortLevel.default.rawValue
    /// Pins this chat to `providerID` and the exact `modelID`.
    /// Defaults to false so existing stores pick the column up in a lightweight migration.
    var isModelLocked: Bool = false
    /// Persisted reasoning/thinking toggle. Meaningful for models/providers that
    /// expose a separate thinking on/off parameter (e.g. OpenRouter `reasoning.enabled`,
    /// DeepSeek `thinking.type`). For providers that encode "off" as an effort level
    /// (e.g. OpenAI `reasoning_effort: "none"`), this is left on and the level is set to `none`.
    var isReasoningEnabled: Bool = true

    @Relationship(deleteRule: .cascade, inverse: \ChatMessage.conversation)
    var messages: [ChatMessage] = []

    @Relationship(deleteRule: .cascade, inverse: \RuleItem.conversation)
    var rules: [RuleItem] = []

    init(
        id: UUID = UUID(),
        title: String = "New Chat",
        providerID: String,
        modelID: String,
        systemPrompt: String = "",
        isTemporary: Bool = false,
        hasCustomTitle: Bool = false,
        isPinned: Bool = false
    ) {
        self.id = id
        self.title = title
        self.createdAt = .now
        self.updatedAt = .now
        self.providerID = providerID
        self.modelID = modelID
        self.systemPrompt = systemPrompt
        self.isTemporary = isTemporary
        self.hasCustomTitle = hasCustomTitle
        self.isPinned = isPinned
    }

    var sortedMessages: [ChatMessage] {
        // Read each SwiftData-backed `createdAt` once instead of on every comparison;
        // this runs in the message list body, so it matters for long chats.
        messages
            .map { (createdAt: $0.createdAt, message: $0) }
            .sorted { $0.createdAt < $1.createdAt }
            .map(\.message)
    }

    /// Newest message by `createdAt` without allocating a full sorted copy.
    var lastMessage: ChatMessage? {
        messages.max { $0.createdAt < $1.createdAt }
    }

    var draftAttachments: [ChatImageAttachment] {
        get {
            guard let draftAttachmentsData else { return [] }
            return (try? JSONDecoder().decode([ChatImageAttachment].self, from: draftAttachmentsData)) ?? []
        }
        set {
            if newValue.isEmpty {
                draftAttachmentsData = nil
            } else {
                draftAttachmentsData = try? JSONEncoder().encode(newValue)
            }
        }
    }

    var effortLevel: EffortLevel {
        get {
            EffortLevel(rawValue: effortLevelRawValue) ?? .default
        }
        set {
            effortLevelRawValue = newValue.rawValue
        }
    }

    var hasUserMessages: Bool {
        messages.contains { $0.role == .user }
    }

    /// Messages strictly after `message` in conversation order.
    /// Empty if `message` is the last message or isn't found.
    func messages(after message: ChatMessage) -> [ChatMessage] {
        let sorted = sortedMessages
        guard let index = sorted.firstIndex(where: { $0.id == message.id }) else { return [] }
        let next = sorted.index(after: index)
        guard next < sorted.endIndex else { return [] }
        return Array(sorted[next...])
    }

    /// Toggle temporary mode on the same chat (avoids recreate/selection races).
    func toggleTemporaryMode() {
        isTemporary.toggle()
        title = isTemporary ? "Temporary Chat" : "New Chat"
        hasCustomTitle = false
        updatedAt = .now
    }

    /// Apply a user-chosen title and lock out further auto-generation.
    func rename(to newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        title = trimmed
        hasCustomTitle = true
        updatedAt = .now
    }

    func togglePinned() {
        isPinned.toggle()
    }

    /// True when the title is still a default placeholder eligible for auto-naming.
    var needsAutoTitle: Bool {
        !isTemporary && !hasCustomTitle && (title == "New Chat" || title == "Temporary Chat")
    }

    var lastMessagePreview: String {
        var newest: ChatMessage?
        for message in messages {
            let hasBody = !message.content.isEmpty || message.attachmentsData != nil
            guard hasBody else { continue }
            if let newest, message.createdAt <= newest.createdAt { continue }
            newest = message
        }
        guard let last = newest else { return "No messages yet" }
        if !last.content.isEmpty {
            return last.content
        }
        let imageCount = last.imageAttachments.count
        return imageCount == 1 ? "Photo" : "Photos"
    }

    /// True when at least one assistant message in this conversation has not been read yet.
    var hasUnreadMessages: Bool {
        messages.contains { $0.isUnread }
    }

    /// Marks every message in the conversation as read.
    func markAllRead() {
        for message in messages where message.isUnread {
            message.isUnread = false
        }
    }
}
