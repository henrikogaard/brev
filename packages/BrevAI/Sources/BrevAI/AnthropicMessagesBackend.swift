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

/// Native zero-dependency Anthropic Messages API (`/v1/messages`) backend with SSE streaming,
/// native `tool_use`, and ephemeral prompt caching for system instructions and tool definitions.
public actor AnthropicMessagesBackend: AIBackend {
    public nonisolated let identifier: String
    public nonisolated let displayName: String
    public nonisolated let transparencyLabel: String
    public nonisolated let capabilities: AICapabilities = [.streaming, .toolCalling, .promptCaching]

    private static let defaultBaseURL = URL(string: "https://api.anthropic.com/v1")!
    private static let apiVersion = "2023-06-01"

    private let baseURL: URL
    private let apiKey: String
    private let modelID: String
    private let urlSession: URLSession

    /// Creates a native Anthropic Messages API backend.
    public init(
        providerName: String = "Anthropic",
        transparencyLabel: String? = nil,
        baseURL: URL = URL(string: "https://api.anthropic.com/v1")!,
        apiKey: String,
        modelID: String = AIProviderKind.anthropic.defaultModelID,
        profileID: String? = nil,
        urlSession: URLSession = AIProviderModelDiscovery.sharedInferenceSession
    ) {
        let profilePart = profileID.map { "#\($0)" } ?? ""
        identifier = "anthropic-\(baseURL.absoluteString)#\(modelID)\(profilePart)"
        displayName = providerName
        self.transparencyLabel = transparencyLabel
            ?? String(localized: "Sent to: \(providerName)", bundle: .module)
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.modelID = modelID
        self.urlSession = urlSession
    }

    public func generateReply(
        to messages: [AIMessage],
        instruction: String?
    ) async throws -> AIResponse {
        let bounded = try AISafetyPolicy.validatedMessages(messages)
        var agentMessages: [AIAgentMessage] = []
        if let instruction, !instruction.isEmpty {
            agentMessages.append(.system(instruction))
        }
        for msg in bounded.messages {
            switch msg.role {
            case .system: agentMessages.append(.system(msg.content))
            case .user: agentMessages.append(.user(msg.content))
            case .assistant: agentMessages.append(.assistant(text: msg.content))
            }
        }
        var collected = ""
        for try await event in streamTurn(AIAgentTurnRequest(messages: agentMessages)) {
            if case .textDelta(let delta) = event {
                collected += delta
            }
        }
        guard !collected.isEmpty else {
            throw AIBackendError.serverError(statusCode: 200, message: "Empty response")
        }
        return AIResponse(text: collected)
    }

    public func shortcut(
        _ action: AIShortcutAction,
        on text: String
    ) async throws -> AIResponse {
        let bounded = try AISafetyPolicy.validatedMessages([AIMessage(role: .user, content: text)])
        return try await generateReply(
            to: bounded.messages,
            instruction: AIShortcutPromptText.systemPrompt(for: action)
        )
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

    private func executeStreamTurn(
        _ request: AIAgentTurnRequest,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) async throws {
        let url = baseURL.appendingPathComponent("messages")
        var httpRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        httpRequest.httpMethod = "POST"
        httpRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        httpRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        httpRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        httpRequest.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")

        var systemTexts = [AISafetyPolicy.untrustedMailSystemInstruction]
        var serializedMessages: [[String: Any]] = []

        for msg in request.messages {
            switch msg {
            case .system(let text):
                if !text.isEmpty { systemTexts.append(text) }
            case .user(let text):
                serializedMessages.append(["role": "user", "content": text])
            case .assistant(let text, let toolCalls):
                var blocks: [[String: Any]] = []
                if !text.isEmpty {
                    blocks.append(["type": "text", "text": text])
                }
                for call in toolCalls {
                    blocks.append([
                        "type": "tool_use",
                        "id": call.id,
                        "name": call.name,
                        "input": call.decodedArguments()
                    ])
                }
                serializedMessages.append(["role": "assistant", "content": blocks])
            case .toolResult(let result):
                var block: [String: Any] = [
                    "type": "tool_result",
                    "tool_use_id": result.toolCallID,
                    "content": result.content
                ]
                if result.isError {
                    block["is_error"] = true
                }
                serializedMessages.append(["role": "user", "content": [block]])
            }
        }

        let systemBlocks: [[String: Any]] = [
            [
                "type": "text",
                "text": systemTexts.joined(separator: "\n\n"),
                "cache_control": ["type": "ephemeral"]
            ]
        ]

        var payload: [String: Any] = [
            "model": modelID,
            "max_tokens": request.maxOutputTokens,
            "system": systemBlocks,
            "messages": serializedMessages,
            "stream": true
        ]
        if let temperature = request.temperature {
            payload["temperature"] = temperature
        }
        if !request.tools.isEmpty {
            var tools: [[String: Any]] = request.tools.map { tool in
                [
                    "name": tool.name,
                    "description": tool.description,
                    "input_schema": tool.parametersObject()
                ]
            }
            if !tools.isEmpty {
                tools[tools.count - 1]["cache_control"] = ["type": "ephemeral"]
            }
            payload["tools"] = tools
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
                        message: "Authorization failed. Check your Anthropic API key."
                    )
                }
                if AIBackendError.isAboutModel(modelID, status: status, detail: preview) {
                    throw AIBackendError.modelNotFound(modelID)
                }
                throw AIBackendError.serverError(statusCode: status, message: preview)
            }

            var activeToolBlocks: [Int: (id: String, name: String, json: String)] = [:]
            var completedToolCalls: [AIToolCall] = []
            var inputTokens = 0
            var cachedTokens = 0
            var outputTokens = 0
            var sawMessageStop = false
            var stopReason: String?

            try await AIShortcutPromptText.readSSEFrames(from: bytes) { frame in
                guard let data = frame.data.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let eventType = json["type"] as? String
                else { return }

                switch eventType {
                case "error":
                    let errorObj = json["error"] as? [String: Any]
                    let msg = (errorObj?["message"] as? String) ?? "Anthropic stream error."
                    throw AIBackendError.serverError(statusCode: 200, message: redacted(msg))
                case "message_start":
                    if let message = json["message"] as? [String: Any],
                       let usageObj = message["usage"] as? [String: Any] {
                        inputTokens = usageObj["input_tokens"] as? Int ?? inputTokens
                        cachedTokens = usageObj["cache_read_input_tokens"] as? Int ?? cachedTokens
                    }
                case "content_block_start":
                    let index = json["index"] as? Int ?? 0
                    if let block = json["content_block"] as? [String: Any],
                       block["type"] as? String == "tool_use",
                       let id = block["id"] as? String,
                       let name = block["name"] as? String {
                        activeToolBlocks[index] = (id: id, name: name, json: "")
                    }
                case "content_block_delta":
                    let index = json["index"] as? Int ?? 0
                    guard let delta = json["delta"] as? [String: Any],
                          let deltaType = delta["type"] as? String
                    else { return }
                    if deltaType == "text_delta", let text = delta["text"] as? String, !text.isEmpty {
                        continuation.yield(.textDelta(text))
                    } else if deltaType == "thinking_delta", let thinking = delta["thinking"] as? String, !thinking.isEmpty {
                        continuation.yield(.thinkingDelta(thinking))
                    } else if deltaType == "input_json_delta", let partial = delta["partial_json"] as? String {
                        if var block = activeToolBlocks[index] {
                            block.json += partial
                            activeToolBlocks[index] = block
                        }
                    }
                case "content_block_stop":
                    let index = json["index"] as? Int ?? 0
                    if let finished = activeToolBlocks.removeValue(forKey: index) {
                        let args = finished.json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? "{}"
                            : finished.json
                        guard AIShortcutPromptText.isValidJSONObjectString(args) else {
                            throw AIBackendError.networkError("Anthropic stream emitted truncated tool call arguments.")
                        }
                        completedToolCalls.append(AIToolCall(
                            id: finished.id,
                            name: finished.name,
                            argumentsJSON: args
                        ))
                    }
                case "message_delta":
                    if let delta = json["delta"] as? [String: Any],
                       let reason = delta["stop_reason"] as? String,
                       !reason.isEmpty {
                        stopReason = reason
                    }
                    if let usageObj = json["usage"] as? [String: Any] {
                        outputTokens = usageObj["output_tokens"] as? Int ?? outputTokens
                    }
                case "message_stop":
                    sawMessageStop = true
                default:
                    break
                }
            }

            guard sawMessageStop, activeToolBlocks.isEmpty else {
                throw AIBackendError.networkError("Anthropic stream ended unexpectedly before message_stop.")
            }
            if let stopReason {
                if stopReason == "refusal" {
                    throw AIBackendError.contentFiltered
                }
                guard ["end_turn", "tool_use", "stop_sequence"].contains(stopReason) else {
                    throw AIBackendError.networkError("Anthropic stream ended with unsuccessful stop_reason: \(stopReason).")
                }
            }
            for call in completedToolCalls {
                continuation.yield(.toolCallRequested(call))
            }
            let usage = (inputTokens > 0 || outputTokens > 0 || cachedTokens > 0)
                ? AITokenUsage(inputTokens: inputTokens, outputTokens: outputTokens, cachedInputTokens: cachedTokens)
                : nil
            continuation.yield(.completed(usage: usage))
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as AIBackendError {
            throw error
        } catch {
            throw AIBackendError.networkError(redacted(error.localizedDescription))
        }
    }

    private func redacted(_ message: String) -> String {
        guard !apiKey.isEmpty else { return message }
        return message.replacingOccurrences(of: apiKey, with: "[REDACTED]")
    }
}
