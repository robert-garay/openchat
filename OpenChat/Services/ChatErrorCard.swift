import Foundation

/// The single fix offered on a failed assistant turn.
enum ChatErrorAction: String, Codable, Equatable, Sendable {
    case fixAPIKey
    case chooseModel
    case tryAgain
    case retry

    var title: String {
        switch self {
        case .fixAPIKey: "Fix API key"
        case .chooseModel: "Choose a model"
        case .tryAgain: "Try again"
        case .retry: "Retry"
        }
    }
}

/// One-line cause plus one action. The raw provider body is never shown.
struct ChatErrorCard: Equatable, Sendable {
    var cause: String
    var action: ChatErrorAction

    static func classify(_ error: Error) -> ChatErrorCard {
        if let service = error as? ChatServiceError {
            return classify(service)
        }
        if error is URLError {
            return ChatErrorCard(cause: "The provider couldn't be reached.", action: .retry)
        }
        return ChatErrorCard(cause: "The provider couldn't be reached.", action: .retry)
    }

    static func classify(_ error: ChatServiceError) -> ChatErrorCard {
        switch error {
        case .missingAPIKey:
            return ChatErrorCard(cause: "This provider needs an API key.", action: .fixAPIKey)
        case .providerOrModelNotFound:
            return ChatErrorCard(cause: "That model isn't available.", action: .chooseModel)
        case .http(let status, let body):
            return classifyHTTP(status: status, body: body)
        case .timedOut, .connectionDropped:
            return ChatErrorCard(cause: "The provider couldn't be reached.", action: .retry)
        case .invalidURL:
            return ChatErrorCard(cause: "The provider's address is invalid.", action: .chooseModel)
        case .decoding:
            return ChatErrorCard(cause: "The response couldn't be read.", action: .retry)
        case .cancelled:
            return ChatErrorCard(cause: "The request was cancelled.", action: .retry)
        case .modelLacksVision:
            return ChatErrorCard(cause: "This model can't process images.", action: .chooseModel)
        case .modelLacksFiles:
            return ChatErrorCard(cause: "This model can't process documents.", action: .chooseModel)
        case .serviceNotConfigured:
            return ChatErrorCard(cause: "Sending isn't available right now.", action: .retry)
        case .localInferenceUnavailable:
            return ChatErrorCard(cause: "On-device inference isn't available.", action: .retry)
        }
    }

    static func classifyHTTP(status: Int, body: String) -> ChatErrorCard {
        if status == 401 || status == 403 {
            return ChatErrorCard(cause: "The API key was rejected.", action: .fixAPIKey)
        }
        if isModelMissing(status: status, body: body) {
            return ChatErrorCard(cause: "That model isn't available.", action: .chooseModel)
        }
        if status == 429 {
            return ChatErrorCard(cause: "The provider is rate limiting requests.", action: .tryAgain)
        }
        if status == 408 || (500...599).contains(status) {
            return ChatErrorCard(cause: "The provider couldn't be reached.", action: .retry)
        }
        return ChatErrorCard(cause: "The provider rejected the request.", action: .retry)
    }

    static func isModelMissing(status: Int, body: String) -> Bool {
        if status == 404 { return true }
        let lowered = body.lowercased()
        if lowered.contains("model_not_found") || lowered.contains("no such model") {
            return true
        }
        if lowered.contains("not_found_error"), lowered.contains("model") {
            return true
        }
        let mentionsModel = lowered.contains("model")
        let missing = lowered.contains("does not exist")
            || lowered.contains("doesn't exist")
            || lowered.contains("not found")
        return mentionsModel && missing
    }

    /// One line for errors stored before classification existed.
    static func displayCause(_ stored: String) -> String {
        let line = stored.split(whereSeparator: \.isNewline).first.map(String.init) ?? stored
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 160 else { return trimmed }
        return String(trimmed.prefix(157)) + "..."
    }
}

extension ChatMessage {
    func record(_ card: ChatErrorCard) {
        errorMessage = card.cause
        errorAction = card.action
    }
}
