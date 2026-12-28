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

/// What current models ask of a service someone adds with their own key.
@Suite("Models of your own AI services")
struct AIServiceModelsTests {
    /// Models Brev has suggested that are shut down, or will be by the middle of January 2027.
    private static let shutDown = ["claude-sonnet-4-5", "gpt-5-mini", "gpt-4.1-mini", "gemini-2.5-flash"]

    @Test("Brev suggests no model that has been shut down", arguments: AIProviderKind.allCases)
    func suggestedModels(kind: AIProviderKind) {
        #expect(!Self.shutDown.contains(kind.defaultModelID))
    }

    @Test("A service that no longer has the model says which one, and where to choose another", arguments: [
        (AIProviderKind.anthropic, 404, #"{"type":"error","error":{"type":"not_found_error","message":"model: old"}}"#),
        (.openAIResponses, 400, #"{"error":{"message":"The requested model 'old' does not exist.","code":"model_not_found"}}"#),
        (.gemini, 404, #"{"error":{"code":404,"message":"models/old is not found for API version v1beta"}}"#),
        (.openRouter, 404, #"{"error":{"message":"No endpoints found for old.","code":404}}"#),
        (.mistral, 400, #"{"object":"error","message":"Invalid model: old","type":"invalid_model","code":"1500"}"#)
    ])
    func missingModel(kind: AIProviderKind, status: Int, answer: String) async throws {
        let service = Service(status: status, answers: [answer])
        let backend = try await service.backend(kind, model: "old")
        await #expect(throws: AIBackendError.modelNotFound("old")) {
            for try await _ in backend.streamTurn(AIAgentTurnRequest(messages: [.user("Hi")])) {}
        }
        await #expect(throws: AIBackendError.modelNotFound("old")) {
            _ = try await backend.shortcut(.shorten, on: "Hello there")
        }
    }

    @Test("A wrong address is not taken for a missing model")
    func wrongAddress() async throws {
        let backend = try await Service(status: 404, answers: ["404 page not found"])
            .backend(.customOpenAICompatible, model: "old", address: "https://ai.example.com")
        await #expect(throws: AIBackendError.serverError(statusCode: 404, message: "404 page not found")) {
            for try await _ in backend.streamTurn(AIAgentTurnRequest(messages: [.user("Hi")])) {}
        }
        await #expect(throws: AIBackendError.serverError(statusCode: 404, message: "404 page not found")) {
            _ = try await backend.shortcut(.shorten, on: "Hello there")
        }
    }

    @Test("A key that is refused is not taken for a missing model")
    func refusedKey() async throws {
        let backend = try await Service(status: 401, answers: ["{}"]).backend(.anthropic)
        await #expect(throws: AIBackendError.serverError(
            statusCode: 401, message: "Authorization failed. Check your Anthropic API key."
        )) {
            for try await _ in backend.streamTurn(AIAgentTurnRequest(messages: [.user("Hi")])) {}
        }
    }

    @Test("A model has room to think before it answers", arguments: [
        (AIProviderKind.anthropic, "max_tokens"), (.openAIResponses, "max_output_tokens"), (.openRouter, "max_tokens"),
        (.openAICompatible, "max_completion_tokens")
    ])
    func roomToThink(kind: AIProviderKind, limit: String) async throws {
        let service = Service(status: 500, answers: [""])
        let backend = try await service.backend(kind)
        for try await _ in backend.streamTurn(AIAgentTurnRequest(messages: [.user("Hi")])).prefixUntilError() {}
        let sent = try #require(service.sent.first)
        #expect(sent[limit] as? Int == 16000)
        #expect(sent.keys.filter { $0.hasPrefix("max_") } == [limit])
    }

    @Test("A server of one's own keeps the limit its model can hold", arguments: [
        AIProviderKind.ollamaLocal, .lmStudio, .customOpenAICompatible
    ])
    func ownServer(kind: AIProviderKind) async throws {
        let service = Service(status: 500, answers: [""])
        let backend = try await service.backend(kind, address: "http://localhost:9999/v1")
        for try await _ in backend.streamTurn(AIAgentTurnRequest(messages: [.user("Hi")])).prefixUntilError() {}
        _ = try? await backend.shortcut(.shorten, on: "Hello there")
        #expect(service.sent.map { $0["max_tokens"] as? Int } == [2048, 2048])
        #expect(service.sent.allSatisfy { $0["store"] == nil })
    }

    @Test("A rewrite sends nothing that newer models refuse")
    func rewrite() async throws {
        let service = Service(answers: [#"{"choices":[{"message":{"role":"assistant","content":"Hi"}}]}"#])
        #expect(try await service.backend(.openAICompatible).shortcut(.shorten, on: "Hello there").text == "Hi")
        let sent = try #require(service.sent.first)
        #expect(Set(sent.keys) == ["model", "messages", "max_completion_tokens", "store"])
        #expect(sent["store"] as? Bool == false)
    }

    @Test("OpenAI is asked not to keep the conversation", arguments: [AIProviderKind.openAIResponses, .openAICompatible])
    func openAIKeepsNothing(kind: AIProviderKind) async throws {
        let service = Service(status: 500, answers: [""])
        let backend = try await service.backend(kind)
        for try await _ in backend.streamTurn(AIAgentTurnRequest(messages: [.user("Hi")])).prefixUntilError() {}
        #expect(try #require(service.sent.first)["store"] as? Bool == false)
    }

    @Test("Gemini gets back what it sent along with a call, and the answers to calls made together in one message")
    func geminiSignatures() async throws {
        let service = Service(answers: [
            """
            data: {"candidates":[{"content":{"parts":[\
            {"functionCall":{"id":"g1","name":"search_messages","args":{"query":"rent"}},"thoughtSignature":"c2lnbmVk"},\
            {"functionCall":{"id":"g2","name":"list_accounts","args":{}}}]},"finishReason":"STOP"}]}


            """,
            #"data: {"candidates":[{"content":{"parts":[{"text":"Done"}]},"finishReason":"STOP"}]}"# + "\n\n"
        ])
        let backend = try await service.backend(.gemini)
        var calls: [AIToolCall] = []
        for try await event in backend.streamTurn(AIAgentTurnRequest(messages: [.user("Rent?")])) {
            if case .toolCallRequested(let call) = event { calls.append(call) }
        }
        #expect(calls.map(\.id) == ["g1", "g2"])
        #expect(calls.map(\.signature) == ["c2lnbmVk", nil])

        func answers(to calls: [AIToolCall]) -> [AIAgentMessage] {
            calls.map { .toolResult(AIToolResult(toolCallID: $0.id, name: $0.name, content: "[]")) }
        }
        let history: [AIAgentMessage] = [.user("Rent?"), .assistant(text: "", toolCalls: calls)] + answers(to: calls)
        for try await _ in backend.streamTurn(AIAgentTurnRequest(messages: history)) {}

        let contents = try #require(service.sent.last?["contents"] as? [[String: Any]])
        #expect(contents.map { $0["role"] as? String } == ["user", "model", "user"])
        let asked = try #require(contents[1]["parts"] as? [[String: Any]])
        #expect(asked.map { $0["thoughtSignature"] as? String } == ["c2lnbmVk", nil])
        #expect(asked.map { ($0["functionCall"] as? [String: Any])?["id"] as? String } == ["g1", "g2"])
        let answered = try #require(contents[2]["parts"] as? [[String: Any]])
        #expect(answered.map { ($0["functionResponse"] as? [String: Any])?["id"] as? String } == ["g1", "g2"])
    }

    @Test("A call that Brev has emptied goes back without the service's own notes")
    func emptiedCall() async throws {
        let call = AIToolCall(id: "g1", name: "search_messages", argumentsJSON: #"{"query":"rent"}"#, signature: "c2lnbmVk")
        #expect(call.renamed(to: "g1-2").signature == "c2lnbmVk")
        let emptied = call.withoutContent()
        #expect(emptied.argumentsJSON == "{}")
        #expect(AIToolCall(id: "a", name: "b", argumentsJSON: "{}").withoutContent().signature == nil)

        let service = Service(answers: [
            #"data: {"candidates":[{"content":{"parts":[{"text":"Done"}]},"finishReason":"STOP"}]}"# + "\n\n"
        ])
        let history: [AIAgentMessage] = [
            .user("Rent?"), .assistant(text: "", toolCalls: [emptied]),
            .toolResult(AIToolResult(toolCallID: "g1", name: "search_messages", content: "[]"))
        ]
        for try await _ in try await service.backend(.gemini).streamTurn(AIAgentTurnRequest(messages: history)) {}
        let contents = try #require(service.sent.first?["contents"] as? [[String: Any]])
        let part = try #require((contents[1]["parts"] as? [[String: Any]])?.first)
        // Google's documented value for a call without a signature.
        #expect(part["thoughtSignature"] as? String == "skip_thought_signature_validator")
    }
}

/// A made-up service that gives the same answers in order and remembers what it was sent.
private final class Service: @unchecked Sendable {
    private let lock = NSLock()
    private let status: Int
    private var answers: [String]
    private var bodies: [Data] = []
    private let token = UUID().uuidString

    init(status: Int = 200, answers: [String]) {
        self.status = status
        self.answers = answers
    }

    var sent: [[String: Any]] {
        lock.withLock { bodies }.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    func backend(_ kind: AIProviderKind, model: String? = nil, address: String? = nil) async throws -> any AIBackend {
        StubAIURLProtocol.register(token: token) { [self] request in
            let answer = lock.withLock {
                bodies.append(request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data())
                return answers.count > 1 ? answers.removeFirst() : answers[0]
            }
            let url = try #require(request.url)
            return try (
                #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)), Data(answer.utf8)
            )
        }
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [StubAIURLProtocol.self]
        session.httpAdditionalHeaders = ["X-Brev-Stub-Token": token]
        let defaults = try #require(UserDefaults(suiteName: token))
        defer { defaults.removePersistentDomain(forName: token) }
        let store = AIProviderConfigurationStore(defaults: defaults)
        let name = model ?? (kind.defaultModelID.isEmpty ? "local" : kind.defaultModelID)
        try store.save([#require(AIProviderConfiguration(
            id: AIProviderID("test"), kind: kind, displayName: "Test",
            endpointURL: #require(URL(string: address ?? kind.defaultEndpointURLString)), modelID: name,
            isEnabled: true, isDefault: true, assignedAccountID: nil
        ))])
        let resolver = AIProviderBackendResolver(
            defaults: defaults, secretStore: Key(), responsesURLSession: URLSession(configuration: session)
        )
        return try #require(await resolver.backend(for: AIProviderID("test")))
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(contentsOf: buffer[..<count])
        }
        return data
    }

    private struct Key: AIProviderSecretStore {
        func apiKey(for _: AIProviderID) async throws -> String? { "key" }
        func setAPIKey(_: String, for _: AIProviderID) async throws {}
        func deleteAPIKey(for _: AIProviderID) async throws {}
    }
}

private extension AsyncThrowingStream where Failure == Error {
    /// What comes before the stream fails. For tests that only look at what was sent.
    func prefixUntilError() -> AsyncStream<Element> {
        AsyncStream { continuation in
            Task {
                do { for try await element in self {
                    continuation.yield(element)
                } } catch {}
                continuation.finish()
            }
        }
    }
}
