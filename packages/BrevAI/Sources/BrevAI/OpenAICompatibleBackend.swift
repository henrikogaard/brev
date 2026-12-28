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

import Foundation

/// OpenAI-compatible AI backend for BYOK (Bring Your Own Key) and
/// local Ollama-style endpoints. Conforms to `AIBackend` and is
/// transparent about the destination provider in every UI label.
///
/// Supports:
/// - Hosted BYOK: user-supplied API key + OpenAI/Anthropic/etc.
/// - Custom base URLs: any endpoint that speaks the OpenAI chat API.
/// - Local Ollama: `http://localhost:11434/v1` with no API key.
///
/// ADR-0008 requires: disabled by default, explicit per-action opt-in,
/// transparency label visible before content is sent, no training data
/// sent, no telemetry beyond what the chosen provider's API receives.
public actor OpenAICompatibleBackend: AIBackend {
    // MARK: - AIBackend identity

    public nonisolated let identifier: String
    public nonisolated let displayName: String
    public nonisolated let transparencyLabel: String
    public nonisolated let capabilities: AICapabilities = [.streaming, .toolCalling]

    // MARK: - Private state

    private let baseURL: URL
    private let apiKey: String?
    private let modelID: String
    private let maxOutputTokens: Int
    private let urlSession: URLSession

    // MARK: - Init

    /// Creates a BYOK backend for a hosted provider.
    ///
    /// - Parameters:
    ///   - providerName: Human-readable name (e.g. `"OpenAI"`).
    ///   - transparencyLabel: User-facing destination disclosure, if more
    ///     specific than the provider name alone.
    ///   - baseURL: API base, e.g. `https://api.openai.com/v1`.
    ///   - apiKey: Bearer token. `nil` for local endpoints that need
    ///     no auth (Ollama).
    ///   - modelID: Model to use, e.g. `"gpt-4o"` or `"llama3"`.
    ///   - maxOutputTokens: The most the model may write in one answer, with what it thinks first.
    public init(
        providerName: String,
        transparencyLabel: String? = nil,
        baseURL: URL,
        apiKey: String?,
        modelID: String,
        profileID: String? = nil,
        maxOutputTokens: Int = 2048,
        urlSession: URLSession = AIProviderModelDiscovery.sharedInferenceSession
    ) {
        let profilePart = profileID.map { "#\($0)" } ?? ""
        identifier = "openai-compatible-\(baseURL.absoluteString)#\(modelID)\(profilePart)"
        displayName = providerName
        self.transparencyLabel = transparencyLabel
            ?? String(localized: "Sent to: \(providerName)", bundle: .module)
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.modelID = modelID
        self.maxOutputTokens = maxOutputTokens
        self.urlSession = urlSession
    }

    // MARK: - Convenience factories

    /// Standard OpenAI backend with user-supplied API key.
    public static func openAI(apiKey: String, modelID: String = "gpt-4o") -> OpenAICompatibleBackend {
        OpenAICompatibleBackend(
            providerName: "OpenAI",
            baseURL: URL(string: "https://api.openai.com/v1")!,
            apiKey: apiKey,
            modelID: modelID
        )
    }

    /// Local Ollama endpoint (no auth required).
    public static func ollama(
        baseURL: URL = URL(string: "http://localhost:11434/v1")!,
        modelID: String = "llama3"
    ) -> OpenAICompatibleBackend {
        OpenAICompatibleBackend(
            providerName: "Ollama (local)",
            baseURL: baseURL,
            apiKey: nil,
            modelID: modelID
        )
    }

    // MARK: - AIBackend implementation

    public func generateReply(
        to messages: [AIMessage],
        instruction: String?
    ) async throws -> AIResponse {
        let bounded = try AISafetyPolicy.validatedMessages(messages)
        var systemMessages: [OpenAIMessage] = [
            OpenAIMessage(role: "system", content: AISafetyPolicy.untrustedMailSystemInstruction)
        ]
        if let instruction {
            systemMessages.append(OpenAIMessage(role: "system", content: instruction))
        }
        let chatMessages = systemMessages + bounded.messages.map {
            OpenAIMessage(role: $0.role.rawValue, content: $0.content)
        }
        return try await complete(messages: chatMessages)
    }

    public func shortcut(
        _ action: AIShortcutAction,
        on text: String
    ) async throws -> AIResponse {
        let bounded = try AISafetyPolicy.validatedMessages([
            AIMessage(role: .user, content: text)
        ])
        let systemPrompt: String
        switch action {
        case .shorten: systemPrompt = "Shorten the following text. Return only the shortened text."
        case .expand: systemPrompt = "Expand the following text with more detail. Return only the expanded text."
        case .formal: systemPrompt = "Make the following text more formal and professional. Return only the rewritten text."
        case .casual: systemPrompt = "Make the following text more casual and conversational. Return only the rewritten text."
        case .friendly: systemPrompt = "Make the following text warmer and more friendly. Return only the rewritten text."
        case .improveWriting: systemPrompt = "Improve the clarity and flow of the following text. Return only the improved text."
        case .fixSpelling: systemPrompt = "Fix any spelling and grammar errors in the following text. Return only the corrected text."
        case .translate: systemPrompt = "Translate the following text to English. If it is already in English, translate to French. Return only the translation."
        }
        let messages = [
            OpenAIMessage(role: "system", content: systemPrompt),
            OpenAIMessage(role: "user", content: bounded.messages[0].content)
        ]
        return try await complete(messages: messages)
    }

    public nonisolated func streamTurn(
        _ request: AIAgentTurnRequest
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.executeStreamTurn(request, continuation: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: - Streaming Execution

    private func executeStreamTurn(
        _ request: AIAgentTurnRequest,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) async throws {
        let url = baseURL.appendingPathComponent("chat/completions")
        var httpRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        httpRequest.httpMethod = "POST"
        httpRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        httpRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let apiKey {
            httpRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        var serializedMessages: [[String: Any]] = [
            ["role": "system", "content": AISafetyPolicy.untrustedMailSystemInstruction]
        ]
        for msg in request.messages {
            switch msg {
            case .system(let text):
                serializedMessages.append(["role": "system", "content": text])
            case .user(let text):
                serializedMessages.append(["role": "user", "content": text])
            case .assistant(let text, let toolCalls):
                var entry: [String: Any] = ["role": "assistant"]
                if !text.isEmpty {
                    entry["content"] = text
                }
                if !toolCalls.isEmpty {
                    entry["tool_calls"] = toolCalls.map { call in
                        [
                            "id": call.id,
                            "type": "function",
                            "function": [
                                "name": call.name,
                                "arguments": call.argumentsJSON
                            ]
                        ]
                    }
                }
                serializedMessages.append(entry)
            case .toolResult(let result):
                serializedMessages.append([
                    "role": "tool",
                    "tool_call_id": result.toolCallID,
                    "content": result.content
                ])
            }
        }

        var payload: [String: Any] = [
            "model": modelID,
            "messages": serializedMessages,
            "stream": true
        ]
        payload[limitName] = min(request.maxOutputTokens, maxOutputTokens)
        if isOpenAI {
            payload["store"] = false
        }
        if let temperature = request.temperature {
            payload["temperature"] = temperature
        }
        if !request.tools.isEmpty {
            payload["tools"] = request.tools.map { tool in
                [
                    "type": "function",
                    "function": [
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": tool.parametersObject()
                    ]
                ]
            }
        }
        guard AIProviderConfiguration.isAllowedEndpointURL(baseURL) else {
            throw AIBackendError.unavailable("Remote AI endpoints require HTTPS; plaintext HTTP is only allowed for localhost.")
        }
        httpRequest.httpBody = try JSONSerialization.data(withJSONObject: payload)

        do {
            let (bytes, response) = try await urlSession.bytes(for: httpRequest)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard (200 ..< 300).contains(status) else {
                let preview = await redacted(AIShortcutPromptText.readErrorPreview(from: bytes))
                if status == 429 { throw AIBackendError.rateLimited }
                if status == 401 || status == 403 {
                    throw AIBackendError.serverError(
                        statusCode: status,
                        message: "Authorization failed. Check your API key."
                    )
                }
                if AIBackendError.isAboutModel(modelID, status: status, detail: preview) {
                    throw AIBackendError.modelNotFound(modelID)
                }
                throw AIBackendError.serverError(statusCode: status, message: preview)
            }

            var partialToolCalls: [Int: (id: String, name: String, arguments: String)] = [:]
            var usage: AITokenUsage?
            var sawDone = false
            var finishReason: String?

            try await AIShortcutPromptText.readSSEFrames(from: bytes) { frame in
                let raw = frame.data.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else { return }
                if raw == "[DONE]" {
                    sawDone = true
                    return
                }
                guard let data = raw.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { return }

                if let errorObj = json["error"] as? [String: Any] {
                    let message = (errorObj["message"] as? String) ?? "Provider returned a stream error."
                    throw AIBackendError.serverError(statusCode: 200, message: redacted(message))
                }
                if let errorText = json["error"] as? String, !errorText.isEmpty {
                    throw AIBackendError.serverError(statusCode: 200, message: redacted(errorText))
                }

                if let usageObj = json["usage"] as? [String: Any] {
                    let prompt = usageObj["prompt_tokens"] as? Int ?? 0
                    let completion = usageObj["completion_tokens"] as? Int ?? 0
                    usage = AITokenUsage(inputTokens: prompt, outputTokens: completion)
                }

                guard let choices = json["choices"] as? [[String: Any]],
                      let first = choices.first
                else { return }

                if let reason = first["finish_reason"] as? String, !reason.isEmpty {
                    finishReason = reason
                    if reason == "content_filter" {
                        throw AIBackendError.contentFiltered
                    }
                }

                guard let delta = first["delta"] as? [String: Any] else { return }

                if let text = delta["content"] as? String, !text.isEmpty {
                    continuation.yield(.textDelta(text))
                }
                if let reasoning = delta["reasoning_content"] as? String, !reasoning.isEmpty {
                    continuation.yield(.thinkingDelta(reasoning))
                }
                if let deltas = delta["tool_calls"] as? [[String: Any]] {
                    for chunk in deltas {
                        let index = chunk["index"] as? Int ?? 0
                        var current = partialToolCalls[index] ?? (id: "", name: "", arguments: "")
                        if let id = chunk["id"] as? String, !id.isEmpty {
                            current.id = id
                        }
                        if let function = chunk["function"] as? [String: Any] {
                            if let name = function["name"] as? String, !name.isEmpty {
                                current.name += name
                            }
                            if let args = function["arguments"] as? String, !args.isEmpty {
                                current.arguments += args
                            }
                        }
                        partialToolCalls[index] = current
                    }
                }
            }

            guard sawDone || finishReason != nil else {
                throw AIBackendError.networkError("AI stream ended unexpectedly before completion.")
            }
            if let finishReason, !["stop", "tool_calls", "function_call"].contains(finishReason) {
                if finishReason == "content_filter" {
                    throw AIBackendError.contentFiltered
                }
                throw AIBackendError.networkError("AI stream ended with an incomplete finish_reason: \(finishReason).")
            }
            let callPrefix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
            if !partialToolCalls.isEmpty {
                let validToolFinish = finishReason == "tool_calls"
                    || finishReason == "function_call"
                    || finishReason == "stop"
                    || (finishReason == nil && sawDone)
                guard validToolFinish else {
                    throw AIBackendError.networkError("AI stream ended with an incomplete tool call.")
                }
                for index in partialToolCalls.keys.sorted() {
                    guard let built = partialToolCalls[index] else { continue }
                    let trimmedName = built.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedName.isEmpty else {
                        throw AIBackendError.networkError("AI stream produced a tool call without a function name.")
                    }
                    let resolvedID = built.id.isEmpty ? "call_\(callPrefix)_\(index)" : built.id
                    let args = built.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "{}"
                        : built.arguments
                    guard AIShortcutPromptText.isValidJSONObjectString(args) else {
                        throw AIBackendError.networkError("AI stream produced truncated tool call arguments.")
                    }
                    continuation.yield(.toolCallRequested(AIToolCall(
                        id: resolvedID,
                        name: trimmedName,
                        argumentsJSON: args
                    )))
                }
            }
            continuation.yield(.completed(usage: usage))
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as AIBackendError {
            throw error
        } catch {
            throw AIBackendError.networkError(redacted(error.localizedDescription))
        }
    }

    // MARK: - Network

    /// Whether this is OpenAI itself. Its newer models refuse the older name for the limit, which everyone else uses,
    /// and it may keep the answers unless it's asked not to.
    private var isOpenAI: Bool { baseURL.host() == "api.openai.com" }

    private var limitName: String { isOpenAI ? "max_completion_tokens" : "max_tokens" }

    private func complete(messages: [OpenAIMessage]) async throws -> AIResponse {
        let url = baseURL.appendingPathComponent("chat/completions")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        let body = OpenAIChatRequest(
            model: modelID,
            messages: messages,
            maxTokens: isOpenAI ? nil : maxOutputTokens,
            maxCompletionTokens: isOpenAI ? maxOutputTokens : nil,
            store: isOpenAI ? false : nil
        )
        guard AIProviderConfiguration.isAllowedEndpointURL(baseURL) else {
            throw AIBackendError.unavailable("Remote AI endpoints require HTTPS; plaintext HTTP is only allowed for localhost.")
        }
        request.httpBody = try JSONEncoder().encode(body)

        do {
            let (data, response) = try await urlSession.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard (200 ..< 300).contains(status) else {
                // Redact API key and Authorization header from all error messages.
                // Never surface raw server bodies that might echo back credentials.
                let safePreview = redacted(
                    String(data: data.prefix(256), encoding: .utf8) ?? "<binary>"
                )
                if status == 429 {
                    throw AIBackendError.rateLimited
                }
                if status == 401 || status == 403 {
                    throw AIBackendError.serverError(
                        statusCode: status,
                        message: "Authorization failed. Check your API key."
                    )
                }
                if AIBackendError.isAboutModel(modelID, status: status, detail: safePreview) {
                    throw AIBackendError.modelNotFound(modelID)
                }
                throw AIBackendError.serverError(statusCode: status, message: safePreview)
            }
            let decoded = try JSONDecoder().decode(OpenAIChatResponse.self, from: data)
            guard let text = decoded.choices.first?.message.content else {
                throw AIBackendError.serverError(statusCode: status, message: "Empty response")
            }
            return AIResponse(text: text)
        } catch let error as AIBackendError {
            throw error
        } catch {
            // Redact any mention of the API key from transport errors.
            throw AIBackendError.networkError(redacted(error.localizedDescription))
        }
    }

    /// Replaces any occurrence of the API key in `message` with `[REDACTED]`.
    ///
    /// Also strips `Bearer ` prefixes so tokens echoed by error responses
    /// can never appear in a user-visible or logged error message.
    private func redacted(_ message: String) -> String {
        guard let key = apiKey, !key.isEmpty else { return message }
        return message
            .replacingOccurrences(of: key, with: "[REDACTED]")
            .replacingOccurrences(of: "Bearer \(key)", with: "Bearer [REDACTED]")
    }
}

// MARK: - Endpoint validation

public extension OpenAICompatibleBackend {
    /// Validates a candidate base URL for safety.
    ///
    /// Rejects blank URLs, non-HTTP(S) schemes, and public-internet
    /// addresses for Ollama (which should only listen on localhost).
    static func validateEndpoint(
        _ urlString: String,
        isLocal: Bool
    ) -> OpenAIEndpointValidationResult {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .invalid(reason: "Endpoint URL cannot be empty.") }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            return .invalid(reason: "Endpoint URL must start with http:// or https://.")
        }
        if isLocal {
            let host = url.host?.lowercased() ?? ""
            guard host == "localhost" || host == "127.0.0.1" || host == "::1" else {
                return .invalid(
                    reason: "Local AI endpoints must use localhost. "
                        + "Public-internet Ollama endpoints are not supported."
                )
            }
        }
        return .valid(url: url)
    }
}

public enum OpenAIEndpointValidationResult: Equatable, Sendable {
    case valid(url: URL)
    case invalid(reason: String)

    public var isValid: Bool {
        if case .valid = self { return true }
        return false
    }
}

// MARK: - Private DTOs

private struct OpenAIMessage: Codable, Sendable {
    let role: String
    let content: String
}

private struct OpenAIChatRequest: Encodable, Sendable {
    let model: String
    let messages: [OpenAIMessage]
    let maxTokens: Int?
    let maxCompletionTokens: Int?
    let store: Bool?

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case maxTokens = "max_tokens"
        case maxCompletionTokens = "max_completion_tokens"
        case store
    }
}

private struct OpenAIChatResponse: Decodable, Sendable {
    let choices: [Choice]

    struct Choice: Decodable, Sendable {
        let message: OpenAIMessage
    }
}
