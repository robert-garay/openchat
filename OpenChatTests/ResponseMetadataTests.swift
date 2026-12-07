import XCTest
@testable import OpenChat

final class ResponseMetadataTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    func testOpenAIStreamStoresReturnedModelResponseIDAndRequestID() async throws {
        MockURLProtocol.enqueue(
            sse: """
            data: {"id":"chatcmpl-abc","model":"gpt-4o-mini-2024-07-18","choices":[{"delta":{"content":"Hi"}}]}

            data: [DONE]

            """,
            headers: ["x-request-id": "req_123"]
        )

        let collected = try await collectMetadata(
            client: OpenAICompatibleClient(session: makeSession()),
            model: "gpt-4o-mini"
        )
        XCTAssertEqual(collected.text, "Hi")
        XCTAssertEqual(collected.metadata.model, "gpt-4o-mini-2024-07-18")
        XCTAssertEqual(collected.metadata.responseID, "chatcmpl-abc")
        XCTAssertEqual(collected.metadata.requestID, "req_123")
    }

    func testAnthropicStreamStoresReturnedModelAndRequestID() async throws {
        MockURLProtocol.enqueue(
            sse: """
            data: {"type":"message_start","message":{"id":"msg_01","model":"claude-sonnet-4-5","role":"assistant","content":[]}}

            data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hi"}}

            data: {"type":"message_stop"}

            """,
            headers: ["request-id": "req_ant_1"]
        )

        let collected = try await collectMetadata(
            client: AnthropicClient(session: makeSession()),
            model: "claude-sonnet-4-5"
        )
        XCTAssertEqual(collected.text, "Hi")
        XCTAssertEqual(collected.metadata.model, "claude-sonnet-4-5")
        XCTAssertEqual(collected.metadata.responseID, "msg_01")
        XCTAssertEqual(collected.metadata.requestID, "req_ant_1")
    }

    func testOpenRouterChunkDecodesTheRoutedModel() throws {
        let json = #"{"id":"gen-99","model":"openai/gpt-4o-mini","choices":[{"delta":{"content":"Hi"}}]}"#
        let chunk = try JSONDecoder().decode(OpenAIChunk.self, from: Data(json.utf8))
        XCTAssertEqual(chunk.id, "gen-99")
        XCTAssertEqual(chunk.model, "openai/gpt-4o-mini")
        XCTAssertEqual(chunk.choices?.first?.delta?.content.text, "Hi")
    }

    func testCompletionResponsesDecodeModelAndIDWhenPresent() throws {
        let openAI = #"{"id":"chatcmpl-1","model":"gpt-4o-mini","choices":[{"message":{"content":"Hi"}}]}"#
        let decoded = try JSONDecoder().decode(OpenAICompletionResponse.self, from: Data(openAI.utf8))
        XCTAssertEqual(decoded.id, "chatcmpl-1")
        XCTAssertEqual(decoded.model, "gpt-4o-mini")
        XCTAssertEqual(decoded.choices?.first?.message?.content.text, "Hi")

        let anthropic = #"{"id":"msg_9","model":"claude-sonnet-4-5","content":[{"type":"text","text":"Hi"}]}"#
        let message = try JSONDecoder().decode(AnthropicMessagesResponse.self, from: Data(anthropic.utf8))
        XCTAssertEqual(message.id, "msg_9")
        XCTAssertEqual(message.model, "claude-sonnet-4-5")
        XCTAssertEqual(message.content?.first?.text, "Hi")
    }

    func testMissingMetadataDecodesWithoutFailing() throws {
        let chunk = try JSONDecoder().decode(
            OpenAIChunk.self,
            from: Data(#"{"choices":[{"delta":{"content":"Hi"}}]}"#.utf8)
        )
        XCTAssertNil(chunk.id)
        XCTAssertNil(chunk.model)
        XCTAssertEqual(chunk.choices?.first?.delta?.content.text, "Hi")

        let event = try JSONDecoder().decode(
            AnthropicStreamEvent.self,
            from: Data(#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hi"}}"#.utf8)
        )
        XCTAssertNil(event.message?.id)
        XCTAssertNil(event.message?.model)
        XCTAssertEqual(event.delta?.text, "Hi")
    }

    func testRequestIDHeaderNames() {
        let openAI = HTTPURLResponse(
            url: URL(string: "https://example.com")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["X-Request-Id": "req_abc"]
        )
        XCTAssertEqual(openAI.flatMap(ProviderRequestID.value(in:)), "req_abc")

        let anthropic = HTTPURLResponse(
            url: URL(string: "https://example.com")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["request-id": "req_ant"]
        )
        XCTAssertEqual(anthropic.flatMap(ProviderRequestID.value(in:)), "req_ant")

        let missing = HTTPURLResponse(
            url: URL(string: "https://example.com")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: [:]
        )
        XCTAssertNil(missing.flatMap(ProviderRequestID.value(in:)))
    }

    func testAttributionHighlightsADifferentReturnedModel() {
        XCTAssertEqual(
            ReplyAttribution.label(returned: "gpt-x", requested: "gpt-y", seconds: 1.84),
            "gpt-x · 1.84s"
        )
        XCTAssertTrue(ReplyAttribution.mismatches(returned: "gpt-x", requested: "gpt-y"))
        XCTAssertFalse(ReplyAttribution.mismatches(returned: "gpt-y", requested: "gpt-y"))
        XCTAssertFalse(ReplyAttribution.mismatches(returned: nil, requested: "gpt-y"))
        XCTAssertEqual(
            ReplyAttribution.label(returned: nil, requested: "gpt-y", seconds: 1.5),
            "gpt-y · 1.50s"
        )
        XCTAssertNil(ReplyAttribution.label(returned: nil, requested: nil, seconds: nil))
    }

    func testMetadataApplyKeepsTheFirstValues() {
        let message = ChatMessage(role: .assistant, content: "")
        message.apply(ChatResponseMetadata(model: "gpt-a", responseID: "resp-1", requestID: "req-1"))
        message.apply(ChatResponseMetadata(model: "gpt-b", responseID: "resp-2", requestID: "req-2"))
        XCTAssertEqual(message.returnedModelID, "gpt-a")
        XCTAssertEqual(message.responseID, "resp-1")
        XCTAssertEqual(message.requestID, "req-1")
    }

    func testAccumulatorEmitsEachFieldOnce() {
        var accumulator = ResponseMetadataAccumulator()
        let request = accumulator.fresh(ChatResponseMetadata(requestID: "req-1"))
        XCTAssertEqual(request?.requestID, "req-1")
        XCTAssertNil(request?.model)
        let model = accumulator.fresh(ChatResponseMetadata(model: "gpt-a", responseID: "resp-1", requestID: "req-2"))
        XCTAssertEqual(model?.model, "gpt-a")
        XCTAssertEqual(model?.responseID, "resp-1")
        XCTAssertNil(model?.requestID)
        XCTAssertNil(accumulator.fresh(ChatResponseMetadata(model: "gpt-b", responseID: "resp-2", requestID: "req-3")))
    }

    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func collectMetadata(
        client: any ChatCompletionClient,
        model: String
    ) async throws -> (text: String, metadata: ChatResponseMetadata) {
        var metadata = ChatResponseMetadata()
        var text = ""
        for try await event in client.streamReply(
            turns: [ChatTurn(role: .user, content: "hello")],
            model: model,
            baseURL: "https://example.com/v1",
            apiKey: "sk-test"
        ) {
            switch event {
            case .text(let delta):
                text += delta
            case .metadata(let fresh):
                if let model = fresh.model { metadata.model = model }
                if let responseID = fresh.responseID { metadata.responseID = responseID }
                if let requestID = fresh.requestID { metadata.requestID = requestID }
            case .images:
                break
            }
        }
        return (text, metadata)
    }
}
