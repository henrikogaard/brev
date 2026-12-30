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

/// Protocol for AI writing assistance and local triage backends.
/// See `docs/design/ai-and-agents.md`.
///
/// Two-tier invocation policy:
/// - Cloud, BYOK, provider-hosted, and localhost HTTP backends
///   (`isOnDeviceZeroNetwork == false`) are always explicit user-invoked
///   (button click or prompt send) and never run automatically in the background.
/// - Zero-network on-device backends (`isOnDeviceZeroNetwork == true`, such as
///   Apple Intelligence via `FoundationModels`) may also run opted-in proactive
///   summaries and priority triage when `AIWriterSettings.proactiveOnDeviceTriageEnabled`
///   is enabled, because no mail leaves the device.
public protocol AIBackend: Sendable {
    /// Machine identifier for persistence.
    var identifier: String { get }

    /// Human-readable name shown in settings.
    var displayName: String { get }

    /// Full transparency label displayed per-action in the UI, e.g.
    /// "Sent to: Provider-hosted AI" or "On this Mac".
    var transparencyLabel: String { get }

    /// Optional provider-neutral message and context-byte cap for smaller
    /// on-device context windows (ADR-0094). `nil` uses each surface's
    /// standard cloud cap.
    var contextBudget: AIBackendContextBudget? { get }

    /// Whether this backend executes strictly on-device with zero network egress.
    ///
    /// Only zero-network on-device backends (such as Apple Intelligence via
    /// `FoundationModels` or future user-downloaded local weights) return `true`.
    /// Cloud, BYOK, provider-hosted, and localhost HTTP endpoints return `false`
    /// so proactive background triage fails closed to explicit manual clicks.
    var isOnDeviceZeroNetwork: Bool { get }

    /// Capability flags advertised by this backend so UI and agent runners branch
    /// on behavior rather than concrete backend types.
    var capabilities: AICapabilities { get }

    /// Generate a reply or draft from a conversation context with an
    /// optional instruction like "write a polite decline".
    func generateReply(
        to messages: [AIMessage],
        instruction: String?
    ) async throws -> AIResponse

    /// Apply a shortcut action to existing text (shorten, expand,
    /// translate, etc.).
    func shortcut(
        _ action: AIShortcutAction,
        on text: String
    ) async throws -> AIResponse

    /// Streams one multi-turn agentic turn with optional native tool calling.
    func streamTurn(
        _ request: AIAgentTurnRequest
    ) -> AsyncThrowingStream<AIStreamEvent, Error>
}

// MARK: - Default context budget & streaming fallback

public extension AIBackend {
    /// Cloud and external OpenAI-compatible backends keep each surface's default cap.
    var contextBudget: AIBackendContextBudget? {
        nil
    }

    /// Backends default to non-zero-network so proactive background triage fails closed.
    var isOnDeviceZeroNetwork: Bool {
        false
    }

    /// Backends default to single-shot completion with no native tool calling.
    var capabilities: AICapabilities {
        []
    }

    /// Synthesizes a single-shot stream from `generateReply(to:instruction:)` for legacy backends.
    func streamTurn(
        _ request: AIAgentTurnRequest
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let systemParts = request.messages.compactMap { msg -> String? in
                        if case .system(let text) = msg { return text }
                        return nil
                    }
                    let instruction = systemParts.isEmpty ? nil : systemParts.joined(separator: "\n\n")
                    let aiMessages: [AIMessage] = request.messages.compactMap { msg in
                        switch msg {
                        case .system:
                            return nil
                        case .user(let text):
                            return AIMessage(role: .user, content: text)
                        case .assistant(let text, _):
                            return text.isEmpty ? nil : AIMessage(role: .assistant, content: text)
                        case .toolResult(let result):
                            return AIMessage(role: .user, content: "Tool \(result.name) result:\n\(result.content)")
                        }
                    }
                    let response = try await self.generateReply(
                        to: aiMessages.isEmpty ? [AIMessage(role: .user, content: "")] : aiMessages,
                        instruction: instruction
                    )
                    if !response.text.isEmpty {
                        continuation.yield(.textDelta(response.text))
                    }
                    continuation.yield(.completed(usage: nil))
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
}

// MARK: - Supporting types

/// Provider-neutral message-count and serialized-byte limits for AI requests (ADR-0094).
public struct AIBackendContextBudget: Equatable, Sendable {
    /// Maximum number of source messages included in one request.
    public let maxSourceMessages: Int

