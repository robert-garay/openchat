@preconcurrency import XCTest
import SwiftData
@testable import OpenChat

@MainActor
final class ConversationModelLockTests: XCTestCase {
    private var providerStore: ProviderStore!
    private var modelContext: ModelContext!
    private var conversation: Conversation!
    private var viewModel: ChatViewModel!

    override func setUp() async throws {
        try await super.setUp()
        KeychainStore.service = "com.openchat.apikeys.tests.lock.\(UUID().uuidString)"
        KeychainStore.removeAll()
        CatalogMockURLProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        providerStore = ProviderStore(
            defaults: UserDefaults(suiteName: "com.openchat.tests.lock.\(UUID().uuidString)")!,
            openRouterClient: OpenRouterModelsClient(session: session),
            modelsClient: ProviderModelsClient(session: session),
            apiKeyChecker: .accepting
        )
        let container = try ModelContainer(
            for: Conversation.self, ChatMessage.self, MemoryItem.self, RuleItem.self, Skill.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        modelContext = ModelContext(container)
        conversation = Conversation(providerID: "openai", modelID: "gpt-4o-mini")
        modelContext.insert(conversation)
        viewModel = makeViewModel()
        try configureOpenAI()
    }

    override func tearDown() async throws {
        BackgroundGenerationService.shared.cancelGeneration(for: conversation.id)
        KeychainStore.removeAll()
        viewModel = nil
        try await super.tearDown()
    }

    func testNewChatIsUnlocked() {
        XCTAssertFalse(conversation.isModelLocked)
    }

    func testLockedMissingModelKeepsDraftAndStoredIDs() {
        conversation.isModelLocked = true
        conversation.modelID = "gpt-5.6-sol"
        viewModel.composerText = "What changed in the last reply?"

        viewModel.send()

        XCTAssertEqual(viewModel.composerText, "What changed in the last reply?")
        XCTAssertEqual(conversation.draftMessage, "What changed in the last reply?")
        XCTAssertTrue(conversation.messages.isEmpty)
        XCTAssertEqual(conversation.providerID, "openai")
        XCTAssertEqual(conversation.modelID, "gpt-5.6-sol")
        guard case .modelUnavailable(true, let providerName, "gpt-5.6-sol") = viewModel.sendNotice else {
            return XCTFail("expected the locked-model notice, got \(String(describing: viewModel.sendNotice))")
        }
        XCTAssertEqual(providerName, "OpenAI")
        XCTAssertEqual(viewModel.sendNotice?.title, "Model no longer available")
        XCTAssertEqual(viewModel.sendNotice?.actionTitle, "Choose a replacement")
    }

    func testCatalogRefreshDoesNotRewriteStoredModel() {
        conversation.isModelLocked = true
        providerStore.liveModelsByProviderID["openai"] = [
            AIModel(id: "gpt-other", displayName: "Other", capabilities: [])
        ]
        providerStore.seedLastSelectedModelIfNeeded(providerID: "openai", modelID: "gpt-other")
        providerStore.seedModelUsageFromConversationsIfNeeded([
            (providerID: conversation.providerID, modelID: conversation.modelID)
        ])

        XCTAssertNil(viewModel.currentModel)
        XCTAssertEqual(conversation.providerID, "openai")
        XCTAssertEqual(conversation.modelID, "gpt-4o-mini")

        viewModel.composerText = "still here"
        viewModel.send()

        XCTAssertEqual(conversation.modelID, "gpt-4o-mini")
        XCTAssertEqual(viewModel.composerText, "still here")
        XCTAssertTrue(conversation.messages.isEmpty)
    }

    func testLockedModelChangeWaitsForConfirmation() {
        conversation.isModelLocked = true

        viewModel.selectModel(providerID: "openai", modelID: "gpt-4.1")

        XCTAssertEqual(conversation.providerID, "openai")
        XCTAssertEqual(conversation.modelID, "gpt-4o-mini")
        XCTAssertEqual(viewModel.pendingModelSwitch?.requiresLockApproval, true)

        viewModel.cancelPendingModelSwitch()
        XCTAssertEqual(conversation.modelID, "gpt-4o-mini")
        XCTAssertNil(viewModel.pendingModelSwitch)

        viewModel.selectModel(providerID: "anthropic", modelID: "claude-sonnet")
        viewModel.confirmPendingModelSwitch()

        XCTAssertEqual(conversation.providerID, "anthropic")
        XCTAssertEqual(conversation.modelID, "claude-sonnet")
        XCTAssertTrue(conversation.isModelLocked)
    }

    func testUnlockDoesNotChangeProviderOrModel() {
        conversation.isModelLocked = true
        viewModel.setModelLocked(false)
        XCTAssertFalse(conversation.isModelLocked)
        XCTAssertEqual(conversation.providerID, "openai")
        XCTAssertEqual(conversation.modelID, "gpt-4o-mini")
    }

    func testUnlockedChangeAppliesImmediately() {
        viewModel.selectModel(providerID: "openai", modelID: "gpt-4.1")
        XCTAssertEqual(conversation.modelID, "gpt-4.1")
        XCTAssertNil(viewModel.pendingModelSwitch)
    }

    func testRegenerateDoesNotDropTheReplyWhenTheLockedModelIsMissing() {
        conversation.isModelLocked = true
        conversation.modelID = "gone"
        let assistant = ChatMessage(role: .assistant, content: "kept", providerID: "openai", modelID: "gone")
        assistant.conversation = conversation
        conversation.messages.append(assistant)
        modelContext.insert(assistant)

        viewModel.regenerateLastReply()

        XCTAssertEqual(conversation.messages.map(\.id), [assistant.id])
        XCTAssertEqual(conversation.modelID, "gone")
        XCTAssertNotNil(viewModel.sendNotice)
    }

    func testLockPersistsAcrossAReopenedStore() throws {
        let name = "LockMigration-\(UUID().uuidString)"
        let schema = Schema([
            Conversation.self, ChatMessage.self, MemoryItem.self, RuleItem.self, Skill.self
        ])
        let storedID = UUID()
        do {
            let first = try ModelContainer(
                for: schema,
                configurations: ModelConfiguration(name, schema: schema, cloudKitDatabase: .none)
            )
            let chat = Conversation(id: storedID, providerID: "openai", modelID: "gpt-4o-mini")
            XCTAssertFalse(chat.isModelLocked)
            chat.isModelLocked = true
            first.mainContext.insert(chat)
            try first.mainContext.save()
        }

        let reopened = try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(name, schema: schema, cloudKitDatabase: .none)
        )
        let fetched = try reopened.mainContext.fetch(FetchDescriptor<Conversation>())
        let saved = try XCTUnwrap(fetched.first { $0.id == storedID })
        XCTAssertTrue(saved.isModelLocked)
        XCTAssertEqual(saved.providerID, "openai")
        XCTAssertEqual(saved.modelID, "gpt-4o-mini")
    }

