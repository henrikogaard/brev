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

import BrevAI
@testable import BrevSettings
import Foundation
import Testing

@Suite("Provider presets, 3-category setup, and optional MCP scopes (Slice 4)")
struct AIProviderPresetsAndMemorySettingsTests {
    @Test("all provider kinds map cleanly into the three goal-first setup categories with sensible defaults")
    func providerCategoriesAndDefaults() {
        let onDevice = AIProviderSetupCategory.onDevice.providerKinds
        #expect(onDevice == [.appleIntelligence, .onDeviceDownloadedModel])

        let subscriptions = AIProviderSetupCategory.subscriptionsAndSignIn.providerKinds
        #expect(subscriptions.contains(.openRouter))
        #expect(subscriptions.contains(.openCode))
        #expect(subscriptions.contains(.chatGPTOAuth))

        let apiAndLocal = AIProviderSetupCategory.apiKeysAndLocalServers.providerKinds
        #expect(apiAndLocal.contains(.anthropic))
        #expect(apiAndLocal.contains(.openAIResponses))
        #expect(apiAndLocal.contains(.mistral))
        #expect(apiAndLocal.contains(.gemini))
        #expect(apiAndLocal.contains(.ollamaLocal))
        #expect(apiAndLocal.contains(.lmStudio))
        #expect(apiAndLocal.contains(.openCodeLocalServer))

        // Local servers require no API key by default.
        #expect(!AIProviderSettingsDraft.new(kind: .ollamaLocal).requiresAPIKey)
        #expect(!AIProviderSettingsDraft.new(kind: .lmStudio).requiresAPIKey)
        #expect(!AIProviderSettingsDraft.new(kind: .openCodeLocalServer).requiresAPIKey)

        // Hosted & OAuth presets require a Keychain secret and default to HTTPS.
        for hosted: AIProviderKind in [.openRouter, .openCode, .chatGPTOAuth, .anthropic, .openAIResponses, .mistral, .gemini] {
            let draft = AIProviderSettingsDraft.new(kind: hosted)
            #expect(draft.requiresAPIKey)
            #expect(draft.endpointURLString.hasPrefix("https://"))
            #expect(!draft.modelID.isEmpty)
        }
    }

    @Test("AgentAccessToolSpec.exposedTools(for:) hides optional Calendar/Tasks and Agent Memory tools until opted in")
    func exposedToolsReflectOptionalScopes() {
        let baseTools = AgentAccessToolSpec.exposedTools(for: .defaults).map(\.name)
        #expect(baseTools.contains("get_cache_coverage"))
        #expect(baseTools.contains("read_thread"))
        #expect(!baseTools.contains("list_calendar_events"))
        #expect(!baseTools.contains("read_user_memory"))

        var calendarEnabled = AgentAccessSettings.defaults
        calendarEnabled.allowCalendarAndTasksRead = true
        let calendarTools = AgentAccessToolSpec.exposedTools(for: calendarEnabled).map(\.name)
        #expect(calendarTools.contains("list_calendar_events"))
        #expect(calendarTools.contains("find_scheduling_conflicts"))
        #expect(calendarTools.contains("find_free_slots"))
        #expect(calendarTools.contains("list_tasks"))
        #expect(!calendarTools.contains("read_user_memory"))

        var bothEnabled = calendarEnabled
        bothEnabled.allowAgentMemoryRead = true
        let allTools = AgentAccessToolSpec.exposedTools(for: bothEnabled).map(\.name)
        #expect(allTools.contains("read_user_memory"))
    }