    /// Maximum UTF-8 bytes of serialized context passed to the backend.
    public let maxTotalContextBytes: Int

    /// Standard cap used by cloud and external OpenAI-compatible backends.
    public static let standard = AIBackendContextBudget(
        maxSourceMessages: AISafetyPolicy.maxSourceMessages,
        maxTotalContextBytes: AISafetyPolicy.maxTotalContextBytes
    )

    /// Conservative cap for on-device ~4k-token language-model sessions.
    public static let onDevice = AIBackendContextBudget(
        maxSourceMessages: 6,
        maxTotalContextBytes: 8000
    )

    /// Creates a positive context budget clamped to at least one message and 256 bytes.
    public init(maxSourceMessages: Int, maxTotalContextBytes: Int) {
        self.maxSourceMessages = max(1, maxSourceMessages)
        self.maxTotalContextBytes = max(256, maxTotalContextBytes)
    }
}

/// Role in a conversation context passed to the AI backend.
public enum AIRole: String, Sendable, Hashable, Codable {
    case user
    case assistant
    case system
}

/// A single message in the conversation context.
public struct AIMessage: Sendable, Hashable {
    public let role: AIRole
    public let content: String

    public init(role: AIRole, content: String) {
        self.role = role
        self.content = content
    }
}

/// Shortcut actions available from the compose toolbar.
public enum AIShortcutAction: String, Sendable, Hashable, Codable, CaseIterable {
    case shorten
    case expand
    case formal
    case casual
    case friendly
    case improveWriting
    case fixSpelling
    case translate

    /// SF Symbol name for the menu item.
    public var symbolName: String {
        switch self {
        case .shorten: "arrow.down.right.and.arrow.up.left"
        case .expand: "arrow.up.left.and.arrow.down.right"
        case .formal: "building.columns"
        case .casual: "face.smiling"
        case .friendly: "hand.wave"
        case .improveWriting: "wand.and.stars"
        case .fixSpelling: "textformat.abc"
        case .translate: "globe"
        }
    }
}

/// Response from an AI backend.
public struct AIResponse: Sendable, Hashable {
    /// The generated or transformed text.
    public let text: String

    public init(text: String) {
        self.text = text
    }
}

// MARK: - Agentic Streaming & Tool Calling Types

/// Capability flags advertised by an `AIBackend` for capability-driven UI and runner dispatch.
public struct AICapabilities: OptionSet, Sendable, Hashable {
    public let rawValue: UInt64

    /// Creates a capability bitmask from a raw value.
    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    /// Backend streams incremental text deltas over SSE or native async sequences.
    public static let streaming = Self(rawValue: 1 << 0)
    /// Backend supports native structured function/tool calling.
    public static let toolCalling = Self(rawValue: 1 << 1)
    /// Backend supports schema-constrained structured output.
    public static let structuredOutput = Self(rawValue: 1 << 2)
    /// Backend drives an external local agent session (e.g. ACP over bridge).
    public static let externalAgentSession = Self(rawValue: 1 << 3)
    /// Backend supports server-side prompt caching (e.g. Anthropic ephemeral cache control).
    public static let promptCaching = Self(rawValue: 1 << 4)
}

/// JSON-schema definition of one tool exposed to a tool-calling `AIBackend`.
public struct AIToolDefinition: Equatable, Hashable, Sendable {
    public let name: String
    public let description: String
    /// Canonical JSON object string describing the tool's parameter schema.
    public let parametersJSONSchema: String

    /// Creates a tool definition with its JSON schema string.
    public init(name: String, description: String, parametersJSONSchema: String) {
        self.name = name
        self.description = description
        self.parametersJSONSchema = parametersJSONSchema
    }

