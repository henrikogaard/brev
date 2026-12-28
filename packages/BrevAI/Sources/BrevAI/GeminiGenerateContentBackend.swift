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

/// Native zero-dependency Google Gemini API (`:streamGenerateContent?alt=sse`) backend.
/// Passes the API key strictly in the `x-goog-api-key` HTTP header (never in URL query parameters).
public actor GeminiGenerateContentBackend: AIBackend {
    public nonisolated let identifier: String
    public nonisolated let displayName: String
    public nonisolated let transparencyLabel: String
    public nonisolated let capabilities: AICapabilities = [.streaming, .toolCalling]

    private let baseURL: URL
    private let apiKey: String
    private let modelID: String
    private let urlSession: URLSession

    /// Creates a native Google Gemini generate-content backend.
    public init(
        providerName: String = "Google Gemini",
        transparencyLabel: String? = nil,
        baseURL: URL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!,
        apiKey: String,
        modelID: String = AIProviderKind.gemini.defaultModelID,
        profileID: String? = nil,
        urlSession: URLSession = AIProviderModelDiscovery.sharedInferenceSession
    ) {
        let profilePart = profileID.map { "#\($0)" } ?? ""
        identifier = "gemini-\(baseURL.absoluteString)#\(modelID)\(profilePart)"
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
        let escapedModel = modelID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? modelID
        let endpointPath = "models/\(escapedModel):streamGenerateContent"
        var components = URLComponents(
            url: baseURL.appendingPathComponent(endpointPath),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "alt", value: "sse")]
        guard let url = components?.url else {
            throw AIBackendError.networkError("Invalid Gemini endpoint URL.")
        }

        var httpRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        httpRequest.httpMethod = "POST"
        httpRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        httpRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        httpRequest.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        var systemTexts = [AISafetyPolicy.untrustedMailSystemInstruction]
        var contents: [[String: Any]] = []
        var answers: [[String: Any]] = []

        for msg in request.messages {
            switch msg {
            case .system(let text):
                if !text.isEmpty { systemTexts.append(text) }
            case .user(let text):
                contents.append(["role": "user", "parts": [["text": text]]])
            case .assistant(let text, let toolCalls):
                var parts: [[String: Any]] = []
                if !text.isEmpty {
                    parts.append(["text": text])
                }
                for call in toolCalls {
                    var function: [String: Any] = ["name": call.name, "args": call.decodedArguments()]
                    function["id"] = Self.googleID(call.id)
                    var part: [String: Any] = ["functionCall": function]
                    part["thoughtSignature"] = call.signature.map { $0.isEmpty ? Self.removedSignature : $0 }
                    parts.append(part)
                }
                contents.append(["role": "model", "parts": parts])
            case .toolResult(let result):
                var function: [String: Any] = [
                    "name": result.name,
                    "response": ["content": result.content, "is_error": result.isError]
                ]
                function["id"] = Self.googleID(result.toolCallID)
                answers.append(["functionResponse": function])
                // The answers to calls made together belong in one message.
                if answers.count > 1 { contents.removeLast() }
                contents.append(["role": "user", "parts": answers])
                continue
            }
            answers = []
        }

        var generationConfig: [String: Any] = ["maxOutputTokens": request.maxOutputTokens]
        if let temperature = request.temperature {
            generationConfig["temperature"] = temperature
        }

        var payload: [String: Any] = [
            "systemInstruction": ["parts": [["text": systemTexts.joined(separator: "\n\n")]]],
            "contents": contents,
            "generationConfig": generationConfig
        ]
        if !request.tools.isEmpty {
            payload["tools"] = [[
                "functionDeclarations": request.tools.map { tool in
                    [
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": tool.parametersObject()
                    ]
                }
            ]]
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
                        message: "Authorization failed. Check your Gemini API key."
                    )
                }
                if AIBackendError.isAboutModel(modelID, status: status, detail: preview) {
                    throw AIBackendError.modelNotFound(modelID)
                }
                throw AIBackendError.serverError(statusCode: status, message: preview)
            }

            var usage: AITokenUsage?
            var callCounter = 0
            let callPrefix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
            var terminalFinishReason: String?
            var bufferedToolCalls: [AIToolCall] = []

            try await AIShortcutPromptText.readSSEFrames(from: bytes) { frame in
                let raw = frame.data.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty,
                      let data = raw.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { return }

                if let errorObj = json["error"] as? [String: Any] {
                    let msg = (errorObj["message"] as? String) ?? "Gemini stream error."
                    throw AIBackendError.serverError(statusCode: 200, message: redacted(msg))
                }
                if let feedback = json["promptFeedback"] as? [String: Any],
                   let blockReason = feedback["blockReason"] as? String,
                   !blockReason.isEmpty {
                    throw AIBackendError.contentFiltered
                }

                if let meta = json["usageMetadata"] as? [String: Any] {
                    let input = meta["promptTokenCount"] as? Int ?? 0
                    let output = meta["candidatesTokenCount"] as? Int ?? 0
                    let cached = meta["cachedContentTokenCount"] as? Int ?? 0
                    usage = AITokenUsage(inputTokens: input, outputTokens: output, cachedInputTokens: cached)
                }

                guard let candidates = json["candidates"] as? [[String: Any]],
                      let firstCandidate = candidates.first
                else { return }

                if let finishReason = firstCandidate["finishReason"] as? String, !finishReason.isEmpty {
                    terminalFinishReason = finishReason
                    if ["SAFETY", "RECITATION", "PROHIBITED_CONTENT", "BLOCKLIST", "SPII"].contains(finishReason) {
                        throw AIBackendError.contentFiltered
                    }
                    if finishReason != "STOP" {
                        throw AIBackendError.networkError(
                            "Gemini stream ended with unsuccessful finishReason: \(finishReason)."
                        )
                    }
                }

                guard let content = firstCandidate["content"] as? [String: Any],
                      let parts = content["parts"] as? [[String: Any]]
                else { return }

                for part in parts {
                    if let text = part["text"] as? String, !text.isEmpty {
                        continuation.yield(.textDelta(text))
                    }
                    if let fn = part["functionCall"] as? [String: Any] {
                        guard let name = fn["name"] as? String,
                              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            throw AIBackendError.networkError("Gemini stream emitted a functionCall without a valid name.")
                        }
                        callCounter += 1
                        let argsJSON: String
                        if let rawArgs = fn["args"] {
                            guard !(rawArgs is NSNull),
                                  let argsDict = rawArgs as? [String: Any],
                                  JSONSerialization.isValidJSONObject(argsDict),
                                  let encoded = try? JSONSerialization.data(withJSONObject: argsDict, options: [.sortedKeys]),
                                  let str = String(data: encoded, encoding: .utf8)
                            else {
                                throw AIBackendError.networkError("Gemini stream emitted malformed functionCall arguments.")
                            }
                            argsJSON = str
                        } else {
                            argsJSON = "{}"
                        }
                        bufferedToolCalls.append(AIToolCall(
                            id: fn["id"] as? String ?? "\(Self.ownIDPrefix)\(callPrefix)_\(callCounter)",
                            name: name,
                            argumentsJSON: argsJSON,
                            signature: part["thoughtSignature"] as? String
                        ))
                    }
                }
            }

            guard terminalFinishReason == "STOP" else {
                throw AIBackendError.networkError("Gemini stream ended unexpectedly before a successful STOP finishReason.")
            }
            for call in bufferedToolCalls {
                continuation.yield(.toolCallRequested(call))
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

    /// Google's own value for a call whose signature is gone.
    private static let removedSignature = "skip_thought_signature_validator"
    /// How the IDs start that Brev gives to calls without one.
    private static let ownIDPrefix = "gemini_call_"

    /// The ID to send back. Google only knows those it made itself.
    private static func googleID(_ id: String) -> String? {
        id.hasPrefix(ownIDPrefix) ? nil : id
    }

    private func redacted(_ message: String) -> String {
        guard !apiKey.isEmpty else { return message }
        return message.replacingOccurrences(of: apiKey, with: "[REDACTED]")
    }
}
