import Foundation
import Observation

/// Masks an API key for display, keeping a short prefix and suffix so the
/// user can recognize which key is configured without revealing the secret.
enum APIKeyRedaction {
    static func redacted(_ key: String) -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        // Short keys would leak too much if any characters stayed visible.
        guard trimmed.count > 8 else {
            return String(repeating: "•", count: 8)
        }
        let prefix = String(trimmed.prefix(3))
        let suffix = String(trimmed.suffix(4))
        return prefix + String(repeating: "•", count: 8) + suffix
    }
}

/// Owns the list of providers the user has configured and their API keys.
/// Non-secret provider metadata is persisted as JSON in `UserDefaults`;
/// API keys live in the Keychain via `KeychainStore`.
@MainActor
@Observable
final class ProviderStore {
    private(set) var providers: [ConfiguredProvider] = []
    private(set) var openRouterModels: [OpenRouterCatalogModel] = []
    private(set) var isLoadingOpenRouterModels = false
    private(set) var openRouterModelsError: String?
    /// Live catalogs for non-OpenRouter providers, keyed by provider id.
    // Internal setter so tests can seed live catalogs via @testable import.
    internal(set) var liveModelsByProviderID: [String: [AIModel]] = [:]
    private(set) var loadingModelProviderIDs: Set<String> = []
    private(set) var liveModelErrors: [String: String] = [:]
    /// Cached account balances for providers that expose them.
    private(set) var balances: [String: ProviderBalanceClient.Balance] = [:]
    private(set) var balanceErrors: [String: String] = [:]
    private(set) var loadingBalanceProviderIDs: Set<String> = Set()

    private let defaultsKey = "com.openchat.configuredProviders"
    private let openRouterCacheKey = "com.openchat.openRouterModelsCache"
    private let openRouterCacheDateKey = "com.openchat.openRouterModelsCacheDate"
    private let liveModelsCacheKeyPrefix = "com.openchat.liveModels."
    private let liveModelsCacheDateKeyPrefix = "com.openchat.liveModelsDate."
    private let modelUsageCountsKey = "com.openchat.modelUsageCounts"
    private let modelUsageSeededKey = "com.openchat.modelUsageSeeded"
    private let lastSelectedModelKey = "com.openchat.lastSelectedModel"
    private let starredModelsKey = "com.openchat.starredModels"
    private let visionOverridesKey = "com.openchat.modelVisionOverrides"
    private let modelsCacheTTL: TimeInterval = 60 * 60
    private let defaults: UserDefaults
    private let openRouterClient: OpenRouterModelsClient
    private let modelsClient: ProviderModelsClient
    private var modelRefreshTasks: [String: Task<Void, Never>] = [:]
    private var balanceRefreshTasks: [String: Task<Void, Never>] = [:]
    private var balanceCacheDates: [String: Date] = [:]
    private let balanceCacheTTL: TimeInterval = 60
    /// Bumped when Keychain-backed credentials change so Observation can refresh views.
    private var credentialsEpoch = 0
    /// Selection frequency keyed by `providerID/modelID` for picker ranking.
    private(set) var modelUsageCounts: [String: Int] = [:]
    /// Last model the user explicitly set in any conversation (`providerID/modelID`).
    private(set) var lastSelectedModelUsageKey: String?
    /// Starred models keyed by `providerID/modelID`; pinned near the top of the unfiltered picker.
    private(set) var starredModelKeys: Set<String> = []
    /// Per-model vision overrides keyed by `providerID/modelID`; `true` forces image input on, `false` off.
    private(set) var visionOverrides: [String: Bool] = [:]

    private let balanceClient: ProviderBalanceClient
    private let apiKeyChecker: APIKeyChecker
    private let apiKeyStatusDefaultsKey = "com.openchat.apiKeyStatus"
    /// Latest key check per provider. The key itself is never stored here.
    private(set) var apiKeyStatus: [String: APIKeyCheckStatus] = [:]
    private(set) var apiKeyChecksInFlight: Set<String> = []
    private var apiKeyCheckTasks: [String: Task<Void, Never>] = [:]
    /// Identifies the check that currently owns the spinner for a provider.
    private var apiKeyCheckIDs: [String: UUID] = [:]

