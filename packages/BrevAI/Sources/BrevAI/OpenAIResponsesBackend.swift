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

/// Native zero-dependency OpenAI Responses API (`/v1/responses`) backend with SSE streaming
/// and native function calling. Works with both OpenAI API keys and OAuth Bearer tokens.
public actor OpenAIResponsesBackend: AIBackend {
    public nonisolated let identifier: String
    public nonisolated let displayName: String
    public nonisolated let transparencyLabel: String
    public nonisolated let capabilities: AICapabilities = [.streaming, .toolCalling, .structuredOutput]

    private let baseURL: URL
    private let apiKey: String?
    private let modelID: String
    private let urlSession: URLSession

    /// Creates an OpenAI Responses API backend.
    public init(
        providerName: String = "OpenAI",
        transparencyLabel: String? = nil,
        baseURL: URL = URL(string: "https://api.openai.com/v1")!,
        apiKey: String?,
        modelID: String = "gpt-5",
        urlSession: URLSession = .shared
    ) {
        identifier = "openai-responses-\(baseURL.host ?? "api.openai.com")"
        displayName = providerName
        self.transparencyLabel = transparencyLabel ?? "Sent to: \(providerName)"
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
        let url = baseURL.appendingPathComponent("responses")
        var httpRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        httpRequest.httpMethod = "POST"
        httpRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        httpRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let apiKey, !apiKey.isEmpty {
            httpRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        var instructionsParts = [AISafetyPolicy.untrustedMailSystemInstruction]
        var inputItems: [[String: Any]] = []

        for msg in request.messages {
            switch msg {
            case .system(let text):
                if !text.isEmpty { instructionsParts.append(text) }
            case .user(let text):
                inputItems.append(["role": "user", "content": text])
            case .assistant(let text, let toolCalls):
                if !text.isEmpty {
                    inputItems.append(["role": "assistant", "content": text])
                }
                for call in toolCalls {
                    inputItems.append([
                        "type": "function_call",
                        "call_id": call.id,
                        "name": call.name,
                        "arguments": call.argumentsJSON
                    ])
                }
            case .toolResult(let result):
                inputItems.append([
                    "type": "function_call_output",
                    "call_id": result.toolCallID,
                    "output": result.content
                ])
            }
        }

        var payload: [String: Any] = [
            "model": modelID,
            "instructions": instructionsParts.joined(separator: "\n\n"),
            "input": inputItems,
            "max_output_tokens": request.maxOutputTokens,
            "stream": true
        ]
        if let temperature = request.temperature {
            payload["temperature"] = temperature
        }
        if !request.tools.isEmpty {
            payload["tools"] = request.tools.map { tool in
                [
                    "type": "function",
                    "name": tool.name,
                    "description": tool.description,
                    "parameters": tool.parametersObject()
                ]
            }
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
                        message: "Authorization failed. Check your OpenAI credentials."
                    )
                }
                throw AIBackendError.serverError(statusCode: status, message: preview)
            }

            var usage: AITokenUsage?
            var emittedCallIDs = Set<String>()

            try await AIShortcutPromptText.readSSEFrames(from: bytes) { frame in
                let raw = frame.data.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty, raw != "[DONE]",
                      let data = raw.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { return }

                let eventType = (json["type"] as? String) ?? frame.event ?? ""
                switch eventType {
                case "response.output_text.delta":
                    if let delta = json["delta"] as? String, !delta.isEmpty {
                        continuation.yield(.textDelta(delta))
                    }
                case "response.reasoning_summary_text.delta":
                    if let delta = json["delta"] as? String, !delta.isEmpty {
                        continuation.yield(.thinkingDelta(delta))
                    }
                case "response.output_item.done":
                    if let item = json["item"] as? [String: Any],
                       item["type"] as? String == "function_call",
                       let name = item["name"] as? String {
                        let callID = (item["call_id"] as? String) ?? (item["id"] as? String) ?? UUID().uuidString
                        guard emittedCallIDs.insert(callID).inserted else { return }
                        let arguments = (item["arguments"] as? String) ?? "{}"
                        continuation.yield(.toolCallRequested(AIToolCall(
                            id: callID,
                            name: name,
                            argumentsJSON: arguments.isEmpty ? "{}" : arguments
                        )))
                    }
                case "response.completed":
                    if let resp = json["response"] as? [String: Any],
                       let usageObj = resp["usage"] as? [String: Any] {
                        let input = usageObj["input_tokens"] as? Int ?? 0
                        let output = usageObj["output_tokens"] as? Int ?? 0
                        let cached = (usageObj["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
                        usage = AITokenUsage(inputTokens: input, outputTokens: output, cachedInputTokens: cached)
                    }
                default:
                    break
                }
            }

            continuation.yield(.completed(usage: usage))
        } catch let error as AIBackendError {
            throw error
        } catch {
            throw AIBackendError.networkError(redacted(error.localizedDescription))
        }
    }

    private func redacted(_ message: String) -> String {
        guard let key = apiKey, !key.isEmpty else { return message }
        return message
            .replacingOccurrences(of: key, with: "[REDACTED]")
            .replacingOccurrences(of: "Bearer \(key)", with: "Bearer [REDACTED]")
    }
}
