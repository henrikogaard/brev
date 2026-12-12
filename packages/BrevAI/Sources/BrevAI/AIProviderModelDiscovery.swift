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

/// A model descriptor returned by a user-initiated `/models` discovery call.
public struct AIProviderDiscoveredModel: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let displayName: String

    /// Creates a discovered model descriptor.
    public init(id: String, displayName: String? = nil) {
        self.id = id
        let trimmedName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.displayName = trimmedName.isEmpty ? id : trimmedName
    }
}

/// Errors produced by on-demand provider model discovery.
public enum AIProviderModelDiscoveryError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedProvider
    case invalidEndpoint
    case insecureRemoteEndpoint
    case missingAPIKey
    case httpStatus(Int)
    case malformedResponse

    public var errorDescription: String? {
        switch self {
        case .unsupportedProvider:
            return String(localized: "Model discovery is not applicable for on-device providers.", bundle: .module)
        case .invalidEndpoint:
            return String(localized: "Enter a valid http or https endpoint URL before loading models.", bundle: .module)
        case .insecureRemoteEndpoint:
            return String(
                localized: "Remote model discovery requires an HTTPS endpoint. Plaintext HTTP is only allowed for localhost.",
                bundle: .module
            )
        case .missingAPIKey:
            return String(localized: "Enter or save an API key first to load models from this provider.", bundle: .module)
        case .httpStatus(let code):
            return String(localized: "The provider rejected the model list request (HTTP \(code)).", bundle: .module)
        case .malformedResponse:
            return String(localized: "The provider returned an unexpected model list format.", bundle: .module)
        }
    }
}

/// Strictly user-initiated `/models` loader for configured AI providers.
///
/// Never runs automatically on launch or when Settings opens — callers invoke
/// `fetchModels(...)` only in response to an explicit user button press.
public enum AIProviderModelDiscovery {
    /// Fetches available models for `kind` at `baseURL` on explicit user demand.
    public static func fetchModels(
        kind: AIProviderKind,
        baseURL: URL,
        apiKey: String?,
        urlSession: URLSession = makeNoRedirectSession()
    ) async throws -> [AIProviderDiscoveredModel] {
        guard kind.supportsModelDiscovery else {
            throw AIProviderModelDiscoveryError.unsupportedProvider
        }
        guard let scheme = baseURL.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = baseURL.host?.lowercased()
        else {
            throw AIProviderModelDiscoveryError.invalidEndpoint
        }
        if scheme == "http", !isLoopbackHost(host) {
            throw AIProviderModelDiscoveryError.insecureRemoteEndpoint
        }

        let trimmedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBearer: String?
        if kind == .chatGPTOAuth, let raw = trimmedKey,
           let bundle = ChatGPTOAuthTokenBundle.decodeStoredSecret(raw) {
            resolvedBearer = bundle.accessToken
        } else {
            resolvedBearer = trimmedKey?.isEmpty == false ? trimmedKey : nil
        }

        if !kind.isLocalServer, resolvedBearer == nil {
            throw AIProviderModelDiscoveryError.missingAPIKey
        }

        let endpointURL = modelsEndpoint(baseURL: baseURL, kind: kind)
        var request = URLRequest(url: endpointURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        switch kind {
        case .anthropic:
            if let key = resolvedBearer {
                request.setValue(key, forHTTPHeaderField: "x-api-key")
            }
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .gemini:
            // Never place API keys in URL query strings — send exclusively via header.
            if let key = resolvedBearer {
                request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            }
        case .openAIResponses, .openAICompatible, .openRouter, .openCode, .mistral,
             .chatGPTOAuth, .ollamaLocal, .lmStudio, .openCodeLocalServer, .customOpenAICompatible:
            if let key = resolvedBearer {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
        case .appleIntelligence, .onDeviceDownloadedModel:
            throw AIProviderModelDiscoveryError.unsupportedProvider
        }

        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIProviderModelDiscoveryError.malformedResponse
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            throw AIProviderModelDiscoveryError.httpStatus(http.statusCode)
        }

        return try parseModels(data: data, kind: kind)
    }

    /// Builds the `/models` endpoint URL from the provider base URL.
    public static func modelsEndpoint(baseURL: URL, kind: AIProviderKind) -> URL {
        _ = kind
        var url = baseURL
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.hasSuffix("models") {
            return url
        }
        url.appendPathComponent("models")
        return url
    }

    /// Parses OpenAI-compatible, Anthropic, or Gemini `/models` JSON payloads.
    public static func parseModels(data: Data, kind: AIProviderKind) throws -> [AIProviderDiscoveredModel] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIProviderModelDiscoveryError.malformedResponse
        }