    init(
        defaults: UserDefaults = .standard,
        openRouterClient: OpenRouterModelsClient = OpenRouterModelsClient(),
        modelsClient: ProviderModelsClient = ProviderModelsClient(),
        balanceClient: ProviderBalanceClient = ProviderBalanceClient(),
        apiKeyChecker: APIKeyChecker = .live()
    ) {
        self.defaults = defaults
        self.openRouterClient = openRouterClient
        self.modelsClient = modelsClient
        self.balanceClient = balanceClient
        self.apiKeyChecker = apiKeyChecker
        load()
        loadAPIKeyStatus()
        loadOpenRouterCache()
        loadLiveModelCaches()
        loadModelUsageCounts()
        loadLastSelectedModel()
        loadStarredModels()
        loadVisionOverrides()
    }

    var enabledProviders: [ConfiguredProvider] {
        providers.filter { $0.isEnabled && hasUsableCredentials($0) }
    }

    var isLoadingModels: Bool {
        isLoadingOpenRouterModels || !loadingModelProviderIDs.isEmpty
    }

    /// Total models available across live catalogs; changes when a catalog fetch completes.
    /// Used to detect when a `defaultModelForNewChat()` retry might now succeed.
    var loadedModelCount: Int {
        openRouterModels.count + liveModelsByProviderID.values.reduce(0) { $0 + $1.count }
    }

    func hasUsableCredentials(_ provider: ConfiguredProvider) -> Bool {
        !provider.requiresAPIKey || apiKey(for: provider) != nil
    }

    func apiKey(for provider: ConfiguredProvider) -> String? {
        _ = credentialsEpoch
        let key = KeychainStore.get(provider.id)
        return (key?.isEmpty ?? true) ? nil : key
    }

    /// Redacted key for Settings rows, or `nil` when no key is stored.
    func redactedAPIKey(for provider: ConfiguredProvider) -> String? {
        guard let key = apiKey(for: provider) else { return nil }
        return APIKeyRedaction.redacted(key)
    }

    func setAPIKey(_ apiKey: String, for provider: ConfiguredProvider) {
        KeychainStore.set(apiKey, forKey: provider.id)
        credentialsEpoch &+= 1
        refreshModels(for: provider, force: true)
        beginAPIKeyCheck(for: provider, apiKey: apiKey)
    }

    func removeAPIKey(for provider: ConfiguredProvider) {
        KeychainStore.remove(provider.id)
        credentialsEpoch &+= 1
        clearBalance(for: provider)
        cancelAPIKeyCheck(for: provider.id)
    }

    func apiKeyNeedsAttention(_ providerID: String) -> Bool {
        apiKeyStatus[providerID]?.needsAttention == true
    }

    /// Runs the key check again. No-op when the provider has no saved key.
    func recheckAPIKey(for provider: ConfiguredProvider) {
        guard let apiKey = apiKey(for: provider) else { return }
        beginAPIKeyCheck(for: provider, apiKey: apiKey)
    }

    // MARK: - Balance

    /// Whether the provider exposes a balance endpoint.
    func supportsBalance(for provider: ConfiguredProvider) -> Bool {
        ProviderBalanceClient.supportsBalance(for: provider)
    }

    /// Latest cached balance for the provider, if any.
    func balance(for provider: ConfiguredProvider) -> ProviderBalanceClient.Balance? {
        balances[provider.id]
    }

    /// Latest balance fetch error message for the provider, if any.
    func balanceError(for provider: ConfiguredProvider) -> String? {
        balanceErrors[provider.id]
    }

    /// Whether a balance fetch is currently in flight for the provider.
    func isLoadingBalance(for provider: ConfiguredProvider) -> Bool {
        loadingBalanceProviderIDs.contains(provider.id)
    }

    /// Fetches the provider balance if supported, an API key exists, and the cache has expired.
    func refreshBalanceIfNeeded(for provider: ConfiguredProvider, force: Bool = false) {
        guard supportsBalance(for: provider),
              hasUsableCredentials(provider) else {
            clearBalance(for: provider)
            return
        }

        if !force,
           balances[provider.id] != nil,
           let cachedAt = balanceCacheDates[provider.id],
           Date().timeIntervalSince(cachedAt) < balanceCacheTTL {
            return
        }

        balanceRefreshTasks[provider.id]?.cancel()
        balanceRefreshTasks[provider.id] = Task { [weak self] in
            await self?.fetchBalance(for: provider)
        }
    }

