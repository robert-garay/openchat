import XCTest
@testable import OpenChat

final class KeyCheckMock: MockURLProtocol {}

final class APIKeyValidationTests: XCTestCase {
    override func setUp() {
        super.setUp()
        KeychainStore.service = "com.openchat.apikeys.tests.keycheck.\(UUID().uuidString)"
        KeychainStore.removeAll()
        KeyCheckMock.reset()
    }

    override func tearDown() {
        KeychainStore.removeAll()
        KeyCheckMock.reset()
        super.tearDown()
    }

    func testClassifyDoesNotExposeTheKey() {
        let secret = "sk-live-secret-value"
        let invalid = APIKeyCheckStatus.classify(ProviderModelsError.http(status: 401, body: "bad \(secret)"))
        XCTAssertEqual(invalid, .invalidKey)
        XCTAssertEqual(invalid.label, "Invalid key")
        XCTAssertFalse(invalid.label.contains(secret))
        XCTAssertFalse(invalid.rawValue.contains(secret))

        XCTAssertEqual(APIKeyCheckStatus.classify(ProviderModelsError.http(status: 403, body: secret)), .invalidKey)
        XCTAssertEqual(APIKeyCheckStatus.classify(URLError(.notConnectedToInternet)), .unreachable)
        XCTAssertEqual(APIKeyCheckStatus.classify(ProviderModelsError.http(status: 503, body: "down")), .unreachable)
        XCTAssertEqual(APIKeyCheckStatus.unreachable.label, "Can't reach provider")
    }

    func testCheckerReportsConnectedInvalidAndUnreachable() async throws {
        let provider = try openai()
        let connected = APIKeyChecker(probe: { _, _ in }, timeout: .seconds(1))
        let invalid = APIKeyChecker(
            probe: { _, _ in throw ProviderModelsError.http(status: 401, body: "nope sk-hidden") },
            timeout: .seconds(1)
        )
        let offline = APIKeyChecker(
            probe: { _, _ in throw URLError(.cannotConnectToHost) },
            timeout: .seconds(1)
        )

        let connectedStatus = try await connected.check(provider: provider, apiKey: "sk-hidden")
        let invalidStatus = try await invalid.check(provider: provider, apiKey: "sk-hidden")
        let offlineStatus = try await offline.check(provider: provider, apiKey: "sk-hidden")
        XCTAssertEqual(connectedStatus, .connected)
        XCTAssertEqual(invalidStatus, .invalidKey)
        XCTAssertEqual(offlineStatus, .unreachable)
    }