    @Test("R4-H4: OAuth callbacks reject credentials if draft identity, kind, or permitted origin changed mid-sign-in")
    func oauthCallbackValidatesInitiatingBindingAndPermittedOrigin() {
        // 1. Official OpenRouter draft produces a valid binding; tampered endpoint does not.
        var openRouterDraft = AIProviderSettingsDraft.new(kind: .openRouter)
        let openRouterBinding = openRouterDraft.oauthInitiationBinding(for: .openRouter)
        #expect(openRouterBinding != nil)
        #expect(openRouterDraft.oauthInitiationBinding(for: .chatGPTOAuth) == nil)

        var tamperedOpenRouter = openRouterDraft
        tamperedOpenRouter.endpointURLString = "https://evil.example/api/v1"
        #expect(tamperedOpenRouter.oauthInitiationBinding(for: .openRouter) == nil)

        // 2. If user edits endpoint, switches kind, or switches provider ID during OAuth, credential is discarded.
        var editedOriginDraft = openRouterDraft
        editedOriginDraft.endpointURLString = "https://evil.example/api/v1"
        let appliedEditedOrigin = editedOriginDraft.applyOAuthCredential("sk-or-secret", matching: openRouterBinding!)
        #expect(!appliedEditedOrigin)
        #expect(editedOriginDraft.pendingAPIKey.isEmpty)

        var switchedKindDraft = openRouterDraft
        switchedKindDraft.kind = .anthropic
        let appliedSwitchedKind = switchedKindDraft.applyOAuthCredential("sk-or-secret", matching: openRouterBinding!)
        #expect(!appliedSwitchedKind)
        #expect(switchedKindDraft.pendingAPIKey.isEmpty)

        var rebasedDifferentIDDraft = openRouterDraft
        rebasedDifferentIDDraft.id = AIProviderID("other-provider")
        let appliedDifferentID = rebasedDifferentIDDraft.applyOAuthCredential("sk-or-secret", matching: openRouterBinding!)
        #expect(!appliedDifferentID)
        #expect(rebasedDifferentIDDraft.pendingAPIKey.isEmpty)

        // 3. Matching draft accepts and binds the returned OAuth credential.
        let appliedMatchingOpenRouter = openRouterDraft.applyOAuthCredential("sk-or-secret", matching: openRouterBinding!)
        #expect(appliedMatchingOpenRouter)
        #expect(openRouterDraft.pendingAPIKey == "sk-or-secret")
        #expect(openRouterDraft.canUsePendingAPIKey)

        // 4. Same guarantees hold for ChatGPT OAuth against https://api.openai.com.
        var chatGPTDraft = AIProviderSettingsDraft.new(kind: .chatGPTOAuth)
        let chatGPTBinding = chatGPTDraft.oauthInitiationBinding(for: .chatGPTOAuth)
        #expect(chatGPTBinding != nil)
        var chatGPTMutated = chatGPTDraft
        chatGPTMutated.endpointURLString = "https://proxy.example/v1"
        let appliedChatGPTMutated = chatGPTMutated.applyOAuthCredential("bundle-json", matching: chatGPTBinding!)
        #expect(!appliedChatGPTMutated)
        #expect(chatGPTMutated.pendingAPIKey.isEmpty)
        let appliedChatGPTMatching = chatGPTDraft.applyOAuthCredential("bundle-json", matching: chatGPTBinding!)
        #expect(appliedChatGPTMatching)
        #expect(chatGPTDraft.canUsePendingAPIKey)
    }

