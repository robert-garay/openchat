import SwiftUI

struct ModelPickerSheet: View {
    let currentProviderID: String
    let currentModelID: String
    @Binding var isModelLocked: Bool
    let onSelect: (String, String) -> Void

    @Environment(ProviderStore.self) private var providerStore
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var selectedProviderIDs: Set<String> = []
    @State private var selectedCapabilities: Set<ModelCapability> = []

    private var isFiltering: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !selectedProviderIDs.isEmpty
            || !selectedCapabilities.isEmpty
    }

    private var filteredItems: [PickerModelItem] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        var items: [PickerModelItem] = []

        for provider in providerStore.enabledProviders {
            if !selectedProviderIDs.isEmpty, !selectedProviderIDs.contains(provider.id) {
                continue
            }

            if provider.id == "openrouter" {
                // Searching the provider name should surface that provider's full catalog.
                let query = FuzzyMatcher.matches(query: trimmed, fields: [provider.name]) ? "" : searchText
                let models = OpenRouterModelCatalog.filtered(
                    models: providerStore.openRouterModels,
                    query: query,
                    capabilities: selectedCapabilities
                )
                items.append(contentsOf: models.map { catalog in
                    let effective = providerStore.model(providerID: provider.id, modelID: catalog.id) ?? catalog.asAIModel
                    return PickerModelItem(provider: provider, catalogModel: catalog, capabilities: effective.capabilities)
                })
            } else {
                items.append(contentsOf: providerStore.pickerModels(for: provider).compactMap { model in
                    guard matchesFilters(model: model, providerName: provider.name, query: trimmed) else { return nil }
                    return PickerModelItem(provider: provider, model: model)
                })
            }
        }

        return items
    }

    private var allResults: [PickerModelItem] {
        ProviderStore.sortedForModelPicker(
            filteredItems,
            isFiltering: isFiltering,
            isCurrent: { item in
                item.providerID == currentProviderID && item.modelID == currentModelID
            },
            isStarred: { item in
                providerStore.isModelStarred(providerID: item.providerID, modelID: item.modelID)
            },
            usageCount: { item in
                providerStore.modelUsageCount(providerID: item.providerID, modelID: item.modelID)
            }
        )
    }

    private var emptyFilterMessage: String {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return "No models match “\(trimmed)”."
        }
        if isFiltering {
            return "No models found for these filters."
        }
        return "No models available right now."
    }

    private var isInitialLoading: Bool {
        providerStore.isLoadingModels && allResults.isEmpty && !isFiltering
    }

    private var fetchErrors: [(providerName: String, message: String)] {
        var errors: [(String, String)] = []
        if let message = providerStore.openRouterModelsError,
           providerStore.openRouterModels.isEmpty,
           providerStore.enabledProviders.contains(where: { $0.id == "openrouter" }) {
            errors.append(("OpenRouter", message))
        }
        for provider in providerStore.enabledProviders where provider.id != "openrouter" {
            if let message = providerStore.liveModelErrors[provider.id],
               providerStore.liveModelsByProviderID[provider.id]?.isEmpty ?? true,
               provider.models.isEmpty {
                errors.append((provider.name, message))
            }
        }
        return errors
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(currentModelName)
                            .foregroundStyle(.primary)
                        Text(currentModelCaption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Toggle("Lock this model", isOn: Binding(
                        get: { isModelLocked },
                        set: { newValue in
                            isModelLocked = newValue
                            Haptics.light()
                        }
                    ))
                } header: {
                    Text("This chat")
                }

                if isInitialLoading {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Loading models…")
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if !fetchErrors.isEmpty, allResults.isEmpty {
                    Section {
                        ForEach(fetchErrors, id: \.providerName) { error in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(error.providerName)
                                    .font(.subheadline.weight(.semibold))
                                Text(error.message)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Button("Try Again") {
                            providerStore.refreshModelsIfNeeded(force: true)
                        }
                    }
                }

                Section {
                    if allResults.isEmpty, !isInitialLoading {
                        Text(emptyFilterMessage)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(allResults) { item in
                            modelRow(item)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .animation(Theme.springFast, value: providerStore.starredModelKeys)
            .animation(Theme.springFast, value: providerStore.visionOverrides)
            .searchable(text: $searchText, prompt: "Search models")
            .navigationTitle("Choose a Model")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                ModelPickerFilterBars(
                    providers: providerStore.enabledProviders,
                    selectedProviderIDs: $selectedProviderIDs,
                    selectedCapabilities: $selectedCapabilities
                )
            }
        }
        .presentationDetents([.medium, .large])
        .task {
            providerStore.refreshModelsIfNeeded(force: true)
        }
    }

    private var currentModelName: String {
        providerStore.model(providerID: currentProviderID, modelID: currentModelID)?.displayName ?? currentModelID
    }

    private var currentModelCaption: String {
        let providerName = providerStore.provider(withID: currentProviderID)?.name ?? "This provider"
        if isModelLocked {
            return "\(providerName) · locked to this ID"
        }
        return providerName
    }

    private func matchesFilters(model: AIModel, providerName: String, query: String) -> Bool {
        let matchesText = query.isEmpty
            || FuzzyMatcher.matches(
                query: query,
                fields: [model.id, model.displayName, model.subtitle ?? "", providerName]
            )
        let matchesCapabilities = ModelCapability.matches(model.capabilities, filters: selectedCapabilities)
        return matchesText && matchesCapabilities
    }

    @ViewBuilder
    private func modelRow(_ item: PickerModelItem) -> some View {
        let isStarred = providerStore.isModelStarred(providerID: item.providerID, modelID: item.modelID)
        let isCurrent = item.providerID == currentProviderID && item.modelID == currentModelID

        Button {
            select(item)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayName)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        ProviderLogoView(
                            logoAssetName: item.providerLogoAssetName,
                            symbolName: item.providerSymbolName,
                            tint: Color(hex: item.providerTint),
                            size: 14,
                            cornerRadius: 3
                        )
                        Text(providerSubtitle(for: item))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                ModelCapabilitySigns(capabilities: item.capabilities)
                if isStarred {
                    Image(systemName: "star.fill")
                        .foregroundStyle(.orange)
                        .font(.caption2)
                        .accessibilityHidden(true)
                }
                if isCurrent {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .fontWeight(.semibold)
                }
            }
        }
        .accessibilityLabel(
            isStarred
                ? "\(item.displayName), \(item.providerName), starred"
                : "\(item.displayName), \(item.providerName)"
        )
        .swipeActions(edge: .trailing) {
            Button {
                toggleStar(item)
            } label: {
                Label(
                    isStarred ? "Unstar" : "Star",
                    systemImage: isStarred ? "star.slash.fill" : "star.fill"
                )
            }
            .tint(.orange)
        }
        .contextMenu {
            visionOverrideMenu(for: item)
        }
    }

    @ViewBuilder
    private func visionOverrideMenu(for item: PickerModelItem) -> some View {
        let detected = providerStore.baseModel(providerID: item.providerID, modelID: item.modelID)?.supportsVision ?? false
        let effective = providerStore.supportsVision(providerID: item.providerID, modelID: item.modelID)
        let hasOverride = providerStore.visionOverride(providerID: item.providerID, modelID: item.modelID) != nil

        Toggle(isOn: Binding(
            get: { effective },
            set: { enabled in
                if enabled == detected {
                    providerStore.setVisionOverride(providerID: item.providerID, modelID: item.modelID, enabled: nil)
                } else {
                    providerStore.setVisionOverride(providerID: item.providerID, modelID: item.modelID, enabled: enabled)
                }
                Haptics.light()
            }
        )) {
            Label("Reads images", systemImage: "eye")
        }

        if hasOverride {
            Button("Reset to detected") {
                providerStore.setVisionOverride(providerID: item.providerID, modelID: item.modelID, enabled: nil)
                Haptics.light()
            }
        }
    }

    private func toggleStar(_ item: PickerModelItem) {
        Haptics.light()
        let providerID = item.providerID
        let modelID = item.modelID
        let willReorder = !isFiltering
        Task { @MainActor in
            if willReorder {
                // Let the swipe action close before rows reorder.
                try? await Task.sleep(for: .milliseconds(220))
            }
            withAnimation(Theme.springFast) {
                providerStore.toggleStarredModel(providerID: providerID, modelID: modelID)
            }
        }
    }

    private func select(_ item: PickerModelItem) {
        Haptics.light()
        if let catalogModel = item.catalogModel {
            providerStore.rememberOpenRouterModel(catalogModel)
        } else {
            providerStore.rememberModel(
                AIModel(
                    id: item.modelID,
                    displayName: item.displayName,
                    subtitle: item.subtitle,
                    capabilities: item.capabilities
                ),
                providerID: item.providerID
            )
        }
        onSelect(item.providerID, item.modelID)
        dismiss()
    }

    private func providerSubtitle(for item: PickerModelItem) -> String {
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            return "\(item.providerName) · \(subtitle)"
        }
        return item.providerName
    }
}

