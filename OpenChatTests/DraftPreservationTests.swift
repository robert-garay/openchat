@preconcurrency import XCTest
import SwiftData
@testable import OpenChat

@MainActor
final class DraftPreservationTests: XCTestCase {
    private var defaults: UserDefaults!
    private var providerStore: ProviderStore!
    private var modelContext: ModelContext!
    private var conversation: Conversation!
    private var viewModel: ChatViewModel!

    override func setUp() async throws {
        try await super.setUp()
        KeychainStore.service = "com.openchat.apikeys.tests.draft.\(UUID().uuidString)"
        KeychainStore.removeAll()
        CatalogMockURLProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defaults = UserDefaults(suiteName: "com.openchat.tests.draft.\(UUID().uuidString)")
        providerStore = ProviderStore(
            defaults: defaults,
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
    }

    override func tearDown() async throws {
        BackgroundGenerationService.shared.cancelGeneration(for: conversation.id)
        KeychainStore.removeAll()
        viewModel = nil
        try await super.tearDown()
    }

    func testSendWithoutProviderKeepsDraftAndPostsNothing() {
        conversation.providerID = "missing-provider"
        conversation.modelID = "missing-model"
        viewModel.composerText = "What changed in the last reply?"

        viewModel.send()

        XCTAssertEqual(viewModel.composerText, "What changed in the last reply?")
        XCTAssertEqual(conversation.draftMessage, "What changed in the last reply?")
        XCTAssertTrue(conversation.messages.isEmpty)
        guard case .modelUnavailable(let locked, _, let modelID) = viewModel.sendNotice else {
            return XCTFail("expected a model notice, got \(String(describing: viewModel.sendNotice))")
        }
        XCTAssertFalse(locked)
        XCTAssertEqual(modelID, "missing-model")
    }

    func testSendWithoutAPIKeyKeepsDraftAndPostsNothing() throws {
        let template = try XCTUnwrap(ProviderTemplate.template(for: "openai"))
        providerStore.addFromTemplate(template)
        providerStore.liveModelsByProviderID["openai"] = [
            AIModel(id: "gpt-4o-mini", displayName: "GPT-4o mini", capabilities: [])
        ]
        viewModel.composerText = "Keep this"

        viewModel.send()

        XCTAssertEqual(viewModel.composerText, "Keep this")
        XCTAssertEqual(conversation.draftMessage, "Keep this")
        XCTAssertTrue(conversation.messages.isEmpty)
        guard case .fixAPIKey(let providerID, _) = viewModel.sendNotice else {
            return XCTFail("expected an API key notice, got \(String(describing: viewModel.sendNotice))")
        }
        XCTAssertEqual(providerID, "openai")
    }

    func testSendWithKeyPostsAndClearsComposer() throws {
        try configureOpenAI()
        viewModel.composerText = "Hello"

        viewModel.send()

        XCTAssertEqual(viewModel.composerText, "")
        XCTAssertEqual(conversation.draftMessage, "")
        XCTAssertEqual(conversation.messages.filter { $0.role == .user }.map(\.content), ["Hello"])
        XCTAssertNil(viewModel.sendNotice)
    }

    func testRestorePutsFailedUserTextBackInComposer() throws {
        let user = ChatMessage(role: .user, content: "draft that failed")
        user.conversation = conversation
        conversation.messages.append(user)
        modelContext.insert(user)
        let assistant = ChatMessage(role: .assistant, content: "", providerID: "openai", modelID: "gpt-4o-mini")
        assistant.record(ChatErrorCard(cause: "The API key was rejected.", action: .fixAPIKey))
        assistant.conversation = conversation
        conversation.messages.append(assistant)
        modelContext.insert(assistant)

        viewModel.restoreFailedDraft()

        XCTAssertEqual(viewModel.composerText, "draft that failed")
        XCTAssertEqual(conversation.draftMessage, "draft that failed")
        XCTAssertTrue(conversation.messages.isEmpty)
    }

    func testRestoreKeepsPartialAssistantReply() throws {
        let user = ChatMessage(role: .user, content: "partial")
        user.conversation = conversation
        conversation.messages.append(user)
        modelContext.insert(user)
        let assistant = ChatMessage(role: .assistant, content: "Some text", providerID: "openai", modelID: "gpt-4o-mini")
        assistant.record(ChatErrorCard(cause: "The provider couldn't be reached.", action: .retry))
        assistant.conversation = conversation
        conversation.messages.append(assistant)
        modelContext.insert(assistant)

        viewModel.restoreFailedDraft()

        XCTAssertEqual(viewModel.composerText, "")
        XCTAssertEqual(viewModel.editingMessage?.id, user.id)
        XCTAssertEqual(conversation.messages.count, 2)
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
            webSearchStore: WebSearchStore(defaults: UserDefaults(suiteName: "com.openchat.tests.draft.search.\(suite)")!),
            rulesStore: RulesStore(defaults: UserDefaults(suiteName: "com.openchat.tests.draft.rules.\(suite)")!),
            memoryStore: MemoryStore(defaults: UserDefaults(suiteName: "com.openchat.tests.draft.memory.\(suite)")!),
            skillsStore: SkillsStore(defaults: UserDefaults(suiteName: "com.openchat.tests.draft.skills.\(suite)")!),
            voiceModeStore: VoiceModeStore(defaults: UserDefaults(suiteName: "com.openchat.tests.draft.voice.\(suite)")!)
        )
    }
}