    private func fetchBalance(for provider: ConfiguredProvider) async {
        loadingBalanceProviderIDs.insert(provider.id)
        balanceErrors[provider.id] = nil

        do {
            let apiKey = apiKey(for: provider)
            let balance = try await balanceClient.fetchBalance(for: provider, apiKey: apiKey)
            guard !Task.isCancelled else { return }
            balances[provider.id] = balance
            balanceCacheDates[provider.id] = Date()
            balanceErrors[provider.id] = nil
            loadingBalanceProviderIDs.remove(provider.id)
        } catch {
            guard !Task.isCancelled else { return }
            balances[provider.id] = nil
            balanceErrors[provider.id] = error.localizedDescription
            loadingBalanceProviderIDs.remove(provider.id)
        }
    }

    private func clearBalance(for provider: ConfiguredProvider) {
        balances[provider.id] = nil
        balanceErrors[provider.id] = nil
        balanceCacheDates[provider.id] = nil
        balanceRefreshTasks[provider.id]?.cancel()
        balanceRefreshTasks[provider.id] = nil
        loadingBalanceProviderIDs.remove(provider.id)
    }

    func addFromTemplate(_ template: ProviderTemplate) {
        guard !providers.contains(where: { $0.id == template.id }) else { return }
        providers.append(.fromTemplate(template))
        persist()
    }

    /// Injects or removes the synthetic on-device provider when local MLX models are ready.
    func syncOnDeviceProvider(models: [AIModel]) {
        let id = OnDeviceProvider.providerID
        if models.isEmpty {
            providers.removeAll { $0.id == id }
            persist()
            return
        }
        let provider = OnDeviceProvider.configuredProvider(models: models)
        if let index = providers.firstIndex(where: { $0.id == id }) {
            providers[index] = provider
        } else {
            providers.append(provider)
        }
        persist()
    }

    @discardableResult
    func addCustom(name: String, baseURL: String, models: [AIModel], requiresAPIKey: Bool, logoID: String? = nil) -> ConfiguredProvider? {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        var normalizedURL = baseURL.trimmingCharacters(in: .whitespaces)
        while normalizedURL.hasSuffix("/") {
            normalizedURL.removeLast()
        }
        let nameExists = providers.contains {
            $0.name.trimmingCharacters(in: .whitespaces)
                .localizedCaseInsensitiveCompare(trimmedName) == .orderedSame
        }
        let urlExists = providers.contains {
            var existing = $0.baseURL.trimmingCharacters(in: .whitespaces)
            while existing.hasSuffix("/") {
                existing.removeLast()
            }
            return existing.localizedCaseInsensitiveCompare(normalizedURL) == .orderedSame
        }
        guard !nameExists, !urlExists else { return nil }
        let provider = ConfiguredProvider.customEndpoint(
            name: trimmedName,
            baseURL: normalizedURL,
            models: models,
            requiresAPIKey: requiresAPIKey,
            logoID: logoID
        )
        providers.append(provider)
        persist()
        if !requiresAPIKey {
            refreshModels(for: provider, force: true)
        }
        return provider
    }

    func update(_ provider: ConfiguredProvider) {
        guard let index = providers.firstIndex(where: { $0.id == provider.id }) else { return }
        providers[index] = provider
        persist()
    }

    func remove(_ provider: ConfiguredProvider) {
        providers.removeAll { $0.id == provider.id }
        removeAPIKey(for: provider)
        liveModelsByProviderID[provider.id] = nil
        liveModelErrors[provider.id] = nil
        loadingModelProviderIDs.remove(provider.id)
        modelRefreshTasks[provider.id]?.cancel()
        modelRefreshTasks[provider.id] = nil
        defaults.removeObject(forKey: liveModelsCacheKey(for: provider.id))
        defaults.removeObject(forKey: liveModelsCacheDateKey(for: provider.id))
        persist()
    }

    func provider(withID id: String) -> ConfiguredProvider? {
        providers.first { $0.id == id }
    }