        var models: [AIProviderDiscoveredModel] = []
        if kind == .gemini, let rawModels = json["models"] as? [[String: Any]] {
            for item in rawModels {
                guard let fullName = item["name"] as? String else { continue }
                // Gemini returns "models/gemini-2.5-flash"; strip leading "models/" prefix.
                let stripped = fullName.hasPrefix("models/")
                    ? String(fullName.dropFirst("models/".count))
                    : fullName
                let cleanID = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanID.isEmpty else { continue }
                let supported = item["supportedGenerationMethods"] as? [String]
                if let supported, !supported.contains("generateContent") {
                    continue
                }
                let displayName = (item["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                models.append(AIProviderDiscoveredModel(
                    id: cleanID,
                    displayName: (displayName?.isEmpty == false) ? displayName : nil
                ))
            }
        } else if let rawData = json["data"] as? [[String: Any]] {
            for item in rawData {
                guard let rawID = item["id"] as? String else { continue }
                let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty else { continue }
                let rawDisplay = (item["display_name"] as? String) ?? (item["name"] as? String)
                let displayName = rawDisplay?.trimmingCharacters(in: .whitespacesAndNewlines)
                models.append(AIProviderDiscoveredModel(
                    id: id,
                    displayName: (displayName?.isEmpty == false) ? displayName : nil
                ))
            }
        } else if let rawModels = json["models"] as? [[String: Any]] {
            // Native Ollama `/api/tags` shape fallback when users point at Ollama root.
            for item in rawModels {
                guard let rawID = (item["id"] as? String) ?? (item["name"] as? String) else { continue }
                let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty else { continue }
                let displayName = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                models.append(AIProviderDiscoveredModel(
                    id: id,
                    displayName: (displayName?.isEmpty == false) ? displayName : nil
                ))
            }
        } else {
            throw AIProviderModelDiscoveryError.malformedResponse
        }

        var seen: Set<String> = []
        let unique = models.filter { seen.insert($0.id).inserted }
        return unique.sorted { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }
    }

    private static func isLoopbackHost(_ host: String) -> Bool {
        host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    /// Shared ephemeral URLSession for AI inference and discovery that blocks cross-origin and
    /// insecure remote HTTP redirects so credentials and mail content never leave the configured origin.
    public static let sharedInferenceSession: URLSession = makeNoRedirectSession()

    /// Creates an ephemeral URLSession that blocks cross-origin and insecure HTTP redirects
    /// so API keys, OAuth tokens, and mail content are never forwarded off-origin.
    public static func makeNoRedirectSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config, delegate: CrossOriginRedirectBlocker(), delegateQueue: nil)
    }

    /// Returns `true` only when redirecting from `originalURL` to `nextURL` stays on the exact
    /// same scheme, host, and effective port AND satisfies `AIProviderConfiguration.isAllowedEndpointURL`.
    public static func shouldAllowRedirect(from originalURL: URL?, to nextURL: URL?) -> Bool {
        guard let originalURL,
              let nextURL,
              AIProviderConfiguration.isAllowedEndpointURL(nextURL),
              let originalScheme = originalURL.scheme?.lowercased(),
              let nextScheme = nextURL.scheme?.lowercased(),
              let originalHost = originalURL.host?.lowercased(),
              let nextHost = nextURL.host?.lowercased(),
              originalScheme == nextScheme,
              originalHost == nextHost
        else {
            return false
        }
        let originalPort = originalURL.port ?? (originalScheme == "https" ? 443 : 80)
        let nextPort = nextURL.port ?? (nextScheme == "https" ? 443 : 80)
        return originalPort == nextPort
    }
}

private final class CrossOriginRedirectBlocker: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard AIProviderModelDiscovery.shouldAllowRedirect(
            from: task.originalRequest?.url,
            to: request.url
        ) else {
            // Fail closed on cross-origin or insecure HTTP redirect to prevent leaking auth headers or mail content.
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