    /// Parses `parametersJSONSchema` into a JSON object dictionary for HTTP request payloads.
    func parametersObject() -> [String: Any] {
        guard let data = parametersJSONSchema.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return ["type": "object", "properties": [:]]
        }
        return object
    }
}

/// One tool invocation requested by an `AIBackend` during an agent turn.
public struct AIToolCall: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let argumentsJSON: String
    /// What the service sent along with the call and wants back unchanged with the answer. Only the service can read
    /// it, and Google's models refuse to go on without it. Empty when Brev has removed it.
    public let signature: String?

    /// Creates a tool call request.
    public init(id: String, name: String, argumentsJSON: String, signature: String? = nil) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
        self.signature = signature
    }

    /// The same call under another ID.
    public func renamed(to id: String) -> AIToolCall {
        AIToolCall(id: id, name: name, argumentsJSON: argumentsJSON, signature: signature)
    }

    /// The same call without anything the model wrote, for when what it was based on may no longer be sent.
    public func withoutContent() -> AIToolCall {
        AIToolCall(id: id, name: name, argumentsJSON: "{}", signature: signature.map { _ in "" })
    }

    /// Parses `argumentsJSON` into a dictionary, returning an empty dictionary on blank/non-object input.
    public func decodedArguments() -> [String: Any] {
        guard let data = argumentsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return [:]
        }
        return object
    }
}

/// Output returned by the local tool runtime for one `AIToolCall`.
public struct AIToolResult: Equatable, Hashable, Sendable {
    public let toolCallID: String
    public let name: String
    public let content: String
    public let isError: Bool

    /// Creates a tool execution result.
    public init(toolCallID: String, name: String, content: String, isError: Bool = false) {
        self.toolCallID = toolCallID
        self.name = name
        self.content = content
        self.isError = isError
    }
}

/// Token consumption reported by a provider at turn completion.
public struct AITokenUsage: Equatable, Hashable, Sendable {
    public let inputTokens: Int
    public let outputTokens: Int
    public let cachedInputTokens: Int

    /// Creates a token-usage summary.
    public init(inputTokens: Int, outputTokens: Int, cachedInputTokens: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedInputTokens = cachedInputTokens
    }
}

/// One message entry in a multi-turn agentic conversation.
public enum AIAgentMessage: Equatable, Hashable, Sendable {
    case system(String)
    case user(String)
    case assistant(text: String, toolCalls: [AIToolCall] = [])
    case toolResult(AIToolResult)
}

/// Restrictions on mail tools for one conversation, within its account.
/// These travel to the local tool broker independently of model-generated text.
public struct AIAgentMailScope: Hashable, Sendable {
    public let mailboxID: String?
    public let folderID: String?
    public let senderEmail: String?
    public let threadID: String?
    /// Validated cached members keyed by folder. Missing for an unresolved native thread.
    public let threadMembers: [String: Set<String>]?

    /// Combines the specified restrictions. An omitted field adds no restriction.
    public init(
        mailboxID: String? = nil, folderID: String? = nil, senderEmail: String? = nil, threadID: String? = nil,
        threadMembers: [String: Set<String>]? = nil
    ) {
        self.mailboxID = mailboxID
        self.folderID = folderID
        self.senderEmail = senderEmail
        self.threadID = threadID
        self.threadMembers = threadMembers
    }
}

/// Request payload passed to `AIBackend.streamTurn(_:)`.
public struct AIAgentTurnRequest: Equatable, Sendable {
    public let messages: [AIAgentMessage]
    public let tools: [AIToolDefinition]
    /// Room for the answer and for what the model thinks first. Newer models count both, so a limit that only fits the
    /// answer can end before the answer starts.
    public let maxOutputTokens: Int
    public let temperature: Double?
    /// Optional conversation partition key (account + scope + reset epoch) used by external ACP
    /// backends to isolate sessions across accounts, scopes, and history resets.
    public let sessionPartitionKey: String?
    /// Optional active mail account ID bound to this session partition.
    public let sessionAccountID: String?
    /// Additional restrictions enforced by Brev's mail tools for this conversation.
    public let mailScope: AIAgentMailScope?
    /// Whether the user has included attachments in this message. Only for apps that read mail through Brev's own
    /// tools. Others get the text of attachments from ``tools``.
    public let mayReadAttachments: Bool