    /// Catalog-reported capabilities before any user override.
    func baseModel(providerID: String, modelID: String) -> AIModel? {
        if let saved = provider(withID: providerID)?.models.first(where: { $0.id == modelID }) {
            return saved
        }
        if providerID == "openrouter" {
            if let catalog = openRouterModels.first(where: { $0.id == modelID })?.asAIModel {
                return catalog
            }
            if modelID == Self.openRouterFallbackModel.id {
                return Self.openRouterFallbackModel
            }
        }
        return liveModelsByProviderID[providerID]?.first(where: { $0.id == modelID })
    }

    func model(providerID: String, modelID: String) -> AIModel? {
        guard let base = baseModel(providerID: providerID, modelID: modelID) else { return nil }
        return applyingVisionOverride(to: base, providerID: providerID)
    }

    func visionOverride(providerID: String, modelID: String) -> Bool? {
        visionOverrides[Self.modelUsageKey(providerID: providerID, modelID: modelID)]
    }

    /// Sets a per-model vision override. Pass `nil` to clear and use detected capabilities.
    func setVisionOverride(providerID: String, modelID: String, enabled: Bool?) {
        let key = Self.modelUsageKey(providerID: providerID, modelID: modelID)
        if let enabled {
            visionOverrides[key] = enabled
        } else {
            visionOverrides.removeValue(forKey: key)
        }
        persistVisionOverrides()
    }

    /// Effective vision when overrides and catalog metadata disagree.
    func supportsVision(providerID: String, modelID: String) -> Bool {
        model(providerID: providerID, modelID: modelID)?.supportsVision ?? false
    }

    /// Models shown in the picker for a non-OpenRouter provider.
    /// Prefers the live catalog, falling back to saved/default models.
    func pickerModels(for provider: ConfiguredProvider) -> [AIModel] {
        let models: [AIModel]
        if let live = liveModelsByProviderID[provider.id], !live.isEmpty {
            models = live
        } else {
            models = provider.models
        }
        return models.map { applyingVisionOverride(to: $0, providerID: provider.id) }
    }

    private func applyingVisionOverride(to model: AIModel, providerID: String) -> AIModel {
        guard let override = visionOverride(providerID: providerID, modelID: model.id) else { return model }
        return model.applyingVisionOverride(enabled: override)
    }

    /// Keeps selections usable after the picker closes by persisting the chosen model.
    func rememberModel(_ model: AIModel, providerID: String) {
        guard var provider = provider(withID: providerID) else { return }
        if let index = provider.models.firstIndex(where: { $0.id == model.id }) {
            provider.models[index] = model
        } else {
            provider.models.insert(model, at: 0)
        }
        update(provider)
    }

    /// Keeps OpenRouter selections usable after the picker closes by persisting
    /// the chosen catalog entry onto the configured provider.
    func rememberOpenRouterModel(_ model: OpenRouterCatalogModel) {
        rememberModel(model.asAIModel, providerID: "openrouter")
    }

    /// Stable key for a provider/model pair in usage maps.
    static func modelUsageKey(providerID: String, modelID: String) -> String {
        "\(providerID)/\(modelID)"
    }

    func modelUsageCount(providerID: String, modelID: String) -> Int {
        modelUsageCounts[Self.modelUsageKey(providerID: providerID, modelID: modelID)] ?? 0
    }

    /// Bumps the selection count when the user chooses a model.
    func recordModelUsage(providerID: String, modelID: String) {
        let key = Self.modelUsageKey(providerID: providerID, modelID: modelID)
        modelUsageCounts[key, default: 0] += 1
        persistModelUsageCounts()
        rememberLastSelectedModel(providerID: providerID, modelID: modelID)
    }

    /// Last model the user set, if that provider/model is still available.
    var lastSelectedModel: (providerID: String, modelID: String)? {
        guard let key = lastSelectedModelUsageKey else { return nil }
        let parts = key.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        return (providerID: String(parts[0]), modelID: String(parts[1]))
    }

    /// Remembers the model for the next new chat. Existing chats keep their own stored model.
    func rememberLastSelectedModel(providerID: String, modelID: String) {
        let key = Self.modelUsageKey(providerID: providerID, modelID: modelID)
        guard lastSelectedModelUsageKey != key else { return }
        lastSelectedModelUsageKey = key
        defaults.set(key, forKey: lastSelectedModelKey)
    }

