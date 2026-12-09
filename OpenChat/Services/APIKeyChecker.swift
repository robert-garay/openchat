import Foundation

/// Result of the cheap key check run when a provider key is saved.
enum APIKeyCheckStatus: String, Codable, Equatable, Sendable {
    case connected
    case invalidKey
    case unreachable

    var label: String {
        switch self {
        case .connected: "Connected"
        case .invalidKey: "Invalid key"
        case .unreachable: "Can't reach provider"
        }
    }

    var needsAttention: Bool {
        self != .connected
    }

    /// Maps a failed models request. The status never includes the key or the response body.
    static func classify(_ error: Error) -> APIKeyCheckStatus {
        if error is URLError || error is CancellationError {
            return .unreachable
        }
        if case ProviderModelsError.http(let status, _) = error {
            if status == 401 || status == 403 {
                return .invalidKey
            }
            return .unreachable
        }
        if case ProviderModelsError.invalidURL = error {
            return .unreachable
        }
        return .unreachable
    }
}

/// Lists models with a short timeout. Callers cancel the surrounding task to stop it.
struct APIKeyChecker: Sendable {
    var probe: @Sendable (ConfiguredProvider, String) async throws -> Void
    var timeout: Duration

    static func live(
        client: ProviderModelsClient = ProviderModelsClient(),
        timeout: Duration = .seconds(8)
    ) -> APIKeyChecker {
        APIKeyChecker(
            probe: { provider, apiKey in
                _ = try await client.fetchModels(for: provider, apiKey: apiKey)
            },
            timeout: timeout
        )
    }

    /// Succeeds immediately. Tests that save keys but are not exercising validation use this.
    static let accepting = APIKeyChecker(probe: { _, _ in }, timeout: .seconds(1))

    func check(provider: ConfiguredProvider, apiKey: String) async throws -> APIKeyCheckStatus {
        try Task.checkCancellation()
        do {
            try await withThrowingTimeout(timeout) {
                try Task.checkCancellation()
                try await self.probe(provider, apiKey)
            }
            try Task.checkCancellation()
            return .connected
        } catch is CancellationError {
            // The timeout cancels the probe, which can surface as cancellation
            // even though the caller did not cancel. A real cancel still throws.
            try Task.checkCancellation()
            return .unreachable
        } catch {
            return APIKeyCheckStatus.classify(error)
        }
    }
}

private struct TimeoutTick: Sendable {}

private func withThrowingTimeout(
    _ timeout: Duration,
    operation: @escaping @Sendable () async throws -> Void
) async throws {
    try await withThrowingTaskGroup(of: TimeoutTick.self) { group in
        group.addTask {
            try await operation()
            return TimeoutTick()
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw URLError(.timedOut)
        }
        guard try await group.next() != nil else {
            throw URLError(.timedOut)
        }
        group.cancelAll()
    }
}
