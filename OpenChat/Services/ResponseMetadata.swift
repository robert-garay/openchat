import Foundation

/// What the provider said it used, when the response includes it.
struct ChatResponseMetadata: Equatable, Sendable {
    var model: String?
    var responseID: String?
    var requestID: String?

    var isEmpty: Bool {
        model == nil && responseID == nil && requestID == nil
    }

    init(model: String? = nil, responseID: String? = nil, requestID: String? = nil) {
        self.model = model.flatMap(Self.nonEmpty)
        self.responseID = responseID.flatMap(Self.nonEmpty)
        self.requestID = requestID.flatMap(Self.nonEmpty)
    }

    private static func nonEmpty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Request id headers used by OpenAI-compatible hosts, OpenRouter, and Anthropic.
enum ProviderRequestID {
    static func value(in response: HTTPURLResponse) -> String? {
        for name in ["x-request-id", "request-id"] {
            if let value = response.value(forHTTPHeaderField: name)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return value
            }
        }
        return nil
    }
}

/// Yields each metadata field once, the first time a response provides it.
struct ResponseMetadataAccumulator: Equatable, Sendable {
    private var sent = ChatResponseMetadata()

    mutating func fresh(_ incoming: ChatResponseMetadata) -> ChatResponseMetadata? {
        var delta = ChatResponseMetadata()
        if sent.model == nil, let model = incoming.model {
            sent.model = model
            delta.model = model
        }
        if sent.responseID == nil, let responseID = incoming.responseID {
            sent.responseID = responseID
            delta.responseID = responseID
        }
        if sent.requestID == nil, let requestID = incoming.requestID {
            sent.requestID = requestID
            delta.requestID = requestID
        }
        return delta.isEmpty ? nil : delta
    }
}

enum ReplyAttribution {
    static func mismatches(returned: String?, requested: String?) -> Bool {
        guard let returned = ChatResponseMetadata(model: returned).model,
              let requested = ChatResponseMetadata(model: requested).model else { return false }
        return returned != requested
    }

    static func durationText(_ seconds: Double) -> String {
        String(format: "%.2fs", seconds)
    }

    /// Quiet line under a reply. Uses the returned model when the provider sent one.
    static func label(returned: String?, requested: String?, seconds: Double?) -> String? {
        let name = ChatResponseMetadata(model: returned).model ?? ChatResponseMetadata(model: requested).model
        let time = seconds.map(durationText)
        if let name, let time {
            return "\(name) · \(time)"
        }
        return name ?? time
    }
}

extension ChatMessage {
    func apply(_ metadata: ChatResponseMetadata) {
        if returnedModelID == nil, let model = metadata.model {
            returnedModelID = model
        }
        if responseID == nil, let responseID = metadata.responseID {
            responseID = responseID
        }
        if requestID == nil, let requestID = metadata.requestID {
            requestID = requestID
        }
    }
}