    func testCheckerTimesOutQuickly() async throws {
        let checker = APIKeyChecker(
            probe: { _, _ in try await Task.sleep(for: .seconds(30)) },
            timeout: .milliseconds(200)
        )
        let started = Date()
        let status = try await checker.check(provider: try openai(), apiKey: "sk-hidden")
        XCTAssertEqual(status, .unreachable)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testInnerCancellationWithoutAnOuterCancelIsUnreachable() async throws {
        let checker = APIKeyChecker(
            probe: { _, _ in throw CancellationError() },
            timeout: .seconds(2)
        )
        let status = try await checker.check(provider: try openai(), apiKey: "sk-hidden")
        XCTAssertEqual(status, .unreachable)
    }

    func testCheckerCanBeCancelled() async throws {
        let checker = APIKeyChecker(
            probe: { _, _ in try await Task.sleep(for: .seconds(30)) },
            timeout: .seconds(60)
        )
        let provider = try openai()
        let task = Task {
            try await checker.check(provider: provider, apiKey: "sk-hidden")
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
        }
    }

    func testCustomAndAnthropicEndpointsAreProbed() async throws {
        let session = makeSession()
        let checker = APIKeyChecker.live(client: ProviderModelsClient(session: session), timeout: .seconds(2))

        KeyCheckMock.enqueue(json: #"{"data":[{"id":"local-model"}]}"#)
        let custom = ConfiguredProvider.customEndpoint(
            name: "Local",
            baseURL: "http://127.0.0.1:11434/v1",
            models: [],
            requiresAPIKey: true
        )
        let customStatus = try await checker.check(provider: custom, apiKey: "sk-custom")
        XCTAssertEqual(customStatus, .connected)
        XCTAssertEqual(KeyCheckMock.lastRequest?.url?.path, "/v1/models")
        XCTAssertEqual(KeyCheckMock.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer sk-custom")

        KeyCheckMock.enqueue(json: #"{"data":[{"id":"claude-sonnet-4-5"}],"has_more":false}"#)
        let anthropic = ConfiguredProvider.fromTemplate(try XCTUnwrap(ProviderTemplate.template(for: "anthropic")))
        let anthropicStatus = try await checker.check(provider: anthropic, apiKey: "sk-ant-test")
        XCTAssertEqual(anthropicStatus, .connected)
        XCTAssertTrue(KeyCheckMock.lastRequest?.url?.path.hasSuffix("/models") == true)
        XCTAssertEqual(KeyCheckMock.lastRequest?.value(forHTTPHeaderField: "x-api-key"), "sk-ant-test")

        KeyCheckMock.enqueue(json: #"{"error":"invalid"}"#, statusCode: 401)
        let rejected = try await checker.check(provider: custom, apiKey: "sk-rejected")
        XCTAssertEqual(rejected, .invalidKey)
    }

    @MainActor
    func testInvalidKeyIsSavedAndFlagged() async throws {
        let secret = "sk-should-stay-secret"
        let checker = APIKeyChecker(
            probe: { _, _ in throw ProviderModelsError.http(status: 401, body: "bad \(secret)") },
            timeout: .seconds(2)
        )
        let defaults = UserDefaults(suiteName: "com.openchat.tests.keycheck.\(UUID().uuidString)")!
        let store = ProviderStore(defaults: defaults, apiKeyChecker: checker)
        store.addFromTemplate(try XCTUnwrap(ProviderTemplate.template(for: "openai")))
        let provider = try XCTUnwrap(store.provider(withID: "openai"))
        store.setAPIKey(secret, for: provider)

        XCTAssertNotNil(store.apiKey(for: provider))
        let deadline = Date().addingTimeInterval(2)
        while store.apiKeyStatus[provider.id] == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(store.apiKeyStatus[provider.id], .invalidKey)
        XCTAssertTrue(store.apiKeyNeedsAttention(provider.id))
        XCTAssertNotNil(store.apiKey(for: provider))

        let reloaded = ProviderStore(defaults: defaults, apiKeyChecker: .accepting)
        XCTAssertEqual(reloaded.apiKeyStatus[provider.id], .invalidKey)
        XCTAssertTrue(reloaded.apiKeyNeedsAttention(provider.id))
    }

    @MainActor
    func testRemovingTheKeyCancelsTheCheck() async throws {
        let checker = APIKeyChecker(
            probe: { _, _ in try await Task.sleep(for: .seconds(30)) },
            timeout: .seconds(60)
        )
        let store = ProviderStore(
            defaults: UserDefaults(suiteName: "com.openchat.tests.keycheck.cancel.\(UUID().uuidString)")!,
            apiKeyChecker: checker
        )
        store.addFromTemplate(try XCTUnwrap(ProviderTemplate.template(for: "openai")))
        let provider = try XCTUnwrap(store.provider(withID: "openai"))
        store.setAPIKey("sk-pending", for: provider)
        XCTAssertTrue(store.apiKeyChecksInFlight.contains(provider.id))

        store.removeAPIKey(for: provider)

        XCTAssertFalse(store.apiKeyChecksInFlight.contains(provider.id))
        XCTAssertNil(store.apiKeyStatus[provider.id])
        XCTAssertNil(store.apiKey(for: provider))
    }

    private func openai() throws -> ConfiguredProvider {
        ConfiguredProvider.fromTemplate(try XCTUnwrap(ProviderTemplate.template(for: "openai")))
    }

    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [KeyCheckMock.self]
        return URLSession(configuration: configuration)
    }
}