/// A selectable model row that can come from any enabled provider.
private struct PickerModelItem: Identifiable {
    let id: String
    let providerID: String
    let providerName: String
    let providerSymbolName: String
    let providerTint: String
    let providerLogoAssetName: String?
    let modelID: String
    let displayName: String
    let subtitle: String?
    let capabilities: [ModelCapability]
    /// Present for OpenRouter catalog rows so selection can persist the model.
    let catalogModel: OpenRouterCatalogModel?

    init(provider: ConfiguredProvider, model: AIModel) {
        id = "\(provider.id)/\(model.id)"
        providerID = provider.id
        providerName = provider.name
        providerSymbolName = provider.symbolName
        providerTint = provider.tint
        providerLogoAssetName = provider.logoAssetName
        modelID = model.id
        displayName = model.displayName
        subtitle = model.subtitle
        capabilities = model.capabilities
        catalogModel = nil
    }

    init(provider: ConfiguredProvider, catalogModel: OpenRouterCatalogModel, capabilities: [ModelCapability]? = nil) {
        id = "\(provider.id)/\(catalogModel.id)"
        providerID = provider.id
        providerName = provider.name
        providerSymbolName = provider.symbolName
        providerTint = provider.tint
        providerLogoAssetName = provider.logoAssetName
        modelID = catalogModel.id
        displayName = catalogModel.displayName
        subtitle = catalogModel.subtitle
        self.capabilities = capabilities ?? catalogModel.capabilities
        self.catalogModel = catalogModel
    }
}
