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

@Suite("Provider presets, model discovery, and OAuth PKCE flows", .serialized)
struct AIProviderPresetsAndOAuthTests {
    private actor InMemorySecretStore: AIProviderSecretStore {
        var keys: [AIProviderID: String] = [:]

        func apiKey(for providerID: AIProviderID) async throws -> String? {
            keys[providerID]
        }

        func setAPIKey(_ apiKey: String, for providerID: AIProviderID) async throws {
            keys[providerID] = apiKey
        }

        func deleteAPIKey(for providerID: AIProviderID) async throws {
            keys.removeValue(forKey: providerID)
        }
    }

    private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

        override static func canInit(with request: URLRequest) -> Bool {
            true
        }

        override static func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            guard let handler = Self.handler else {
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

    private func makeStubSession(
        handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)
    ) -> URLSession {
        StubURLProtocol.handler = handler
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    @Test("resolver maps native Anthropic, OpenAI Responses, Gemini, ChatGPT OAuth, and local servers to matching adapters")
    func resolverRoutesNativeProviderKinds() async throws {
        let suite = "AIProviderResolverPresets-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let anthropicID = AIProviderID("p-anthropic")
        let responsesID = AIProviderID("p-responses")
        let geminiID = AIProviderID("p-gemini")
        let openCodeID = AIProviderID("p-opencode")
        let chatGPTID = AIProviderID("p-chatgpt")
        let lmStudioID = AIProviderID("p-lmstudio")

        let configs: [AIProviderConfiguration] = try [
            #require(AIProviderConfiguration(
                id: anthropicID,
                kind: .anthropic,
                displayName: "Anthropic",
                endpointURL: URL(string: AIProviderKind.anthropic.defaultEndpointURLString),
                modelID: AIProviderKind.anthropic.defaultModelID,
                isEnabled: true,
                isDefault: false,
                assignedAccountID: nil
            )),
            #require(AIProviderConfiguration(
                id: responsesID,
                kind: .openAIResponses,
                displayName: "OpenAI (Responses)",
                endpointURL: URL(string: AIProviderKind.openAIResponses.defaultEndpointURLString),
                modelID: AIProviderKind.openAIResponses.defaultModelID,
                isEnabled: true,
                isDefault: false,
                assignedAccountID: nil
            )),
            #require(AIProviderConfiguration(
                id: geminiID,
                kind: .gemini,
                displayName: "Google Gemini",
                endpointURL: URL(string: AIProviderKind.gemini.defaultEndpointURLString),
                modelID: AIProviderKind.gemini.defaultModelID,
                isEnabled: true,
                isDefault: false,
                assignedAccountID: nil
            )),
            #require(AIProviderConfiguration(
                id: openCodeID,
                kind: .openCode,
                displayName: "OpenCode",
                endpointURL: URL(string: AIProviderKind.openCode.defaultEndpointURLString),
                modelID: AIProviderKind.openCode.defaultModelID,
                isEnabled: true,
                isDefault: true,
                assignedAccountID: nil
            )),
            #require(AIProviderConfiguration(
                id: chatGPTID,
                kind: .chatGPTOAuth,
                displayName: "ChatGPT",
                endpointURL: URL(string: AIProviderKind.chatGPTOAuth.defaultEndpointURLString),
                modelID: AIProviderKind.chatGPTOAuth.defaultModelID,
                isEnabled: true,
                isDefault: false,
                assignedAccountID: nil
            )),
            #require(AIProviderConfiguration(
                id: lmStudioID,
                kind: .lmStudio,
                displayName: "LM Studio",
                endpointURL: URL(string: AIProviderKind.lmStudio.defaultEndpointURLString),
                modelID: "llama-3.2",
                isEnabled: true,
                isDefault: false,
                assignedAccountID: nil
            )),
        ]

        try AIProviderConfigurationStore(defaults: defaults).save(configs)
        let secrets = InMemorySecretStore()
        try await secrets.setAPIKey("sk-ant-test", for: anthropicID)
        try await secrets.setAPIKey("sk-openai-test", for: responsesID)
        try await secrets.setAPIKey("AIza-test", for: geminiID)
        try await secrets.setAPIKey("oc-zen-test", for: openCodeID)
        let encodedOAuth = try ChatGPTOAuthTokenBundle(
            accessToken: "oa-access-token",
            refreshToken: "oa-refresh-token",
            expiresAt: Date().addingTimeInterval(3600)
        ).encodeStoredSecret()
        try await secrets.setAPIKey(encodedOAuth, for: chatGPTID)

        let resolver = AIProviderBackendResolver(defaults: defaults, secretStore: secrets)
        let enabled = await resolver.availableEnabledProviders()
        #expect(enabled.count == 6)

        let anthropicBackend = try #require(await resolver.backend(for: anthropicID))
        #expect(anthropicBackend is AnthropicMessagesBackend)
        #expect(anthropicBackend.capabilities.contains(.promptCaching))
        #expect(!anthropicBackend.isOnDeviceZeroNetwork)

        let responsesBackend = try #require(await resolver.backend(for: responsesID))
        #expect(responsesBackend is OpenAIResponsesBackend)
        #expect(responsesBackend.capabilities.contains(.structuredOutput))

        let geminiBackend = try #require(await resolver.backend(for: geminiID))
        #expect(geminiBackend is GeminiGenerateContentBackend)

        let openCodeBackend = try #require(await resolver.backend(for: openCodeID))
        #expect(openCodeBackend is OpenAICompatibleBackend)
        #expect(AIProviderKind.openCode.defaultModelID == "big-pickle")

        let chatGPTBackend = try #require(await resolver.backend(for: chatGPTID))
        #expect(chatGPTBackend is OpenAIResponsesBackend)

        // LM Studio needs no API key.
        let lmStudioBackend = try #require(await resolver.backend(for: lmStudioID))
        #expect(lmStudioBackend is OpenAICompatibleBackend)
        #expect(!lmStudioBackend.isOnDeviceZeroNetwork)
    }

    @Test("model discovery enforces HTTPS for remote hosts, uses header-only auth for Gemini/Anthropic, and parses models")
    func modelDiscoveryHeadersAndParsing() async throws {
        // Plaintext remote HTTP is rejected.
        await #expect(throws: AIProviderModelDiscoveryError.insecureRemoteEndpoint) {
            _ = try await AIProviderModelDiscovery.fetchModels(
                kind: .openAICompatible,
                baseURL: URL(string: "http://api.example.com/v1")!,
                apiKey: "sk-test"
            )
        }

        // Gemini sends x-goog-api-key header, NEVER query param, and strips "models/" prefix.
        let geminiSession = makeStubSession { request in
            #expect(request.url?.query == nil)
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "gemini-secret")
            let body = """
            {
              "models": [
                {"name": "models/gemini-2.5-flash", "displayName": "Gemini 2.5 Flash", "supportedGenerationMethods": ["generateContent"]},
                {"name": "models/embedding-001", "displayName": "Embedding", "supportedGenerationMethods": ["embedContent"]}
              ]
            }
            """
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(body.utf8))
        }
        let geminiModels = try await AIProviderModelDiscovery.fetchModels(
            kind: .gemini,
            baseURL: URL(string: "https://generativelanguage.googleapis.com/v1beta")!,
            apiKey: "gemini-secret",
            urlSession: geminiSession
        )
        #expect(geminiModels == [AIProviderDiscoveredModel(id: "gemini-2.5-flash", displayName: "Gemini 2.5 Flash")])

        // Anthropic sends x-api-key + anthropic-version headers.
        let anthropicSession = makeStubSession { request in
            #expect(request.value(forHTTPHeaderField: "x-api-key") == "ant-secret")
            #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
            let body = """
            {"data":[{"id":"claude-sonnet-4-5","display_name":"Claude Sonnet 4.5"}]}
            """
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(body.utf8))
        }
        let anthropicModels = try await AIProviderModelDiscovery.fetchModels(
            kind: .anthropic,
            baseURL: URL(string: "https://api.anthropic.com/v1")!,
            apiKey: "ant-secret",
            urlSession: anthropicSession
        )
        #expect(anthropicModels == [AIProviderDiscoveredModel(id: "claude-sonnet-4-5", displayName: "Claude Sonnet 4.5")])
    }

    @Test("OpenRouter OAuth PKCE builds S256 URL, parses callback, and exchanges code for API key")
    func openRouterPKCEFlow() async throws {
        let pkce = AIOAuthPKCEPair.make(codeVerifier: "test-verifier-1234567890")
        #expect(!pkce.codeChallenge.isEmpty)
        #expect(!pkce.codeChallenge.contains("="))

        let authURL = OpenRouterOAuthFlow.authorizationURL(codeChallenge: pkce.codeChallenge)
        let components = try #require(URLComponents(url: authURL, resolvingAgainstBaseURL: false))
        #expect(components.host == "openrouter.ai")
        #expect(components.queryItems?.first(where: { $0.name == "code_challenge_method" })?.value == "S256")
        #expect(components.queryItems?.first(where: { $0.name == "callback_url" })?.value == "brev://oauth/openrouter")

        let parsedCode = try OpenRouterOAuthFlow.parseCallbackURL(
            URL(string: "brev://oauth/openrouter?code=or-code-42")!
        )
        #expect(parsedCode == "or-code-42")

        let session = makeStubSession { request in
            #expect(request.url == OpenRouterOAuthFlow.keyExchangeEndpoint)
            #expect(request.httpMethod == "POST")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(#"{"key":"sk-or-v1-minted-key"}"#.utf8))
        }
        let mintedKey = try await OpenRouterOAuthFlow.exchangeCodeForKey(
            code: parsedCode,
            codeVerifier: pkce.codeVerifier,
            urlSession: session
        )
        #expect(mintedKey == "sk-or-v1-minted-key")
    }

    @Test("ChatGPT OAuth PKCE fails closed without client ID, verifies CSRF state, and round-trips Keychain bundle")
    func chatGPTOAuthFlowAndTokenBundle() async throws {
        let unconfigured = ChatGPTOAuthConfiguration(clientID: "")
        #expect(!unconfigured.isConfigured)
        #expect(throws: ChatGPTOAuthFlowError.missingClientID) {
            _ = try ChatGPTOAuthFlow.authorizationURL(
                configuration: unconfigured,
                codeChallenge: "abc",
                state: "xyz"
            )
        }

        let configured = ChatGPTOAuthConfiguration(clientID: "oaiapp_test123")
        #expect(configured.isConfigured)
        let authURL = try ChatGPTOAuthFlow.authorizationURL(
            configuration: configured,
            codeChallenge: "challenge-1",
            state: "expected-state"
        )
        #expect(authURL.host == "auth.openai.com")

        #expect(throws: ChatGPTOAuthFlowError.stateMismatch) {
            _ = try ChatGPTOAuthFlow.parseCallbackURL(
                URL(string: "brev://oauth/openai?code=abc&state=wrong")!,
                expectedState: "expected-state"
            )
        }
        let code = try ChatGPTOAuthFlow.parseCallbackURL(
            URL(string: "brev://oauth/openai?code=auth-code-99&state=expected-state")!,
            expectedState: "expected-state"
        )
        #expect(code == "auth-code-99")

        let session = makeStubSession { request in
            #expect(request.url == ChatGPTOAuthConfiguration.tokenEndpoint)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (
                response,
                Data(#"{"access_token":"oa-tok-1","refresh_token":"oa-ref-1","expires_in":3600}"#.utf8)
            )
        }
        let bundle = try await ChatGPTOAuthFlow.exchangeCodeForTokens(
            code: code,
            codeVerifier: "verifier-99",
            configuration: configured,
            urlSession: session
        )
        #expect(bundle.accessToken == "oa-tok-1")
        #expect(bundle.refreshToken == "oa-ref-1")

        let encoded = try bundle.encodeStoredSecret()
        let decoded = try #require(ChatGPTOAuthTokenBundle.decodeStoredSecret(encoded))
        #expect(decoded.accessToken == bundle.accessToken)
        #expect(decoded.refreshToken == bundle.refreshToken)
    }

    @Test("ChatGPT OAuth backend refreshes expired token bundle, persists rotated tokens, and sends refreshed bearer header")
    func chatGPTOAuthBackendAutoRefreshesExpiredBundle() async throws {
        let suite = "AIProviderChatGPTRefresh-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let fixedNow = Date(timeIntervalSince1970: 1_765_530_000)
        let providerID = AIProviderID("p-chatgpt-refresh")
        let config = try #require(AIProviderConfiguration(
            id: providerID,
            kind: .chatGPTOAuth,
            displayName: "ChatGPT",
            endpointURL: URL(string: AIProviderKind.chatGPTOAuth.defaultEndpointURLString),
            modelID: AIProviderKind.chatGPTOAuth.defaultModelID,
            isEnabled: true,
            isDefault: true,
            assignedAccountID: nil
        ))
        try AIProviderConfigurationStore(defaults: defaults).save([config])

        let secrets = InMemorySecretStore()
        let expiredBundle = ChatGPTOAuthTokenBundle(
            accessToken: "expired-access-token",
            refreshToken: "refresh-tok-v1",
            expiresAt: fixedNow.addingTimeInterval(-30)
        )
        try await secrets.setAPIKey(expiredBundle.encodeStoredSecret(), for: providerID)

        var refreshCalls = 0
        var seenAuthHeaders: [String] = []
        let stubSession = makeStubSession { request in
            if request.url == ChatGPTOAuthConfiguration.tokenEndpoint {
                refreshCalls += 1
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!
                return (
                    response,
                    Data(#"{"access_token":"fresh-access-v2","refresh_token":"refresh-tok-v2","expires_in":3600}"#.utf8)
                )
            }
            seenAuthHeaders.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
            let sse = """
            event: response.output_text.delta
            data: {"type":"response.output_text.delta","delta":"Refreshed ok"}

            event: response.completed
            data: {"type":"response.completed","response":{"status":"completed"}}

            """
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            return (response, Data(sse.utf8))
        }

        let resolver = AIProviderBackendResolver(
            defaults: defaults,
            secretStore: secrets,
            chatGPTOAuthConfiguration: ChatGPTOAuthConfiguration(clientID: "oaiapp_test123"),
            oauthURLSession: stubSession,
            responsesURLSession: stubSession,
            now: { fixedNow }
        )

        let backend = try #require(await resolver.backend(for: providerID))
        let firstReply = try await backend.generateReply(
            to: [AIMessage(role: .user, content: "Hello")],
            instruction: nil
        )
        #expect(firstReply.text == "Refreshed ok")
        #expect(refreshCalls == 1)
        #expect(seenAuthHeaders == ["Bearer fresh-access-v2"])

        // Verify rotated tokens were persisted back into Keychain secret store.
        let persisted = try #require(await secrets.apiKey(for: providerID))
        let persistedBundle = try #require(ChatGPTOAuthTokenBundle.decodeStoredSecret(persisted))
        #expect(persistedBundle.accessToken == "fresh-access-v2")
        #expect(persistedBundle.refreshToken == "refresh-tok-v2")
        #expect(!persistedBundle.isExpired(now: fixedNow))

        // Second request uses the persisted fresh token without calling /oauth/token again.
        _ = try await backend.generateReply(
            to: [AIMessage(role: .user, content: "Again")],
            instruction: nil
        )
        #expect(refreshCalls == 1)
        #expect(seenAuthHeaders == ["Bearer fresh-access-v2", "Bearer fresh-access-v2"])
    }

    @Test("A ChatGPT sign-in that can't be renewed asks for a new one")
    func chatGPTOAuthBackendSurfacesRefreshFailure() async throws {
        let suite = "AIProviderChatGPTRefreshFail-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let fixedNow = Date(timeIntervalSince1970: 1_765_530_000)
        let providerID = AIProviderID("p-chatgpt-fail")
        let config = try #require(AIProviderConfiguration(
            id: providerID,
            kind: .chatGPTOAuth,
            displayName: "ChatGPT",
            endpointURL: URL(string: AIProviderKind.chatGPTOAuth.defaultEndpointURLString),
            modelID: AIProviderKind.chatGPTOAuth.defaultModelID,
            isEnabled: true,
            isDefault: true,
            assignedAccountID: nil
        ))
        try AIProviderConfigurationStore(defaults: defaults).save([config])

        let secrets = InMemorySecretStore()
        let expiredNoRefresh = ChatGPTOAuthTokenBundle(
            accessToken: "expired-tok",
            refreshToken: nil,
            expiresAt: fixedNow.addingTimeInterval(-10)
        )
        try await secrets.setAPIKey(expiredNoRefresh.encodeStoredSecret(), for: providerID)

        let resolver = AIProviderBackendResolver(
            defaults: defaults,
            secretStore: secrets,
            chatGPTOAuthConfiguration: ChatGPTOAuthConfiguration(clientID: "oaiapp_test123"),
            now: { fixedNow }
        )
        let backend = try #require(await resolver.backend(for: providerID))
        await #expect(throws: AIBackendError.signInExpired) {
            _ = try await backend.generateReply(to: [AIMessage(role: .user, content: "Hi")], instruction: nil)
        }
    }

    @Test("Without a connection the ChatGPT sign-in is not called expired")
    func chatGPTRefreshWithoutConnection() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_765_530_000)
        let providerID = AIProviderID("p-chatgpt-offline")
        let secrets = InMemorySecretStore()
        let expired = ChatGPTOAuthTokenBundle(
            accessToken: "expired-tok", refreshToken: "refresh-tok", expiresAt: fixedNow.addingTimeInterval(-30)
        )
        try await secrets.setAPIKey(expired.encodeStoredSecret(), for: providerID)
        func refresh(_ answer: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) async throws {
            _ = try await ChatGPTOAuthTokenCoordinator().validAccessToken(
                providerID: providerID,
                secretStore: secrets,
                configuration: ChatGPTOAuthConfiguration(clientID: "oaiapp_offline"),
                urlSession: makeStubSession(handler: answer),
                now: { fixedNow }
            )
        }
        do {
            try await refresh { _ in throw URLError(.notConnectedToInternet) }
            Issue.record("Expected a connection error")
        } catch {
            guard case AIBackendError.networkError = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
        }
        await #expect(throws: AIBackendError.serverError(statusCode: 503, message: "")) {
            try await refresh { request in
                (HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!, Data())
            }
        }
        await #expect(throws: AIBackendError.rateLimited) {
            try await refresh { request in
                (HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!, Data())
            }
        }
        await #expect(throws: AIBackendError.signInExpired) {
            try await refresh { request in
                (HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!, Data())
            }
        }
    }

    @Test("ChatGPTOAuthTokenCoordinator coalesces concurrent expired refreshes into one single-flight HTTP call")
    func chatGPTOAuthCoordinatorIsSingleFlightUnderConcurrency() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_765_530_000)
        let providerID = AIProviderID("p-chatgpt-sf")
        let secrets = InMemorySecretStore()
        let expired = ChatGPTOAuthTokenBundle(
            accessToken: "expired-tok",
            refreshToken: "single-use-refresh-tok",
            expiresAt: fixedNow.addingTimeInterval(-30)
        )
        try await secrets.setAPIKey(expired.encodeStoredSecret(), for: providerID)

        let lock = NSLock()
        var refreshRequests = 0
        let stubSession = makeStubSession { request in
            Thread.sleep(forTimeInterval: 0.05)
            lock.withLock { refreshRequests += 1 }
            let json = #"{"access_token":"fresh-sf-token","refresh_token":"rotated-sf-refresh","expires_in":3600}"#
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(json.utf8))
        }

        let coordinator = ChatGPTOAuthTokenCoordinator()
        let oauthConfig = ChatGPTOAuthConfiguration(clientID: "oaiapp_sf")
        let tokens = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0 ..< 5 {
                group.addTask {
                    try await coordinator.validAccessToken(
                        providerID: providerID,
                        secretStore: secrets,
                        configuration: oauthConfig,
                        urlSession: stubSession,
                        now: { fixedNow }
                    )
                }
            }
            var collected: [String] = []
            for try await token in group {
                collected.append(token)
            }
            return collected
        }

        #expect(tokens == Array(repeating: "fresh-sf-token", count: 5))
        #expect(lock.withLock { refreshRequests } == 1)
    }

    @Test("R4-M11: inference sessions enforce same-origin redirect blocking and direct remote-HTTP rejection")
    func inferenceEnforcesRedirectAndTransportPolicy() async throws {
        // Redirect policy allows same-origin HTTPS (including implicit/explicit :443) and same-origin loopback HTTP.
        #expect(AIProviderModelDiscovery.shouldAllowRedirect(
            from: URL(string: "https://api.openai.com/v1/responses"),
            to: URL(string: "https://api.openai.com:443/v2/responses")
        ))
        #expect(AIProviderModelDiscovery.shouldAllowRedirect(
            from: URL(string: "http://127.0.0.1:4096/v1/chat/completions"),
            to: URL(string: "http://127.0.0.1:4096/v2/chat/completions")
        ))
        // Blocks cross-origin redirects, HTTPS->HTTP downgrades, port switches, and remote HTTP targets.
        #expect(!AIProviderModelDiscovery.shouldAllowRedirect(
            from: URL(string: "https://api.openai.com/v1/responses"),
            to: URL(string: "https://evil.example/v1/responses")
        ))
        #expect(!AIProviderModelDiscovery.shouldAllowRedirect(
            from: URL(string: "https://api.openai.com/v1/responses"),
            to: URL(string: "http://api.openai.com/v1/responses")
        ))
        #expect(!AIProviderModelDiscovery.shouldAllowRedirect(
            from: URL(string: "https://api.openai.com/v1/responses"),
            to: URL(string: "https://api.openai.com:8443/v1/responses")
        ))
        #expect(!AIProviderModelDiscovery.shouldAllowRedirect(
            from: URL(string: "http://api.example.com/v1/chat"),
            to: URL(string: "http://api.example.com/v2/chat")
        ))

        // Shared inference session uses ephemeral config and installs the redirect-blocking delegate.
        let inferenceSession = AIProviderModelDiscovery.sharedInferenceSession
        #expect(inferenceSession.delegate != nil)
        #expect(inferenceSession.configuration.urlCache == nil)
        #expect(inferenceSession.configuration.httpCookieStorage == nil)

        // Direct adapter calls fail closed on remote plaintext HTTP before touching the network.
        let remoteHTTP = URL(string: "http://api.example.com/v1")!
        let anthropic = AnthropicMessagesBackend(baseURL: remoteHTTP, apiKey: "sk-ant-test")
        let gemini = GeminiGenerateContentBackend(baseURL: remoteHTTP, apiKey: "gem-test")
        let responses = OpenAIResponsesBackend(baseURL: remoteHTTP, apiKey: "sk-test")
        let compatible = OpenAICompatibleBackend(
            providerName: "Remote",
            baseURL: remoteHTTP,
            apiKey: "sk-test",
            modelID: "gpt-4.1"
        )
        let sampleMessages = [AIMessage(role: .user, content: "Hello")]
        for backend in [anthropic as any AIBackend, gemini, responses, compatible] {
            do {
                _ = try await backend.generateReply(to: sampleMessages, instruction: nil)
                Issue.record("Expected remote HTTP inference to fail closed for \(backend.identifier)")
            } catch {
                // Expected AIBackendError.unavailable
            }
        }
    }
}
