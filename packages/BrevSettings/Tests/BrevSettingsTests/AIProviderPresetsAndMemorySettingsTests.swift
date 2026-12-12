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
}