    /// One-time bootstrap from the most recently updated conversation when nothing is stored yet.
    func seedLastSelectedModelIfNeeded(providerID: String, modelID: String) {
        guard lastSelectedModelUsageKey == nil else { return }
        rememberLastSelectedModel(providerID: providerID, modelID: modelID)
    }

    /// Usable before the live OpenRouter catalog arrives so first-chat never blocks on network.
    static let openRouterFallbackModel = AIModel(
        id: "openrouter/auto",
        displayName: "Auto"
    )

    /// Provider/model pair to use when creating a new chat.
    func defaultModelForNewChat() -> (providerID: String, modelID: String)? {
        if let last = lastSelectedModel,
           enabledProviders.contains(where: { $0.id == last.providerID }),
           model(providerID: last.providerID, modelID: last.modelID) != nil {
            return last
        }
        guard let provider = enabledProviders.first else { return nil }
        if let saved = provider.models.first {
            return (providerID: provider.id, modelID: saved.id)
        }
        if provider.id == "openrouter", let catalogModel = openRouterModels.first {
            return (providerID: provider.id, modelID: catalogModel.asAIModel.id)
        }
        if let live = liveModelsByProviderID[provider.id]?.first {
            return (providerID: provider.id, modelID: live.id)
        }
        if provider.id == "openrouter" {
            return (providerID: provider.id, modelID: Self.openRouterFallbackModel.id)
        }
        return nil
    }

    func isModelStarred(providerID: String, modelID: String) -> Bool {
        starredModelKeys.contains(Self.modelUsageKey(providerID: providerID, modelID: modelID))
    }

    func toggleStarredModel(providerID: String, modelID: String) {
        let key = Self.modelUsageKey(providerID: providerID, modelID: modelID)
        var next = starredModelKeys
        if next.contains(key) {
            next.remove(key)
        } else {
            next.insert(key)
        }
        starredModelKeys = next
        persistStarredModels()
    }

    /// One-time seed from existing chats so ranking is useful before any new picks.
    func seedModelUsageFromConversationsIfNeeded(
        _ pairs: [(providerID: String, modelID: String)]
    ) {
        guard !defaults.bool(forKey: modelUsageSeededKey) else { return }
        defaults.set(true, forKey: modelUsageSeededKey)
        guard !pairs.isEmpty else {
            persistModelUsageCounts()
            return
        }

        var tallies: [String: Int] = [:]
        for pair in pairs {
            let key = Self.modelUsageKey(providerID: pair.providerID, modelID: pair.modelID)
            tallies[key, default: 0] += 1
        }
        for (key, tally) in tallies {
            modelUsageCounts[key] = max(modelUsageCounts[key] ?? 0, tally)
        }
        persistModelUsageCounts()
    }