final class ChatErrorCardTests: XCTestCase {
    func testUnauthorizedAndForbiddenAskToFixTheKey() {
        let secret = "sk-live-secret-should-not-appear"
        for status in [401, 403] {
            let card = ChatErrorCard.classify(ChatServiceError.http(status: status, body: "invalid \(secret)"))
            XCTAssertEqual(card.action, .fixAPIKey)
            XCTAssertEqual(card.cause, "The API key was rejected.")
            XCTAssertFalse(card.cause.contains(secret))
            XCTAssertFalse(card.cause.contains("Request failed"))
        }
    }

    func testModelNotFoundOpensThePicker() {
        let missing = ChatErrorCard.classify(
            ChatServiceError.http(status: 404, body: "{\"error\":{\"code\":\"model_not_found\"}}")
        )
        XCTAssertEqual(missing.action, .chooseModel)
        XCTAssertEqual(missing.cause, "That model isn't available.")

        let named = ChatErrorCard.classify(
            ChatServiceError.http(status: 400, body: "The model `gpt-x` does not exist")
        )
        XCTAssertEqual(named.action, .chooseModel)

        let anthropic = ChatErrorCard.classify(
            ChatServiceError.http(status: 400, body: "{\"error\":{\"type\":\"not_found_error\",\"message\":\"model: claude-x\"}}")
        )
        XCTAssertEqual(anthropic.action, .chooseModel)

        XCTAssertEqual(ChatErrorCard.classify(ChatServiceError.providerOrModelNotFound).action, .chooseModel)
    }

    func testRateLimitOffersTryAgain() {
        let card = ChatErrorCard.classify(ChatServiceError.http(status: 429, body: "slow down"))
        XCTAssertEqual(card.action, .tryAgain)
        XCTAssertEqual(card.cause, "The provider is rate limiting requests.")
        XCTAssertFalse(card.cause.contains("slow down"))
    }

    func testOfflineAndServerErrorsOfferRetry() {
        let server = ChatErrorCard.classify(ChatServiceError.http(status: 503, body: "unavailable"))
        XCTAssertEqual(server.action, .retry)
        XCTAssertEqual(server.cause, "The provider couldn't be reached.")

        let offline = ChatErrorCard.classify(URLError(.notConnectedToInternet))
        XCTAssertEqual(offline.action, .retry)

        XCTAssertEqual(ChatErrorCard.classify(ChatServiceError.timedOut).action, .retry)
        XCTAssertEqual(ChatErrorCard.classify(ChatServiceError.connectionDropped).action, .retry)
        XCTAssertEqual(ChatErrorCard.classify(ChatServiceError.missingAPIKey).action, .fixAPIKey)
    }

    func testDisplayCauseUsesTheFirstLineOnly() {
        let shown = ChatErrorCard.displayCause("Request failed (401): big blob\nmore")
        XCTAssertEqual(shown, "Request failed (401): big blob")
    }
}

final class SendPreflightTests: XCTestCase {
    func testEmptyAndStreamingDoNothing() {
        XCTAssertEqual(SendPreflight.evaluate(input(hasContent: false)), .ignore)
        XCTAssertEqual(SendPreflight.evaluate(input(isStreaming: true)), .ignore)
    }

    func testMissingModelBlocksWithoutPosting() {
        let result = SendPreflight.evaluate(input(modelFound: false))
        guard case .blocked(.modelUnavailable(false, _, "gpt-4o-mini")) = result else {
            return XCTFail("unexpected \(result)")
        }
    }

    func testMissingKeyBlocks() {
        let result = SendPreflight.evaluate(input(hasAPIKey: false))
        guard case .blocked(.fixAPIKey("openai", _)) = result else {
            return XCTFail("unexpected \(result)")
        }
    }

    func testReadySendProceeds() {
        XCTAssertEqual(SendPreflight.evaluate(input()), .proceed)
    }

    func testFailedExchangeCanBeRestoredWhenTheComposerIsEmpty() {
        let turns = [
            FailedDraftRestore.Turn(isUser: true, hasError: false),
            FailedDraftRestore.Turn(isUser: false, hasError: true)
        ]
        XCTAssertTrue(FailedDraftRestore.canRestore(turns: turns, composerIsEmpty: true))
        XCTAssertFalse(FailedDraftRestore.canRestore(turns: turns, composerIsEmpty: false))
        XCTAssertFalse(FailedDraftRestore.canRestore(turns: [turns[0]], composerIsEmpty: true))
    }

    func testImagesOnATextModelStayInTheComposerPath() {
        let result = SendPreflight.evaluate(input(hasImages: true, supportsVision: false))
        guard case .capability = result else {
            return XCTFail("unexpected \(result)")
        }
    }

    private func input(
        hasContent: Bool = true,
        isStreaming: Bool = false,
        hasImages: Bool = false,
        supportsVision: Bool = true,
        modelFound: Bool = true,
        hasAPIKey: Bool = true
    ) -> SendPreflight.Input {
        SendPreflight.Input(
            hasContent: hasContent,
            isStreaming: isStreaming,
            hasImages: hasImages,
            hasDocuments: false,
            supportsVision: supportsVision,
            supportsFiles: true,
            providerFound: true,
            providerID: "openai",
            providerName: "OpenAI",
            modelID: "gpt-4o-mini",
            modelFound: modelFound,
            requiresAPIKey: true,
            hasAPIKey: hasAPIKey,
            isModelLocked: false
        )
    }
}