    private func configureOpenAI() throws {
        let template = try XCTUnwrap(ProviderTemplate.template(for: "openai"))
        providerStore.addFromTemplate(template)
        let provider = try XCTUnwrap(providerStore.provider(withID: "openai"))
        providerStore.setAPIKey("sk-test", for: provider)
        providerStore.liveModelsByProviderID["openai"] = [
            AIModel(id: "gpt-4o-mini", displayName: "GPT-4o mini", capabilities: [])
        ]
    }

    private func makeViewModel() -> ChatViewModel {
        let suite = UUID().uuidString
        return ChatViewModel(
            conversation: conversation,
            modelContext: modelContext,
            providerStore: providerStore,
            webSearchStore: WebSearchStore(defaults: UserDefaults(suiteName: "com.openchat.tests.lock.search.\(suite)")!),
            rulesStore: RulesStore(defaults: UserDefaults(suiteName: "com.openchat.tests.lock.rules.\(suite)")!),
            memoryStore: MemoryStore(defaults: UserDefaults(suiteName: "com.openchat.tests.lock.memory.\(suite)")!),
            skillsStore: SkillsStore(defaults: UserDefaults(suiteName: "com.openchat.tests.lock.skills.\(suite)")!),
            voiceModeStore: VoiceModeStore(defaults: UserDefaults(suiteName: "com.openchat.tests.lock.voice.\(suite)")!)
        )
    }
}
