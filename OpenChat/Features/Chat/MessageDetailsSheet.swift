import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct MessageDetailsSheet: View {
    var providerName: String?
    var requestedModel: String?
    var returnedModel: String?
    var responseID: String?
    var requestID: String?
    var duration: String?

    @Environment(\.dismiss) private var dismiss
    @State private var copiedField: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    detailRow("Provider", providerName)
                    detailRow("Requested", requestedModel)
                    detailRow("Returned", returnedModel)
                    detailRow("Response id", responseID)
                    detailRow("Request id", requestID)
                    detailRow("Duration", duration)
                } footer: {
                    Text("Copied from the response model field and the request-id header, when the provider sends them.")
                }
            }
            .navigationTitle("Message details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func detailRow(_ title: String, _ value: String?) -> some View {
        let shown = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        let available = shown?.isEmpty == false
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            if available, let shown {
                Text(shown)
                    .font(.body.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button {
                    copy(shown, field: title)
                } label: {
                    Image(systemName: copiedField == title ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Copy \(title)")
            } else {
                Text("Not available")
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func copy(_ value: String, field: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = value
        #endif
        copiedField = field
        Haptics.light()
    }
}
