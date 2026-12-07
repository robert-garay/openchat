import Foundation

/// Shown when Send cannot start. Nothing is posted and the composer is left alone.
enum SendNotice: Equatable, Sendable {
    case modelUnavailable(locked: Bool, providerName: String, modelID: String)
    case fixAPIKey(providerID: String, providerName: String)

    var title: String {
        switch self {
        case .modelUnavailable(let locked, _, _):
            locked ? "Model no longer available" : "Choose a model"
        case .fixAPIKey:
            "API key needed"
        }
    }

    var message: String {
        switch self {
        case .modelUnavailable(true, let providerName, let modelID):
            """
            This chat is locked to \(providerName) and \(modelID). \
            That model is not in the current list. Your draft is still in the composer, \
            and this chat stays on the phone.
            """
        case .modelUnavailable(false, _, _):
            "The selected provider or model isn't available. Your draft is still in the composer."
        case .fixAPIKey(_, let providerName):
            "Add an API key for \(providerName) before sending. Your draft is still in the composer."
        }
    }

    var actionTitle: String {
        switch self {
        case .modelUnavailable(true, _, _):
            "Choose a replacement"
        case .modelUnavailable(false, _, _):
            "Choose a model"
        case .fixAPIKey:
            "Fix API key"
        }
    }
}

/// Decides whether Send may post. Does not mutate the chat.
enum SendPreflight {
    struct Input: Equatable {
        var hasContent: Bool
        var isStreaming: Bool
        var hasImages: Bool
        var hasDocuments: Bool
        var supportsVision: Bool
        var supportsFiles: Bool
        var providerFound: Bool
        var providerID: String
        var providerName: String
        var modelID: String
        var modelFound: Bool
        var requiresAPIKey: Bool
        var hasAPIKey: Bool
        /// GEN-29 sets this from the chat. Unlocked chats pass false.
        var isModelLocked: Bool
    }

    enum Result: Equatable {
        case ignore
        case capability(String)
        case blocked(SendNotice)
        case proceed
    }

    static func evaluate(_ input: Input) -> Result {
        guard input.hasContent, !input.isStreaming else { return .ignore }
        guard input.providerFound, input.modelFound else {
            return .blocked(.modelUnavailable(
                locked: input.isModelLocked,
                providerName: input.providerName,
                modelID: input.modelID
            ))
        }
        if input.requiresAPIKey, !input.hasAPIKey {
            return .blocked(.fixAPIKey(providerID: input.providerID, providerName: input.providerName))
        }
        if input.hasImages, !input.supportsVision {
            return .capability(ChatServiceError.modelLacksVision.localizedDescription)
        }
        if input.hasDocuments, !input.supportsFiles {
            return .capability(ChatServiceError.modelLacksFiles.localizedDescription)
        }
        return .proceed
    }
}

/// Whether a failed exchange can be put back in the composer in one tap.
enum FailedDraftRestore {
    struct Turn: Equatable {
        var isUser: Bool
        var hasError: Bool
    }

    static func canRestore(turns: [Turn], composerIsEmpty: Bool) -> Bool {
        guard composerIsEmpty, turns.count >= 2 else { return false }
        let assistant = turns[turns.count - 1]
        let user = turns[turns.count - 2]
        return !assistant.isUser && assistant.hasError && user.isUser
    }
}
