import SwiftUI

struct ProviderKeyEntryView: View {
    let template: ProviderTemplate
    var onSaved: () -> Void

    @Environment(ProviderStore.self) private var providerStore
    @State private var apiKey: String = ""
    @State private var savedProviderID: String?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        Form {
            Section {
                Text("Your API key is stored securely in the iOS Keychain and never leaves your device except to call \(template.name) directly.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
            }

            Section {
                SecureField(template.apiKeyPlaceholder, text: $apiKey)
                    .textContentType(.password)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($fieldFocused)
            } header: {
                Text("API Key")
            } footer: {
                if let url = template.keyHelpURL {
                    Link("Get an API key from \(template.name) →", destination: url)
                }
            }

            if let savedProviderID {
                Section {
                    APIKeyCheckStatusRow(
                        status: providerStore.apiKeyStatus[savedProviderID],
                        isChecking: providerStore.apiKeyChecksInFlight.contains(savedProviderID),
                        onRetry: {
                            if let provider = providerStore.provider(withID: savedProviderID) {
                                providerStore.recheckAPIKey(for: provider)
                            }
                        }
                    )
                }
            }
        }
        .providerToolbarTitle(
            template.name,
            logoAssetName: template.logoAssetName,
            symbolName: template.symbolName,
            tint: Color(hex: template.tint)
        )
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if savedProviderID == nil {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(apiKey.trimmingCharacters(in: .whitespaces).isEmpty)
                } else {
                    Button("Done") { onSaved() }
                        .fontWeight(.semibold)
                }
            }
        }
        .onAppear { fieldFocused = true }
    }

    private func save() {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let provider = ConfiguredProvider.fromTemplate(template)
        providerStore.addFromTemplate(template)
        providerStore.setAPIKey(trimmed, for: provider)
        savedProviderID = provider.id
        Haptics.success()
    }
}
