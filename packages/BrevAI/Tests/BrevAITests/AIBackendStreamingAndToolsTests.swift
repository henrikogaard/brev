/*
 Brev - Mail Client for macOS and iOS
 Copyright (c) 2026 Brev contributors

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software and associated documentation files (the "Software"), to deal
 in the Software without restriction, including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, and to permit persons to whom the Software is
 furnished to do so, subject to the conditions in the LICENSE file.
 */

@testable import BrevAI
import Foundation
import Testing

@Suite("BrevAI streaming and native tool-calling adapters")
struct AIBackendStreamingAndToolsTests {
    private static func makeMockSession(
        statusCode: Int = 200,
        contentType: String = "text/event-stream",
        body: String,
        onRequest: @escaping @Sendable (URLRequest) -> Void = { _ in }
    ) -> URLSession {
        let token = UUID().uuidString
        StubAIURLProtocol.register(
            token: token,
            handler: { request in
                onRequest(request)
                let response = HTTPURLResponse(
                    url: request.url ?? URL(string: "https://example.test")!,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": contentType]
                )!
                return (response, Data(body.utf8))
            }
        )
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubAIURLProtocol.self]
        config.httpAdditionalHeaders = ["X-Brev-Stub-Token": token]
        return URLSession(configuration: config)
    }

    private static let sampleTool = AIToolDefinition(
        name: "search_messages",
        description: "Search locally cached mail",
        parametersJSONSchema: #"{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}"#
    )

    @Test("OpenAICompatibleBackend streams text deltas and reassembles fragmented tool_calls over SSE")
    func openAICompatibleStreamingAndToolCalls() async throws {
        let sse = """
        data: {"choices":[{"delta":{"content":"Let me "}}]}

        data: {"choices":[{"delta":{"content":"check."}}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"search_messages","arguments":"{\\"query\\":"}}]}}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\\"invoice\\"}"}}]}}]}

        data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":42,"completion_tokens":18}}

        data: [DONE]

        """

        let capture = CapturedRequestBox()
        let session = Self.makeMockSession(body: sse) { req in
            capture.store(req)
        }
        let backend = OpenAICompatibleBackend(
            providerName: "OpenAI",
            baseURL: URL(string: "https://api.openai.com/v1")!,
            apiKey: "sk-test-secret",
            modelID: "gpt-4o",
            urlSession: session
        )

        #expect(backend.capabilities.contains(.streaming))
        #expect(backend.capabilities.contains(.toolCalling))

        var events: [AIStreamEvent] = []
        let request = AIAgentTurnRequest(
            messages: [.system("Be concise."), .user("Find invoices")],
            tools: [Self.sampleTool]
        )
        for try await event in backend.streamTurn(request) {
            events.append(event)
        }

        let text = events.compactMap { if case .textDelta(let s) = $0 { return s } else { return nil } }.joined()
        #expect(text == "Let me check.")
        let toolCalls = events.compactMap { if case .toolCallRequested(let call) = $0 { return call } else { return nil } }
        #expect(toolCalls.count == 1)
        #expect(toolCalls.first?.id == "call_1")
        #expect(toolCalls.first?.name == "search_messages")
        #expect(toolCalls.first?.argumentsJSON == #"{"query":"invoice"}"#)
        #expect(capture.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-secret")
    }

    @Test("AnthropicMessagesBackend streams text and tool_use with prompt caching and x-api-key header")
    func anthropicMessagesStreamingAndCaching() async throws {
        let sse = """
        event: message_start
        data: {"type":"message_start","message":{"usage":{"input_tokens":100,"cache_read_input_tokens":80}}}

        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Searching now."}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":0}

        event: content_block_start
        data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_1","name":"search_messages"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\\"query\\":\\"suno\\"}"}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":1}

        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":22}}

        event: message_stop
        data: {"type":"message_stop"}

        """

        let capture = CapturedRequestBox()
        let session = Self.makeMockSession(body: sse) { req in
            capture.store(req)
        }
        let backend = AnthropicMessagesBackend(
            apiKey: "sk-ant-secret",
            modelID: "claude-sonnet-4-5",
            urlSession: session
        )

        #expect(backend.capabilities.contains(.streaming))
        #expect(backend.capabilities.contains(.toolCalling))
        #expect(backend.capabilities.contains(.promptCaching))
        #expect(backend.transparencyLabel == "Sent to: Anthropic")

        var events: [AIStreamEvent] = []
        let request = AIAgentTurnRequest(
            messages: [.system("System rules."), .user("Check Suno")],
            tools: [Self.sampleTool]
        )
        for try await event in backend.streamTurn(request) {
            events.append(event)
        }

        let text = events.compactMap { if case .textDelta(let s) = $0 { return s } else { return nil } }.joined()
        #expect(text == "Searching now.")
        let toolCalls = events.compactMap { if case .toolCallRequested(let call) = $0 { return call } else { return nil } }
        #expect(toolCalls == [AIToolCall(id: "toolu_1", name: "search_messages", argumentsJSON: #"{"query":"suno"}"#)])
        #expect(capture.lastRequest?.value(forHTTPHeaderField: "x-api-key") == "sk-ant-secret")
        #expect(capture.lastRequest?.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        let bodyString = capture.lastBodyString ?? ""
        #expect(bodyString.contains("ephemeral"))
    }

    @Test("OpenAIResponsesBackend streams output_text deltas and function_call items over /responses")
    func openAIResponsesStreamingAndFunctionCalls() async throws {
        let sse = """
        event: response.output_text.delta
        data: {"type":"response.output_text.delta","delta":"Checking calendar."}

        event: response.output_item.done
        data: {"type":"response.output_item.done","item":{"type":"function_call","call_id":"fc_9","name":"search_messages","arguments":"{\\"query\\":\\"meeting\\"}"}}

        event: response.completed
        data: {"type":"response.completed","response":{"usage":{"input_tokens":50,"output_tokens":12}}}

        """

        let capture = CapturedRequestBox()
        let session = Self.makeMockSession(body: sse) { req in
            capture.store(req)
        }
        let backend = OpenAIResponsesBackend(
            providerName: "OpenAI",
            baseURL: URL(string: "https://api.openai.com/v1")!,
            apiKey: "sk-resp-secret",
            modelID: "gpt-5",
            urlSession: session
        )

        #expect(backend.capabilities.contains(.streaming))
        #expect(backend.capabilities.contains(.toolCalling))

        var events: [AIStreamEvent] = []
        let request = AIAgentTurnRequest(
            messages: [.system("Helpful mail assistant"), .user("Find meetings")],
            tools: [Self.sampleTool]
        )
        for try await event in backend.streamTurn(request) {
            events.append(event)
        }

        let text = events.compactMap { if case .textDelta(let s) = $0 { return s } else { return nil } }.joined()
        #expect(text == "Checking calendar.")
        let toolCalls = events.compactMap { if case .toolCallRequested(let call) = $0 { return call } else { return nil } }
        #expect(toolCalls == [AIToolCall(id: "fc_9", name: "search_messages", argumentsJSON: #"{"query":"meeting"}"#)])
        #expect(capture.lastRequest?.url?.path.hasSuffix("/responses") == true)
    }

    @Test("GeminiGenerateContentBackend sends API key in header only and streams text + functionCall parts")
    func geminiStreamingAndFunctionCalls() async throws {
        let sse = """
        data: {"candidates":[{"content":{"parts":[{"text":"Looking up mail."}]}}]}

        data: {"candidates":[{"content":{"parts":[{"functionCall":{"name":"search_messages","args":{"query":"receipt"}}}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":30,"candidatesTokenCount":10}}

        """

        let capture = CapturedRequestBox()
        let session = Self.makeMockSession(body: sse) { req in
            capture.store(req)
        }
        let backend = GeminiGenerateContentBackend(
            apiKey: "gemini-secret-key",
            modelID: "gemini-2.5-flash",
            urlSession: session
        )

        #expect(backend.capabilities.contains(.streaming))
        #expect(backend.capabilities.contains(.toolCalling))

        var events: [AIStreamEvent] = []
        let request = AIAgentTurnRequest(
            messages: [.system("Mail helper"), .user("Find receipts")],
            tools: [Self.sampleTool]
        )
        for try await event in backend.streamTurn(request) {
            events.append(event)
        }

        let text = events.compactMap { if case .textDelta(let s) = $0 { return s } else { return nil } }.joined()
        #expect(text == "Looking up mail.")
        let toolCalls = events.compactMap { if case .toolCallRequested(let call) = $0 { return call } else { return nil } }
        #expect(toolCalls.count == 1)
        #expect(toolCalls.first?.name == "search_messages")
        #expect(toolCalls.first?.argumentsJSON.contains("receipt") == true)
        #expect(capture.lastRequest?.value(forHTTPHeaderField: "x-goog-api-key") == "gemini-secret-key")
        #expect(capture.lastRequest?.url?.absoluteString.contains("gemini-secret-key") == false)
    }

    @Test("streaming adapters reject truncated EOF, malformed tool JSON, and HTTP-200 in-stream error frames")
    func streamingAdaptersRejectIncompleteAndErrorStreams() async {
        // 1. OpenAI-compatible: truncated tool call JSON without [DONE]/finish_reason -> throws.
        let truncatedOpenAI = """
        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"search_messages","arguments":"{\\"query\\":"}}]}}]}

        """
        let openAIBackend = OpenAICompatibleBackend(
            providerName: "OpenAI",
            baseURL: URL(string: "https://api.openai.com/v1")!,
            apiKey: "sk-secret-key",
            modelID: "gpt-4o",
            urlSession: Self.makeMockSession(body: truncatedOpenAI)
        )
        await #expect(throws: AIBackendError.self) {
            for try await _ in openAIBackend.streamTurn(AIAgentTurnRequest(messages: [.user("Hi")], tools: [Self.sampleTool])) {}
        }

        // 2. OpenAI-compatible: HTTP 200 in-stream error redacts API key and throws serverError.
        let errorOpenAI = """
        data: {"error":{"message":"Quota exceeded for sk-secret-key"}}

        """
        let openAIErrorBackend = OpenAICompatibleBackend(
            providerName: "OpenAI",
            baseURL: URL(string: "https://api.openai.com/v1")!,
            apiKey: "sk-secret-key",
            modelID: "gpt-4o",
            urlSession: Self.makeMockSession(body: errorOpenAI)
        )
        do {
            for try await _ in openAIErrorBackend.streamTurn(AIAgentTurnRequest(messages: [.user("Hi")], tools: [])) {}
            Issue.record("Expected serverError for HTTP 200 in-stream error")
        } catch AIBackendError.serverError(_, let message) {
            #expect(!message.contains("sk-secret-key"))
            #expect(message.contains("[REDACTED]"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        // 3. OpenAI Responses: response.failed and premature EOF -> throw.
        let failedResponses = """
        event: response.failed
        data: {"type":"response.failed","response":{"error":{"message":"Upstream failure"}}}

        """
        let responsesBackend = OpenAIResponsesBackend(
            providerName: "OpenAI",
            baseURL: URL(string: "https://api.openai.com/v1")!,
            apiKey: "sk-resp",
            modelID: "gpt-5",
            urlSession: Self.makeMockSession(body: failedResponses)
        )
        await #expect(throws: AIBackendError.self) {
            for try await _ in responsesBackend.streamTurn(AIAgentTurnRequest(messages: [.user("Hi")], tools: [])) {}
        }

        // The ChatGPT sign-in token is not in `apiKey`, and must not be repeated either.
        let echoedToken = """
        event: response.failed
        data: {"type":"response.failed","response":{"error":{"message":"Bad header: Bearer chatgpt-session-token"}}}

        """
        let signedInBackend = OpenAIResponsesBackend(
            apiKey: nil, tokenProvider: { "chatgpt-session-token" }, modelID: "gpt-5",
            urlSession: Self.makeMockSession(body: echoedToken)
        )
        do {
            for try await _ in signedInBackend.streamTurn(AIAgentTurnRequest(messages: [.user("Hi")], tools: [])) {}
            Issue.record("Expected serverError for response.failed")
        } catch AIBackendError.serverError(_, let message) {
            #expect(message == "Bad header: Bearer [REDACTED]")
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        // 4. Anthropic: premature EOF before message_stop -> throws.
        let truncatedAnthropic = """
        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Partial"}}

        """
        let anthropicBackend = AnthropicMessagesBackend(
            apiKey: "sk-ant",
            modelID: "claude-sonnet-4-5",
            urlSession: Self.makeMockSession(body: truncatedAnthropic)
        )
        await #expect(throws: AIBackendError.self) {
            for try await _ in anthropicBackend.streamTurn(AIAgentTurnRequest(messages: [.user("Hi")], tools: [])) {}
        }

        // 5. Gemini: SAFETY finishReason and premature EOF -> throw.
        let safetyGemini = """
        data: {"candidates":[{"content":{"parts":[{"text":"..."}]},"finishReason":"SAFETY"}]}

        """
        let geminiBackend = GeminiGenerateContentBackend(
            apiKey: "gem-key",
            modelID: "gemini-2.5-flash",
            urlSession: Self.makeMockSession(body: safetyGemini)
        )
        await #expect(throws: AIBackendError.contentFiltered) {
            for try await _ in geminiBackend.streamTurn(AIAgentTurnRequest(messages: [.user("Hi")], tools: [])) {}
        }

        // 6. Gemini: malformed non-object or explicit null functionCall args and MAX_TOKENS finishReason must throw.
        let malformedArgsGemini = """
        data: {"candidates":[{"content":{"parts":[{"functionCall":{"name":"search_messages","args":"broken-string"}}]},"finishReason":"STOP"}]}

        """
        let malformedGeminiBackend = GeminiGenerateContentBackend(
            apiKey: "gem-key",
            modelID: "gemini-2.5-flash",
            urlSession: Self.makeMockSession(body: malformedArgsGemini)
        )
        await #expect(throws: AIBackendError.self) {
            for try await _ in malformedGeminiBackend.streamTurn(
                AIAgentTurnRequest(messages: [.user("Hi")], tools: [Self.sampleTool])
            ) {}
        }

        let nullArgsGemini = """
        data: {"candidates":[{"content":{"parts":[{"functionCall":{"name":"search_messages","args":null}}]},"finishReason":"STOP"}]}

        """
        let nullArgsGeminiBackend = GeminiGenerateContentBackend(
            apiKey: "gem-key",
            modelID: "gemini-2.5-flash",
            urlSession: Self.makeMockSession(body: nullArgsGemini)
        )
        await #expect(throws: AIBackendError.self) {
            for try await _ in nullArgsGeminiBackend.streamTurn(
                AIAgentTurnRequest(messages: [.user("Hi")], tools: [Self.sampleTool])
            ) {}
        }

        // Profiles sharing the same host with different profile IDs, paths, or models must produce distinct identifiers.
        let sameHostA = OpenAICompatibleBackend(
            providerName: "Proxy A",
            baseURL: URL(string: "https://api.example.com/v1")!,
            apiKey: "k1",
            modelID: "gpt-4o",
            profileID: "profile-a"
        )
        let sameHostB = OpenAICompatibleBackend(
            providerName: "Proxy B",
            baseURL: URL(string: "https://api.example.com/v1")!,
            apiKey: "k2",
            modelID: "gpt-4o",
            profileID: "profile-b"
        )
        #expect(sameHostA.identifier != sameHostB.identifier)

        let maxTokensGemini = """
        data: {"candidates":[{"content":{"parts":[{"text":"partial"}]},"finishReason":"MAX_TOKENS"}]}

        """
        let maxTokensGeminiBackend = GeminiGenerateContentBackend(
            apiKey: "gem-key",
            modelID: "gemini-2.5-flash",
            urlSession: Self.makeMockSession(body: maxTokensGemini)
        )
        await #expect(throws: AIBackendError.self) {
            for try await _ in maxTokensGeminiBackend.streamTurn(AIAgentTurnRequest(messages: [.user("Hi")], tools: [])) {}
        }

        // 7. OpenAI-compatible: finish_reason="length" must NOT be overridden by trailing [DONE].
        let lengthThenDoneOpenAI = """
        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"search_messages","arguments":"{\\"query\\":\\"hi\\"}"}}]},"finish_reason":"length"}]}

        data: [DONE]

        """
        let lengthOpenAIBackend = OpenAICompatibleBackend(
            providerName: "OpenAI",
            baseURL: URL(string: "https://api.openai.com/v1")!,
            apiKey: "sk-len",
            modelID: "gpt-4o",
            urlSession: Self.makeMockSession(body: lengthThenDoneOpenAI)
        )
        await #expect(throws: AIBackendError.self) {
            for try await _ in lengthOpenAIBackend.streamTurn(
                AIAgentTurnRequest(messages: [.user("Hi")], tools: [Self.sampleTool])
            ) {}
        }

        // 8. Gemini emits globally unique call IDs across separate turns so history resolution never collides.
        let toolGemini = """
        data: {"candidates":[{"content":{"parts":[{"functionCall":{"name":"search_messages","args":{"query":"invoice"}}}]},"finishReason":"STOP"}]}

        """
        let turn1Backend = GeminiGenerateContentBackend(
            apiKey: "gem-key",
            modelID: "gemini-2.5-flash",
            urlSession: Self.makeMockSession(body: toolGemini)
        )
        let turn2Backend = GeminiGenerateContentBackend(
            apiKey: "gem-key",
            modelID: "gemini-2.5-flash",
            urlSession: Self.makeMockSession(body: toolGemini)
        )
        var turn1IDs: [String] = []
        var turn2IDs: [String] = []
        if let stream1 = try? await Self.collectToolCallIDs(backend: turn1Backend) {
            turn1IDs = stream1
        }
        if let stream2 = try? await Self.collectToolCallIDs(backend: turn2Backend) {
            turn2IDs = stream2
        }
        #expect(turn1IDs.count == 1)
        #expect(turn2IDs.count == 1)
        #expect(turn1IDs != turn2IDs)
    }

    private static func collectToolCallIDs(backend: any AIBackend) async throws -> [String] {
        var ids: [String] = []
        for try await event in backend.streamTurn(AIAgentTurnRequest(messages: [.user("Hi")], tools: [sampleTool])) {
            if case .toolCallRequested(let call) = event {
                ids.append(call.id)
            }
        }
        return ids
    }

    @Test("default AIBackend.streamTurn synthesizes textDelta + completed for non-streaming backends")
    func defaultStreamTurnFallback() async throws {
        struct LegacyBackend: AIBackend {
            let identifier = "legacy"
            let displayName = "Legacy"
            let transparencyLabel = "On this Mac"

            func generateReply(to _: [AIMessage], instruction _: String?) async throws -> AIResponse {
                AIResponse(text: "Single-shot answer")
            }

            func shortcut(_: AIShortcutAction, on text: String) async throws -> AIResponse {
                AIResponse(text: text)
            }
        }

        let backend = LegacyBackend()
        #expect(backend.capabilities.isEmpty)
        var events: [AIStreamEvent] = []
        for try await event in backend.streamTurn(AIAgentTurnRequest(messages: [.user("Hi")])) {
            events.append(event)
        }
        #expect(events == [.textDelta("Single-shot answer"), .completed(usage: nil)])
    }
}

private final class CapturedRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: URLRequest?
    private var body: String?

    var lastRequest: URLRequest? { lock.withLock { request } }
    var lastBodyString: String? { lock.withLock { body } }

    func store(_ req: URLRequest) {
        let extractedBody: String?
        if let data = req.httpBody {
            extractedBody = String(data: data, encoding: .utf8)
        } else if let stream = req.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count > 0 { data.append(buffer, count: count) } else { break }
            }
            extractedBody = String(data: data, encoding: .utf8)
        } else {
            extractedBody = nil
        }
        lock.withLock {
            request = req
            body = extractedBody
        }
    }
}

/// Answers the requests of sessions that carry a registered token, so no test reaches the network.
final class StubAIURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    private static var handlers: [String: Handler] = [:]

    static func register(token: String, handler: @escaping Handler) {
        lock.withLock { handlers[token] = handler }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-Brev-Stub-Token") != nil
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let token = request.value(forHTTPHeaderField: "X-Brev-Stub-Token") ?? ""
        let handler = Self.lock.withLock { Self.handlers[token] }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
