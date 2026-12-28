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

@Suite("AI provider settings")
struct AIProviderSettingsTests {
    @Test("Settings reads the system model off the main thread and sees availability changes")
    @MainActor
    func modelProbe() async {
        let ready = await SettingsModelAvailability.read {
            Thread.isMainThread ? .unsupportedOS : .available
        }
        let disabled = await SettingsModelAvailability.read {
            Thread.isMainThread ? .unsupportedOS : .appleIntelligenceNotEnabled
        }
        #expect(ready == .available)
        #expect(disabled == .appleIntelligenceNotEnabled)
    }

    @Test("a draft says what is missing")
    func draftValidation() {
        var draft = AIProviderSettingsDraft.new(kind: .customOpenAICompatible)
        draft.displayName = "Private Gateway"
        draft.endpointURLString = "https://ai.example.test/v1"
        draft.modelID = "mail-model"

        #expect(draft.validationIssues.isEmpty)

        draft.displayName = " "
        draft.endpointURLString = "file:///tmp/model"
        draft.modelID = ""

        #expect(draft.validationIssues == [
            .displayNameRequired,
            .httpEndpointRequired,
            .modelIDRequired
        ])
    }

    @Test("saving provider writes metadata to defaults and keys to secret store only")
    func savingProviderWritesMetadataToDefaultsAndKeysToSecretStoreOnly() async throws {
        let defaults = try Self.makeDefaults()
        let store = SettingsPersistenceStore(defaults: defaults)
        let secrets = InMemoryProviderSecretStore()
        var draft = AIProviderSettingsDraft.new(kind: .customOpenAICompatible)
        draft.displayName = "Private Gateway"
        draft.endpointURLString = "https://ai.example.test/v1"
        draft.modelID = "mail-model"
        draft.pendingAPIKey = "sk-test-secret"

        let saved = try await AIProviderSettingsPersistence.save(
            draft,
            settingsStore: store,
            secretStore: secrets
        )

        #expect(saved.displayName == "Private Gateway")
        #expect(try store.aiProviderConfigurations() == [saved])
        #expect(await secrets.apiKeyValue(for: draft.id) == "sk-test-secret")
        #expect(defaults.dictionaryRepresentation().description.contains("sk-test-secret") == false)
    }

    @Test("saving an account assignment persists the provider route locally")
    func savingAccountAssignmentPersistsProviderRouteLocally() async throws {
        let defaults = try Self.makeDefaults()
        let store = SettingsPersistenceStore(defaults: defaults)
        let secrets = InMemoryProviderSecretStore()
        var draft = AIProviderSettingsDraft.new(kind: .customOpenAICompatible)
        draft.displayName = "Work AI"
        draft.endpointURLString = "https://ai.example.test/v1"
        draft.modelID = "mail-model"
        draft.assignedAccountID = "work-account"
        draft.pendingAPIKey = "sk-test-secret"

        let saved = try await AIProviderSettingsPersistence.save(
            draft,
            settingsStore: store,
            secretStore: secrets
        )

        #expect(
            try store.aiProviderAssignments().providerID(forAccountID: "work-account") == saved.id
        )
    }

    @Test("deleting provider removes metadata and deletes the Keychain secret")
    func deletingProviderRemovesMetadataAndDeletesKeychainSecret() async throws {
        let defaults = try Self.makeDefaults()
        let store = SettingsPersistenceStore(defaults: defaults)
        let secrets = InMemoryProviderSecretStore()
        var draft = AIProviderSettingsDraft.new(kind: .openAICompatible)
        draft.displayName = "OpenAI"
        draft.endpointURLString = "https://api.openai.com/v1"
        draft.modelID = "gpt-4.1-mini"
        draft.pendingAPIKey = "sk-test-secret"
        _ = try await AIProviderSettingsPersistence.save(
            draft,
            settingsStore: store,
            secretStore: secrets
        )

        try await AIProviderSettingsPersistence.delete(
            providerID: draft.id,
            settingsStore: store,
            secretStore: secrets
        )

        #expect(try store.aiProviderConfigurations().isEmpty)
        #expect(await secrets.apiKeyValue(for: draft.id) == nil)
    }

    @Test("deleting provider prunes account assignments")
    func deletingProviderPrunesAccountAssignments() async throws {
        let defaults = try Self.makeDefaults()
        let store = SettingsPersistenceStore(defaults: defaults)
        let secrets = InMemoryProviderSecretStore()
        var draft = AIProviderSettingsDraft.new(kind: .customOpenAICompatible)
        draft.displayName = "Private Gateway"
        draft.endpointURLString = "https://ai.example.test/v1"
        draft.modelID = "mail-model"
        _ = try await AIProviderSettingsPersistence.save(
            draft,
            settingsStore: store,
            secretStore: secrets
        )
        var assignments = AIProviderAccountAssignments()
        assignments.assign(providerID: draft.id, toAccountID: "account-1")
        let assignmentStore = AIProviderAccountAssignmentStore(defaults: defaults)
        try assignmentStore.save(assignments)

        try await AIProviderSettingsPersistence.delete(
            providerID: draft.id,
            settingsStore: store,
            secretStore: secrets
        )

        #expect(try assignmentStore.load().providerID(forAccountID: "account-1") == nil)
    }

    @Test("Ollama preset has local defaults and requires no API key")
    func ollamaPresetHasLocalDefaultsAndRequiresNoAPIKey() {
        let draft = AIProviderSettingsDraft.new(kind: .ollamaLocal)

        #expect(draft.displayName == "Ollama")
        #expect(draft.endpointURLString == "http://localhost:11434/v1")
        #expect(draft.requiresAPIKey == false)
    }

    @Test("saving Ollama preset stores no key and clears stale secrets")
    func savingOllamaPresetStoresNoKeyAndClearsStaleSecrets() async throws {
        let defaults = try Self.makeDefaults()
        let store = SettingsPersistenceStore(defaults: defaults)
        let secrets = InMemoryProviderSecretStore()
        var draft = AIProviderSettingsDraft.new(kind: .ollamaLocal)
        draft.modelID = "llama3.1"
        draft.isEnabled = true
        try await secrets.setAPIKey("stale-hosted-key", for: draft.id)

        let saved = try await AIProviderSettingsPersistence.save(
            draft,
            settingsStore: store,
            secretStore: secrets
        )

        #expect(saved.kind == .ollamaLocal)
        #expect(saved.endpointURL.absoluteString == "http://localhost:11434/v1")
        #expect(saved.requiresAPIKey == false)
        #expect(await secrets.apiKeyValue(for: draft.id) == nil)
    }

    @Test("Apple Intelligence draft requires no API key or URL, reports On this Mac, and preserves AI off-by-default")
    func appleIntelligenceDraftRequiresNoKeyAndPreservesDefaultOff() async throws {
        let defaults = try Self.makeDefaults()
        let store = SettingsPersistenceStore(defaults: defaults)
        let secrets = InMemoryProviderSecretStore()

        let draft = AIProviderSettingsDraft.new(kind: .appleIntelligence)
        #expect(draft.requiresAPIKey == false)
        #expect(draft.validationIssues.isEmpty)

        var enabledDraft = draft
        enabledDraft.isEnabled = true
        let saved = try await AIProviderSettingsPersistence.save(
            enabledDraft,
            settingsStore: store,
            secretStore: secrets
        )

        #expect(saved.kind == .appleIntelligence)
        #expect(saved.id == AppleIntelligenceAIBackend.providerID)
        #expect(saved.transparencyLabel == OnDeviceAIPlatformLabel.transparencyLabel)
        #expect(await secrets.apiKeyValue(for: saved.id) == nil)
        #expect(store.aiWriterSettings() == AIWriterSettings.defaults)
    }

    @Test("Downloaded local model draft requires no API key or URL, reports On this Mac, and preserves AI off-by-default")
    func downloadedLocalModelDraftRequiresNoKeyAndPreservesDefaultOff() async throws {
        let defaults = try Self.makeDefaults()
        let store = SettingsPersistenceStore(defaults: defaults)
        let secrets = InMemoryProviderSecretStore()

        let draft = AIProviderSettingsDraft.new(kind: .onDeviceDownloadedModel)
        #expect(draft.id == LocalDownloadedModelAIBackend.providerID)
        #expect(draft.requiresAPIKey == false)
        #expect(draft.validationIssues.isEmpty)
        #expect(draft.modelID == LocalModelCatalog.defaultModelID)

        var enabledDraft = draft
        enabledDraft.isEnabled = true
        let saved = try await AIProviderSettingsPersistence.save(
            enabledDraft,
            settingsStore: store,
            secretStore: secrets
        )

        #expect(saved.kind == .onDeviceDownloadedModel)
        #expect(saved.id == LocalDownloadedModelAIBackend.providerID)
        #expect(saved.transparencyLabel == OnDeviceAIPlatformLabel.transparencyLabel)
        #expect(await secrets.apiKeyValue(for: saved.id) == nil)
        #expect(store.aiWriterSettings() == AIWriterSettings.defaults)
    }

    #if os(macOS)
    @Test("Local model row action policy gates Download and Use model on platform support while keeping Delete enabled")
    func localModelRowActionPolicyGatesUnsupportedPlatforms() {
        let installedState = LocalModelDownloadState.installed(
            installedAt: Date(timeIntervalSince1970: 1_760_000_000),
            fileSizeBytes: 1024
        )

        let unsupportedNotDownloaded = LocalModelRowActionPolicy(
            state: .notDownloaded,
            isPlatformSupported: false,
            isActive: false
        )
        #expect(!unsupportedNotDownloaded.canDownload)
        #expect(!unsupportedNotDownloaded.canUseModel)
        #expect(!unsupportedNotDownloaded.canDelete)

        let unsupportedInstalled = LocalModelRowActionPolicy(
            state: installedState,
            isPlatformSupported: false,
            isActive: false
        )
        #expect(!unsupportedInstalled.canDownload)
        #expect(!unsupportedInstalled.canUseModel)
        #expect(unsupportedInstalled.canDelete)

        let supportedInstalled = LocalModelRowActionPolicy(
            state: installedState,
            isPlatformSupported: true,
            isActive: false
        )
        #expect(!supportedInstalled.canDownload)
        #expect(supportedInstalled.canUseModel)
        #expect(supportedInstalled.canDelete)
    }

    #endif

    @Test(
        "Another service or address invalidates saved credential reuse and requires fresh credentials"
    )
    func anotherServiceOrOriginRequiresFreshCredentials() async throws {
        let defaults = try Self.makeDefaults()
        let store = SettingsPersistenceStore(defaults: defaults)
        let secrets = InMemoryProviderSecretStore()

        var openRouter = AIProviderSettingsDraft.new(kind: .openRouter)
        openRouter.pendingAPIKey = "sk-or-secret"
        openRouter.isEnabled = true
        let saved = try await AIProviderSettingsPersistence.save(openRouter, settingsStore: store, secretStore: secrets)

        var loaded = await AIProviderSettingsPersistence.loadDraft(
            providerID: saved.id,
            settingsStore: store,
            secretStore: secrets
        )
        #expect(loaded.canUseSavedAPIKey == true)

        // Another service at the same address may not get the saved key.
        var otherService = loaded
        otherService.kind = .openAICompatible
        #expect(otherService.canUseSavedAPIKey == false)
        await #expect(throws: AIProviderSettingsError.self) {
            _ = try await AIProviderSettingsPersistence.save(otherService, settingsStore: store, secretStore: secrets)
        }

        // Neither may another address.
        var changedOrigin = loaded
        changedOrigin.endpointURLString = "https://attacker.example/v1"
        #expect(changedOrigin.canUseSavedAPIKey == false)
        await #expect(throws: AIProviderSettingsError.self) {
            _ = try await AIProviderSettingsPersistence.save(changedOrigin, settingsStore: store, secretStore: secrets)
        }

        // Editing model ID on the SAME provider & origin preserves saved credential cleanly.
        loaded.modelID = "openai/gpt-4o-mini"
        #expect(loaded.canUseSavedAPIKey == true)
        let updated = try await AIProviderSettingsPersistence.save(loaded, settingsStore: store, secretStore: secrets)
        #expect(updated.modelID == "openai/gpt-4o-mini")
        #expect(await secrets.apiKeyValue(for: saved.id) == "sk-or-secret")

        // Failed Keychain write on credential replacement must leave stored configuration untouched
        // so the previous secret is never associated with the new endpoint origin.
        let failingSecrets = FailingWriteProviderSecretStore(existing: [saved.id: "sk-or-secret"])
        var replacement = loaded
        replacement.updateEndpointURLString("https://new-origin.example/v1")
        replacement.setPendingAPIKey("sk-new-secret")
        await #expect(throws: Error.self) {
            _ = try await AIProviderSettingsPersistence.save(
                replacement,
                settingsStore: store,
                secretStore: failingSecrets
            )
        }
        let persistedAfterFailure = try #require(try store.aiProviderConfigurations().first { $0.id == saved.id })
        #expect(persistedAfterFailure.endpointURL == updated.endpointURL)

        // R4-H4: Pending credentials are bound to kind + origin. Editing the address drops them.
        var pendingDraft = loaded
        pendingDraft.setPendingAPIKey("sk-pending-for-openrouter")
        #expect(pendingDraft.canUsePendingAPIKey == true)
        pendingDraft.updateEndpointURLString("https://evil.example/v1")
        #expect(pendingDraft.pendingAPIKey.isEmpty)
        #expect(pendingDraft.canUsePendingAPIKey == false)

        // R4-M11: Remote plaintext HTTP endpoints fail validation consistently with discovery & ledger,
        // while loopback HTTP and remote HTTPS remain accepted.
        var plaintextRemote = AIProviderSettingsDraft.new(kind: .customOpenAICompatible)
        plaintextRemote.endpointURLString = "http://remote.example.test/v1"
        plaintextRemote.modelID = "gpt-4.1"
        #expect(plaintextRemote.validationIssues.contains(.httpEndpointRequired))
        #expect(plaintextRemote.configuration == nil)

        var loopbackHTTP = AIProviderSettingsDraft.new(kind: .ollamaLocal)
        loopbackHTTP.endpointURLString = "http://127.0.0.1:11434/v1"
        loopbackHTTP.modelID = "llama3.2"
        #expect(loopbackHTTP.validationIssues.isEmpty)
        #expect(loopbackHTTP.configuration != nil)

        // R4-H4: Moving from a service with a key to Ollama deletes the Keychain secret.
        // If metadata persistence then fails, rollback must restore the deleted secret.
        var switchToLocal = loaded
        switchToLocal.kind = .ollamaLocal
        switchToLocal.endpointURLString = AIProviderKind.ollamaLocal.defaultEndpointURLString
        switchToLocal.modelID = "llama3.2"
        struct SimulatedMetadataFailure: Error {}
        await #expect(throws: SimulatedMetadataFailure.self) {
            _ = try await AIProviderSettingsPersistence.save(
                switchToLocal,
                settingsStore: store,
                secretStore: secrets,
                beforeMetadataCommit: { throw SimulatedMetadataFailure() }
            )
        }
        #expect(await secrets.apiKeyValue(for: saved.id) == "sk-or-secret")
    }

    private static func makeDefaults() throws -> UserDefaults {
        let suiteName = "AIProviderSettingsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}

private actor FailingWriteProviderSecretStore: AIProviderSecretStore {
    enum SimulatedError: Error { case keychainWriteFailed }
    private var keys: [AIProviderID: String]

    init(existing: [AIProviderID: String]) {
        keys = existing
    }

    func apiKey(for providerID: AIProviderID) async throws -> String? {
        keys[providerID]
    }

    func setAPIKey(_: String, for _: AIProviderID) async throws {
        throw SimulatedError.keychainWriteFailed
    }

    func deleteAPIKey(for _: AIProviderID) async throws {
        throw SimulatedError.keychainWriteFailed
    }
}

private actor InMemoryProviderSecretStore: AIProviderSecretStore {
    private var keys: [AIProviderID: String] = [:]

    func apiKey(for providerID: AIProviderID) async throws -> String? {
        keys[providerID]
    }

    func setAPIKey(_ apiKey: String, for providerID: AIProviderID) async throws {
        keys[providerID] = apiKey
    }

    func deleteAPIKey(for providerID: AIProviderID) async throws {
        keys[providerID] = nil
    }

    func apiKeyValue(for providerID: AIProviderID) -> String? {
        keys[providerID]
    }
}