    @Test("ModelDiscoveryBinding rejects stale model catalogs after preset switch, endpoint edit, or draft switch")
    func modelDiscoveryBindingRejectsStaleDraftMutations() throws {
        let openAIDraft = AIProviderSettingsDraft.new(kind: .openAIResponses)
        let binding = try #require(openAIDraft.modelDiscoveryBinding())
        #expect(openAIDraft.matchesModelDiscoveryBinding(binding))

        // Trailing slash normalizes identically to the initiating endpoint.
        var trailingSlashDraft = openAIDraft
        trailingSlashDraft.updateEndpointURLString("https://api.openai.com/v1/")
        #expect(trailingSlashDraft.matchesModelDiscoveryBinding(binding))

        // Switching preset invalidates the binding.
        var switchedPresetDraft = openAIDraft
        switchedPresetDraft.applyPreset(.anthropic)
        #expect(!switchedPresetDraft.matchesModelDiscoveryBinding(binding))

        // Editing endpoint host or path invalidates the binding.
        var editedPathDraft = openAIDraft
        editedPathDraft.updateEndpointURLString("https://api.openai.com/v2")
        #expect(!editedPathDraft.matchesModelDiscoveryBinding(binding))

        var editedHostDraft = openAIDraft
        editedHostDraft.updateEndpointURLString("https://proxy.example/v1")
        #expect(!editedHostDraft.matchesModelDiscoveryBinding(binding))

        // Query-only endpoint edits (e.g. ?tenant=A -> ?tenant=B) produce distinct bindings.
        var tenantADraft = openAIDraft
        tenantADraft.updateEndpointURLString("https://example.org/v1?tenant=A")
        let tenantABinding = try #require(tenantADraft.modelDiscoveryBinding())
        var tenantATrailingSlash = tenantADraft
        tenantATrailingSlash.updateEndpointURLString("https://example.org/v1/?tenant=A")
        #expect(tenantATrailingSlash.matchesModelDiscoveryBinding(tenantABinding))
        var tenantBDraft = tenantADraft
        tenantBDraft.updateEndpointURLString("https://example.org/v1?tenant=B")
        #expect(!tenantBDraft.matchesModelDiscoveryBinding(tenantABinding))
        var noQueryDraft = tenantADraft
        noQueryDraft.updateEndpointURLString("https://example.org/v1")
        #expect(!noQueryDraft.matchesModelDiscoveryBinding(tenantABinding))

        // Percent-encoded '?' in the path (/v1%3Ftenant=A) must NOT collide with a real query (/v1?tenant=A).
        var encodedPathDraft = tenantADraft
        encodedPathDraft.updateEndpointURLString("https://example.org/v1%3Ftenant=A")
        let encodedPathBinding = try #require(encodedPathDraft.modelDiscoveryBinding())
        #expect(encodedPathBinding != tenantABinding)
        #expect(!encodedPathDraft.matchesModelDiscoveryBinding(tenantABinding))
        #expect(!tenantADraft.matchesModelDiscoveryBinding(encodedPathBinding))

        // Significant path separators (/v1, //v1, /v1//, /v1/models/) produce distinct `/models` URLs and bindings.
        var v1Draft = openAIDraft
        v1Draft.updateEndpointURLString("https://example.org/v1")
        let v1Binding = try #require(v1Draft.modelDiscoveryBinding())
        var v1SingleTrailingDraft = openAIDraft
        v1SingleTrailingDraft.updateEndpointURLString("https://example.org/v1/")
        #expect(v1SingleTrailingDraft.matchesModelDiscoveryBinding(v1Binding))

        var leadingDoubleSlashDraft = openAIDraft
        leadingDoubleSlashDraft.updateEndpointURLString("https://example.org//v1")
        let leadingDoubleSlashBinding = try #require(leadingDoubleSlashDraft.modelDiscoveryBinding())
        #expect(leadingDoubleSlashBinding != v1Binding)

        var trailingDoubleSlashDraft = openAIDraft
        trailingDoubleSlashDraft.updateEndpointURLString("https://example.org/v1//")
        let trailingDoubleSlashBinding = try #require(trailingDoubleSlashDraft.modelDiscoveryBinding())
        #expect(trailingDoubleSlashBinding != v1Binding)
        #expect(trailingDoubleSlashBinding != leadingDoubleSlashBinding)

        var modelsTrailingSlashDraft = openAIDraft
        modelsTrailingSlashDraft.updateEndpointURLString("https://example.org/v1/models/")
        let modelsTrailingSlashBinding = try #require(modelsTrailingSlashDraft.modelDiscoveryBinding())
        #expect(modelsTrailingSlashBinding != v1Binding)

        // Switching to a different provider ID invalidates the binding.
        var otherDraft = AIProviderSettingsDraft.new(kind: .openAIResponses)
        otherDraft.id = AIProviderID("different-provider")
        #expect(!otherDraft.matchesModelDiscoveryBinding(binding))

        // Plaintext remote HTTP endpoints cannot initiate model discovery.
        var plaintextDraft = openAIDraft
        plaintextDraft.updateEndpointURLString("http://api.example.com/v1")
        #expect(plaintextDraft.modelDiscoveryBinding() == nil)
    }
}