    /// Most-used first; preserves original relative order for ties.
    static func sortedByUsage<T>(
        _ items: [T],
        usageCount: (T) -> Int
    ) -> [T] {
        items.enumerated()
            .sorted { lhs, rhs in
                let leftCount = usageCount(lhs.element)
                let rightCount = usageCount(rhs.element)
                if leftCount != rightCount {
                    return leftCount > rightCount
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// Picker order: current selection first, then starred (when not filtering), then usage.
    static func sortedForModelPicker<T>(
        _ items: [T],
        isFiltering: Bool,
        isCurrent: (T) -> Bool,
        isStarred: (T) -> Bool,
        usageCount: (T) -> Int
    ) -> [T] {
        let ranked = sortedByUsage(items, usageCount: usageCount)
        var current: [T] = []
        var rest: [T] = []
        current.reserveCapacity(1)
        rest.reserveCapacity(ranked.count)
        for item in ranked {
            if isCurrent(item) {
                current.append(item)
            } else {
                rest.append(item)
            }
        }
        guard !isFiltering else { return current + rest }

        var starred: [T] = []
        var unstarred: [T] = []
        starred.reserveCapacity(rest.count)
        unstarred.reserveCapacity(rest.count)
        for item in rest {
            if isStarred(item) {
                starred.append(item)
            } else {
                unstarred.append(item)
            }
        }
        return current + starred + unstarred
    }

    /// Refresh live catalogs for every enabled provider.
    func refreshModelsIfNeeded(force: Bool = false) {
        for provider in enabledProviders {
            refreshModels(for: provider, force: force)
        }
    }

    /// Refresh the live catalog for a single provider.
    func refreshModels(for provider: ConfiguredProvider, force: Bool = false) {
        guard hasUsableCredentials(provider) else { return }
        if provider.id == "openrouter" {
            refreshOpenRouterModelsIfNeeded(force: force)
        } else {
            refreshProviderModelsIfNeeded(provider, force: force)
        }
    }

    func refreshOpenRouterModelsIfNeeded(force: Bool = false) {
        guard enabledProviders.contains(where: { $0.id == "openrouter" }) else { return }

        if !force,
           !openRouterModels.isEmpty,
           let cachedAt = defaults.object(forKey: openRouterCacheDateKey) as? Date,
           Date().timeIntervalSince(cachedAt) < modelsCacheTTL {
            return
        }

        modelRefreshTasks["openrouter"]?.cancel()
        modelRefreshTasks["openrouter"] = Task { [weak self] in
            await self?.fetchOpenRouterModels()
        }
    }

    private func refreshProviderModelsIfNeeded(_ provider: ConfiguredProvider, force: Bool) {
        if !force,
           let cached = liveModelsByProviderID[provider.id], !cached.isEmpty,
           let cachedAt = defaults.object(forKey: liveModelsCacheDateKey(for: provider.id)) as? Date,
           Date().timeIntervalSince(cachedAt) < modelsCacheTTL {
            return
        }

        modelRefreshTasks[provider.id]?.cancel()
        modelRefreshTasks[provider.id] = Task { [weak self] in
            await self?.fetchProviderModels(provider)
        }
    }

    private func fetchOpenRouterModels() async {
        isLoadingOpenRouterModels = true
        openRouterModelsError = nil

        do {
            let apiKey = enabledProviders.first(where: { $0.id == "openrouter" }).flatMap { self.apiKey(for: $0) }
            let models = try await openRouterClient.fetchModels(apiKey: apiKey)
            guard !Task.isCancelled else { return }
            openRouterModels = models
            persistOpenRouterCache(models)
            isLoadingOpenRouterModels = false
        } catch {
            guard !Task.isCancelled else { return }
            if openRouterModels.isEmpty {
                openRouterModelsError = error.localizedDescription
            }
            isLoadingOpenRouterModels = false
        }
    }

    private func fetchProviderModels(_ provider: ConfiguredProvider) async {
        loadingModelProviderIDs.insert(provider.id)
        liveModelErrors[provider.id] = nil

        do {
            let fetched = try await modelsClient.fetchModels(
                for: provider,
                apiKey: apiKey(for: provider)
            )
            guard !Task.isCancelled else { return }
            let models = ProviderModelsClient.enrich(fetched, using: provider.models)
            liveModelsByProviderID[provider.id] = models
            persistLiveModelsCache(models, providerID: provider.id)
            loadingModelProviderIDs.remove(provider.id)
        } catch {
            guard !Task.isCancelled else { return }
            if liveModelsByProviderID[provider.id]?.isEmpty ?? true {
                liveModelErrors[provider.id] = error.localizedDescription
            }
            loadingModelProviderIDs.remove(provider.id)
        }
    }

    private func load() {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([ConfiguredProvider].self, from: data) else {
            return
        }
        providers = decoded
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(providers) else { return }
        defaults.set(data, forKey: defaultsKey)
    }

    private func loadOpenRouterCache() {
        guard let data = defaults.data(forKey: openRouterCacheKey),
              let decoded = try? JSONDecoder().decode([OpenRouterCatalogModel].self, from: data) else {
            return
        }
        openRouterModels = decoded
    }

    private func persistOpenRouterCache(_ models: [OpenRouterCatalogModel]) {
        guard let data = try? JSONEncoder().encode(models) else { return }
        defaults.set(data, forKey: openRouterCacheKey)
        defaults.set(Date(), forKey: openRouterCacheDateKey)
    }

    private func loadLiveModelCaches() {
        for provider in providers where provider.id != "openrouter" {
            let key = liveModelsCacheKey(for: provider.id)
            guard let data = defaults.data(forKey: key),
                  let decoded = try? JSONDecoder().decode([AIModel].self, from: data) else {
                continue
            }
            liveModelsByProviderID[provider.id] = decoded
        }
    }

    private func persistLiveModelsCache(_ models: [AIModel], providerID: String) {
        guard let data = try? JSONEncoder().encode(models) else { return }
        defaults.set(data, forKey: liveModelsCacheKey(for: providerID))
        defaults.set(Date(), forKey: liveModelsCacheDateKey(for: providerID))
    }

    private func liveModelsCacheKey(for providerID: String) -> String {
        liveModelsCacheKeyPrefix + providerID
    }

    private func liveModelsCacheDateKey(for providerID: String) -> String {
        liveModelsCacheDateKeyPrefix + providerID
    }

    private func loadModelUsageCounts() {
        guard let stored = defaults.dictionary(forKey: modelUsageCountsKey) as? [String: Int] else {
            modelUsageCounts = [:]
            return
        }
        modelUsageCounts = stored
    }

    private func persistModelUsageCounts() {
        defaults.set(modelUsageCounts, forKey: modelUsageCountsKey)
    }

    private func loadLastSelectedModel() {
        lastSelectedModelUsageKey = defaults.string(forKey: lastSelectedModelKey)
    }

    private func loadStarredModels() {
        guard let stored = defaults.array(forKey: starredModelsKey) as? [String] else {
            starredModelKeys = []
            return
        }
        starredModelKeys = Set(stored)
    }

    private func persistStarredModels() {
        defaults.set(Array(starredModelKeys).sorted(), forKey: starredModelsKey)
    }

    private func loadVisionOverrides() {
        guard let stored = defaults.dictionary(forKey: visionOverridesKey) as? [String: Bool] else {
            visionOverrides = [:]
            return
        }
        visionOverrides = stored
    }

    private func persistVisionOverrides() {
        defaults.set(visionOverrides, forKey: visionOverridesKey)
    }
}

extension ProviderStore {
    fileprivate func beginAPIKeyCheck(for provider: ConfiguredProvider, apiKey: String) {
        guard provider.requiresAPIKey else { return }
        let checkID = UUID()
        apiKeyCheckTasks[provider.id]?.cancel()
        apiKeyCheckIDs[provider.id] = checkID
        apiKeyChecksInFlight.insert(provider.id)
        let checker = apiKeyChecker
        apiKeyCheckTasks[provider.id] = Task { [weak self] in
            let status: APIKeyCheckStatus
            do {
                status = try await checker.check(provider: provider, apiKey: apiKey)
            } catch is CancellationError {
                guard let self, self.apiKeyCheckIDs[provider.id] == checkID else { return }
                self.apiKeyChecksInFlight.remove(provider.id)
                return
            } catch {
                status = .unreachable
            }
            guard let self, !Task.isCancelled, self.apiKeyCheckIDs[provider.id] == checkID else { return }
            guard self.provider(withID: provider.id) != nil else { return }
            self.apiKeyChecksInFlight.remove(provider.id)
            self.apiKeyStatus[provider.id] = status
            self.persistAPIKeyStatus()
        }
    }

    fileprivate func cancelAPIKeyCheck(for providerID: String) {
        apiKeyCheckTasks[providerID]?.cancel()
        apiKeyCheckTasks[providerID] = nil
        apiKeyCheckIDs[providerID] = nil
        apiKeyChecksInFlight.remove(providerID)
        apiKeyStatus[providerID] = nil
        persistAPIKeyStatus()
    }

    fileprivate func loadAPIKeyStatus() {
        guard let data = defaults.data(forKey: apiKeyStatusDefaultsKey),
              let decoded = try? JSONDecoder().decode([String: APIKeyCheckStatus].self, from: data) else {
            return
        }
        apiKeyStatus = decoded
    }

    fileprivate func persistAPIKeyStatus() {
        guard let data = try? JSONEncoder().encode(apiKeyStatus) else { return }
        defaults.set(data, forKey: apiKeyStatusDefaultsKey)
    }
}