    /// Creates a multi-turn streaming request.
    public init(
        messages: [AIAgentMessage],
        tools: [AIToolDefinition] = [],
        maxOutputTokens: Int = 16000,
        temperature: Double? = nil,
        sessionPartitionKey: String? = nil,
        sessionAccountID: String? = nil,
        mailScope: AIAgentMailScope? = nil,
        mayReadAttachments: Bool = false
    ) {
        self.messages = messages
        self.tools = tools
        self.maxOutputTokens = max(128, maxOutputTokens)
        self.temperature = temperature
        self.sessionPartitionKey = sessionPartitionKey
        self.sessionAccountID = sessionAccountID
        self.mailScope = mailScope
        self.mayReadAttachments = mayReadAttachments
    }
}

/// Incremental event emitted while streaming an agent turn.
public enum AIStreamEvent: Equatable, Sendable {
    case textDelta(String)
    case thinkingDelta(String)
    case toolCallRequested(AIToolCall)
    case toolCallProgress(id: String, summary: String)
    case completed(usage: AITokenUsage?)
}

/// Minimal zero-dependency Server-Sent Events (SSE) frame extractor for streaming AI responses.
struct AISSEEventParser {
    /// Represents one parsed SSE `data:` payload with its optional `event:` name.
    struct Frame: Equatable, Sendable {
        let event: String?
        let data: String
    }

    private var currentEvent: String?
    private var dataLines: [String] = []

    /// Feeds one line (without trailing `\r`/`\n`) and returns a completed frame on blank separator lines.
    mutating func feedLine(_ rawLine: String) -> Frame? {
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
        if line.isEmpty {
            return flush()
        }
        if line.hasPrefix(":") {
            return nil
        }
        if line.hasPrefix("event:") {
            currentEvent = String(line.dropFirst("event:".count)).trimmingCharacters(in: .whitespaces)
        } else if line.hasPrefix("data:") {
            var value = String(line.dropFirst("data:".count))
            if value.hasPrefix(" ") {
                value.removeFirst()
            }
            dataLines.append(value)
        }
        return nil
    }

    /// Flushes any pending accumulated `data:` lines at end-of-stream.
    mutating func flush() -> Frame? {
        guard !dataLines.isEmpty else {
            currentEvent = nil
            return nil
        }
        let frame = Frame(event: currentEvent, data: dataLines.joined(separator: "\n"))
        currentEvent = nil
        dataLines.removeAll(keepingCapacity: true)
        return frame
    }
}

/// Shared shortcut system prompt wording across zero-dependency HTTP AI backends.
enum AIShortcutPromptText {
    static func systemPrompt(for action: AIShortcutAction) -> String {
        switch action {
        case .shorten: "Shorten the following text. Return only the shortened text."
        case .expand: "Expand the following text with more detail. Return only the expanded text."
        case .formal: "Make the following text more formal and professional. Return only the rewritten text."
        case .casual: "Make the following text more casual and conversational. Return only the rewritten text."
        case .friendly: "Make the following text warmer and more friendly. Return only the rewritten text."
        case .improveWriting: "Improve the clarity and flow of the following text. Return only the improved text."
        case .fixSpelling: "Fix any spelling and grammar errors in the following text. Return only the corrected text."
        case .translate: "Translate the following text to English. If it is already in English, translate to French. Return only the translation."
        }
    }

    /// Reads all bytes from `URLSession.AsyncBytes` into a bounded error preview buffer.
    static func readErrorPreview(from bytes: URLSession.AsyncBytes, maxBytes: Int = 512) async -> String {
        var data = Data()
        data.reserveCapacity(min(maxBytes, 512))
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= maxBytes { break }
            }
        } catch {
            // Fall through with whatever preview bytes were collected.
        }
        return String(data: data, encoding: .utf8) ?? "<binary>"
    }

    /// Reads SSE lines from `URLSession.AsyncBytes`, preserving blank separator lines
    /// (unlike `AsyncBytes.lines` which omits empty lines on some Foundation builds).
    static func readSSEFrames(
        from bytes: URLSession.AsyncBytes,
        onFrame: (AISSEEventParser.Frame) throws -> Void
    ) async throws {
        var parser = AISSEEventParser()
        var lineBuffer: [UInt8] = []
        lineBuffer.reserveCapacity(1024)
        for try await byte in bytes {
            try Task.checkCancellation()
            if byte == 0x0A { // '\n'
                let line = String(decoding: lineBuffer, as: UTF8.self)
                lineBuffer.removeAll(keepingCapacity: true)
                if let frame = parser.feedLine(line) {
                    try onFrame(frame)
                }
            } else {
                lineBuffer.append(byte)
            }
        }
        try Task.checkCancellation()
        if !lineBuffer.isEmpty {
            let line = String(decoding: lineBuffer, as: UTF8.self)
            if let frame = parser.feedLine(line) {
                try onFrame(frame)
            }
        }
        if let trailing = parser.flush() {
            try onFrame(trailing)
        }
    }

    /// Validates that a streamed tool-call arguments string is a complete JSON object (`{...}`).
    static func isValidJSONObjectString(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return false }
        return (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
    }
}

/// Errors that AI backends can throw.
public enum AIBackendError: Error, LocalizedError, Sendable, Equatable {
    case notEnabled
    /// The service couldn't be reached. The text is the system's own reason, shown as it is.
    case networkError(String)
    case serverError(statusCode: Int, message: String)
    case rateLimited
    case contentFiltered
    case unavailable(String)
    case contextWindowExceeded
    /// The service doesn't have the model, usually because it has been shut down.
    case modelNotFound(String)
    /// The service turned down the key or the sign-in.
    case credentialRejected
    /// The saved ChatGPT sign-in is gone or can't be renewed.
    case signInExpired
    /// The answer stopped before it was finished, or can't be used. `detail` says how, in English. It is never shown.
    case answerCutOff(detail: String)

    /// Whether a refusal means that the service doesn't have `model`. Each service says so in its own words, and a wrong
    /// address also answers 404, so the number alone isn't enough.
    static func isAboutModel(_ model: String, status: Int, detail: String) -> Bool {
        let detail = detail.lowercased()
        return ["model_not_found", "invalid_model", "invalid model", "not a valid model"].contains(where: detail.contains)
            || status == 404 && (detail.contains("model") || detail.contains(model.lowercased()))
    }

    public var errorDescription: String? {
        switch self {
        case .notEnabled:
            String(localized: "AI is off. Turn it on in Settings → AI.", bundle: .module)
        case .networkError(""):
            String(localized: "Couldn't connect to the AI service.", bundle: .module)
        case .networkError(let msg):
            msg
        case .serverError(let code, ""):
            String(localized: "The AI service answered with an error (\(code)).", bundle: .module)
        case .serverError(200, let msg):
            String(localized: "The AI service reported a problem: \(msg)", bundle: .module)
        case .serverError(let code, let msg):
            String(localized: "The AI service answered with an error (\(code)): \(msg)", bundle: .module)
        case .rateLimited:
            String(localized: "The AI service asked Brev to wait. Try again in a moment.", bundle: .module)
        case .contentFiltered:
            String(localized: "The AI service declined to answer this.", bundle: .module)
        case .unavailable(let reason):
            reason
        case .contextWindowExceeded:
            String(
                localized: "This is too long for the AI on this device. Try with less text.",
                bundle: .module
            )
        case .modelNotFound(let model):
            String(
                localized: "The service doesn't have the model “\(model)”. Choose another one in Settings → AI.",
                bundle: .module
            )
        case .credentialRejected:
            String(localized: "The AI service didn't accept your key or sign-in. Check it in Settings → AI.", bundle: .module)
        case .signInExpired:
            String(localized: "The ChatGPT sign-in no longer works. Sign in again in Settings → AI.", bundle: .module)
        case .answerCutOff:
            String(localized: "The AI service stopped before the answer was finished. Try again.", bundle: .module)
        }
    }
}
