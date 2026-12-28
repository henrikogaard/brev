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
import BrevBackend
import BrevDesign
import BrevThemes
import SwiftUI

/// AI Writer: one switch, who does the writing, and what it may use.
struct AIWriterSection: View {
    @State private var settings: AIWriterSettings
    @State private var providers: AIProviderPanelModel
    @State private var memory: AgentMemoryModel?
    @State private var page: AIWriterPage?

    private let settingsStore: SettingsPersistenceStore

    init(
        settingsStore: SettingsPersistenceStore = .standard,
        providerSecretStore: any AIProviderSecretStore = AIProviderKeychainSecretStore(),
        accounts: [BrevAccount] = [],
        appleIntelligenceAvailability: AppleIntelligenceAvailability = .current(),
        localModelDownloadManager: LocalModelDownloadManager = .shared,
        isLocalModelPlatformSupported: Bool = DefaultLocalModelInferenceRuntime.isPlatformSupported,
        isLocalInferenceRuntimeInstalled: Bool = LocalDownloadedModelAIBackend.isInferenceRuntimeInstalled,
        installedModelIDs: Set<String> = [],
        agentMemoryController: AgentMemorySettingsController? = nil,
        localCLIAgentsController: Any? = nil,
        onProviderConfigurationChanged: @escaping () async -> Void = {}
    ) {
        self.settingsStore = settingsStore
        _settings = State(initialValue: settingsStore.aiWriterSettings())
        _memory = State(initialValue: agentMemoryController.map(AgentMemoryModel.init(controller:)))
        _providers = State(initialValue: AIProviderPanelModel(
            settingsStore: settingsStore,
            secretStore: providerSecretStore,
            accounts: accounts,
            appleIntelligence: appleIntelligenceAvailability,
            downloadManager: localModelDownloadManager,
            isLocalModelPlatformSupported: isLocalModelPlatformSupported,
            isModelHelperInstalled: isLocalInferenceRuntimeInstalled,
            installedModelIDs: installedModelIDs,
            agentsController: localCLIAgentsController,
            onChange: onProviderConfigurationChanged
        ))
    }

    var body: some View {
        SectionScaffold(title: String(localized: "AI Writer", bundle: .module)) {
            SettingsGroupStack {
                writerGroup
                AIProviderChoiceGroup(model: providers) { page = $0 }
                summariesGroup
                aboutYouGroup
                #if os(macOS)
                if let agents = providers.agents { LocalCLIAgentsSettingsGroup(model: agents) }
                #endif
            }
        }
        .task {
            await providers.load()
            await memory?.load()
        }
        #if os(macOS)
        .sheet(item: $page) { pageView($0) }
        #else
        .navigationDestination(item: $page) { pageView($0) }
        #endif
    }

    @ViewBuilder
    private func pageView(_ page: AIWriterPage) -> some View {
        switch page {
        case .addProvider:
            AIProviderSetupPage(model: providers, onDone: closePage)
        case .provider(let id):
            AIProviderEditPage(providerID: id, model: providers, onDone: closePage)
        case .downloadedModels:
            #if os(macOS)
            LocalModelsPage(model: providers, onClose: closePage)
            #else
            LocalModelsPage(model: providers)
            #endif
        case .memory:
            if let memory {
                #if os(macOS)
                AgentMemoryPage(model: memory, onClose: closePage)
                #else
                AgentMemoryPage(model: memory)
                #endif
            }
        }
    }

    private func closePage() { page = nil }

    // MARK: - Groups

    private var writerGroup: some View {
        SettingsGroup(title: "", subtitle: "", symbolName: "wand.and.stars") {
            SettingsToggleRow(
                symbolName: "wand.and.stars",
                title: Self.switchTitle,
                subtitle: Self.explanation,
                isOn: enabledBinding,
                // It says what turning the switch on agrees to.
                alwaysExplains: true
            )
        }
    }

    static let switchTitle = String(localized: "Use AI Writer", bundle: .module)
    static let summariesTitle = String(localized: "Automatic summaries", bundle: .module)
    static let voiceTitle = String(localized: "Match my writing voice", bundle: .module)
    static let calendarTitle = String(localized: "Calendar in summaries", bundle: .module)
    static let summariesGroupTitle = String(localized: "Summaries", bundle: .module)
    static let aboutYouTitle = String(localized: "About you", bundle: .module)

    private static let explanation = String(
        localized: "Rewrites, translates and summarizes when you ask. Your text goes to the AI you choose below.",
        bundle: .module
    )

    private var summariesGroup: some View {
        let note = providers.summary.proactiveStatusNote(for: settings) ?? String(
            localized: "Short summaries, and Urgent or Needs reply badges. Runs only on this device.", bundle: .module
        )
        return SettingsGroup(title: Self.summariesGroupTitle, subtitle: "", symbolName: "text.badge.star") {
            SettingsRowStack {
                SettingsToggleRow(
                    symbolName: "text.badge.star",
                    title: Self.summariesTitle,
                    subtitle: note,
                    isOn: summariesBinding,
                    isEnabled: providers.summary.isProactiveTriageSwitchInteractive(for: settings),
                    alwaysExplains: true
                )
                SettingsToggleRow(
                    symbolName: "calendar",
                    title: Self.calendarTitle,
                    subtitle: String(
                        localized: "Meetings that belong to the conversation. Other events are never named.",
                        bundle: .module
                    ),
                    isOn: binding(for: \.threadSummaryCalendarContextEnabled),
                    isEnabled: settings.isAvailable,
                    alwaysExplains: true
                )
            }
        }
    }

    private var aboutYouGroup: some View {
        SettingsGroup(title: Self.aboutYouTitle, subtitle: "", symbolName: "person.text.rectangle") {
            SettingsRowStack {
                SettingsToggleRow(
                    symbolName: "text.quote",
                    title: Self.voiceTitle,
                    subtitle: String(
                        localized: "Up to 3 messages you sent to the same people, with private details removed.",
                        bundle: .module
                    ),
                    isOn: binding(for: \.composeVoiceMatchingEnabled),
                    isEnabled: settings.isAvailable,
                    alwaysExplains: true
                )
                if let memory {
                    AgentMemoryRows(model: memory) { page = .memory }
                }
            }
        }
    }

    // MARK: - Bindings

    /// Turning AI Writer on is the consent. Turning it off withdraws it, with
    /// everything it allowed, so that nothing is quietly on the next time.
    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { settings.isAvailable },
            set: { isOn in
                if isOn { settings.setAvailable(true) } else { settings.resetConsent() }
                settingsStore.save(settings)
            }
        )
    }

    private var summariesBinding: Binding<Bool> {
        Binding(
            get: { providers.summary.proactiveTriageSwitchValue(for: settings) },
            set: { isOn in
                guard providers.summary.applyProactiveTriageToggle(isOn, to: &settings) else { return }
                settingsStore.save(settings)
            }
        )
    }

    private func binding(for keyPath: WritableKeyPath<AIWriterSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { isOn in
                settings[keyPath: keyPath] = isOn
                settingsStore.save(settings)
            }
        )
    }
}

struct AIWriterSectionProviderSummary: Equatable {
    let configuredProvider: AIProviderConfiguration?
    let hasActiveOnDeviceProvider: Bool
    let hasNonOnDeviceAccountOverride: Bool
    let hasDownloadedModelMissingRuntime: Bool

    /// Whether the user can turn automatic on-device triage ON.
    func canEnableProactiveTriage(for settings: AIWriterSettings) -> Bool {
        settings.isAvailable && hasActiveOnDeviceProvider
    }

    /// Whether an already-enabled automatic-triage preference remains visible and opt-outable
    /// while a downloaded local model is waiting for its local inference helper.
    func canOptOutPausedProactiveTriage(for settings: AIWriterSettings) -> Bool {
        settings.isAvailable && hasDownloadedModelMissingRuntime && settings.proactiveOnDeviceTriageEnabled
    }

    /// Switch value shown for automatic on-device triage.
    func proactiveTriageSwitchValue(for settings: AIWriterSettings) -> Bool {
        guard settings.proactiveOnDeviceTriageEnabled else { return false }
        return canEnableProactiveTriage(for: settings) || canOptOutPausedProactiveTriage(for: settings)
    }

    /// Whether the automatic on-device triage switch accepts user interaction.
    func isProactiveTriageSwitchInteractive(for settings: AIWriterSettings) -> Bool {
        canEnableProactiveTriage(for: settings) || canOptOutPausedProactiveTriage(for: settings)
    }

    /// Applies a toggle interaction, allowing opt-out anytime while gating opt-in on runtime readiness.
    func applyProactiveTriageToggle(_ newValue: Bool, to settings: inout AIWriterSettings) -> Bool {
        if newValue {
            guard canEnableProactiveTriage(for: settings) else { return false }
            settings.proactiveOnDeviceTriageEnabled = true
            return true
        }
        guard settings.proactiveOnDeviceTriageEnabled else { return false }
        settings.proactiveOnDeviceTriageEnabled = false
        return true
    }

    func proactiveStatusNote(for settings: AIWriterSettings) -> String? {
        if !settings.isAvailable {
            return String(
                localized: "Summaries and badges without asking. Turn on AI Writer first.",
                bundle: .module
            )
        }
        if hasDownloadedModelMissingRuntime {
            return String(
                localized: "Needs llama-cli, which isn’t installed on this Mac.",
                bundle: .module
            )
        }
        if !hasActiveOnDeviceProvider {
            return String(
                localized: "Needs an AI that runs on this device, so that no mail is sent without you asking.",
                bundle: .module
            )
        }
        if hasNonOnDeviceAccountOverride, settings.proactiveOnDeviceTriageEnabled {
            return String(
                localized: "Only for accounts that use AI on this device.",
                bundle: .module
            )
        }
        return nil
    }

    static func load(
        from settingsStore: SettingsPersistenceStore,
        accounts: [BrevAccount],
        appleIntelligenceAvailability: AppleIntelligenceAvailability,
        isLocalInferenceRuntimeInstalled: Bool = LocalDownloadedModelAIBackend.isInferenceRuntimeInstalled
    ) -> AIWriterSectionProviderSummary {
        let configurations = (try? settingsStore.aiProviderConfigurations()) ?? []
        let assignments = (try? settingsStore.aiProviderAssignments()) ?? AIProviderAccountAssignments()
        return evaluate(
            configurations: configurations,
            assignments: assignments,
            accounts: accounts,
            appleIntelligenceAvailability: appleIntelligenceAvailability,
            isLocalInferenceRuntimeInstalled: isLocalInferenceRuntimeInstalled
        )
    }

    static func evaluate(
        configurations: [AIProviderConfiguration],
        assignments: AIProviderAccountAssignments,
        accounts: [BrevAccount],
        appleIntelligenceAvailability: AppleIntelligenceAvailability,
        isLocalInferenceRuntimeInstalled: Bool = LocalDownloadedModelAIBackend.isInferenceRuntimeInstalled,
        agentAccountIDs: Set<String> = []
    ) -> AIWriterSectionProviderSummary {
        let configuredProvider = configurations.first(where: \.isDefault)
            ?? configurations.first
        let providersByID = Dictionary(uniqueKeysWithValues: configurations.map { ($0.id, $0) })
        let legacyOverrideByAccountID: [String: AIProviderConfiguration] = configurations.reduce(into: [:]) { map, config in
            guard let accountID = config.assignedAccountID, map[accountID] == nil else { return }
            map[accountID] = config
        }
        let allAccountIDs = Set(accounts.map(\.id)).union(legacyOverrideByAccountID.keys)

        func isUsableOnDevice(_ provider: AIProviderConfiguration) -> Bool {
            guard provider.isEnabled,
                  provider.kind.isOnDevice,
                  provider.validationIssues.isEmpty
            else { return false }
            if provider.kind == .appleIntelligence {
                return appleIntelligenceAvailability.isSelectable
            }
            if provider.kind == .onDeviceDownloadedModel {
                return isLocalInferenceRuntimeInstalled
            }
            return true
        }

        func isConfiguredDownloadedModel(_ provider: AIProviderConfiguration) -> Bool {
            provider.isEnabled
                && provider.kind == .onDeviceDownloadedModel
                && provider.validationIssues.isEmpty
        }

        // Mirror `AIProviderResolver` routing strictly: only an explicit default provider
        // (`isDefault == true`) or an explicit account assignment can make an account active.
        let usableDefaultProvider = configurations.first {
            $0.isDefault && $0.isEnabled && $0.validationIssues.isEmpty
        }

        func activeProvider(forAccountID accountID: String) -> AIProviderConfiguration? {
            // An agent writes for this account, and agents don't run on the device.
            if agentAccountIDs.contains(accountID) { return nil }
            if let assignedProviderID = assignments.providerID(forAccountID: accountID) {
                return providersByID[assignedProviderID]
            }
            if let legacyProvider = legacyOverrideByAccountID[accountID] {
                return legacyProvider
            }
            return usableDefaultProvider
        }

        let hasNonOnDeviceAccountOverride = allAccountIDs.contains { accountID in
            if agentAccountIDs.contains(accountID) { return true }
            if let assignedProviderID = assignments.providerID(forAccountID: accountID) {
                guard let provider = providersByID[assignedProviderID] else { return false }
                return provider.isEnabled && !provider.kind.isOnDevice
            }
            guard let legacyProvider = legacyOverrideByAccountID[accountID] else { return false }
            return legacyProvider.isEnabled && !legacyProvider.kind.isOnDevice
        }

        let hasActiveOnDeviceRoute: Bool
        let hasActiveDownloadedModelRoute: Bool
        if allAccountIDs.isEmpty {
            hasActiveOnDeviceRoute = usableDefaultProvider.map(isUsableOnDevice) ?? false
            hasActiveDownloadedModelRoute = usableDefaultProvider.map(isConfiguredDownloadedModel) ?? false
        } else {
            hasActiveOnDeviceRoute = allAccountIDs.contains { accountID in
                activeProvider(forAccountID: accountID).map(isUsableOnDevice) ?? false
            }
            hasActiveDownloadedModelRoute = allAccountIDs.contains { accountID in
                activeProvider(forAccountID: accountID).map(isConfiguredDownloadedModel) ?? false
            }
        }

        return AIWriterSectionProviderSummary(
            configuredProvider: configuredProvider,
            hasActiveOnDeviceProvider: hasActiveOnDeviceRoute,
            hasNonOnDeviceAccountOverride: hasNonOnDeviceAccountOverride,
            hasDownloadedModelMissingRuntime: !hasActiveOnDeviceRoute
                && !isLocalInferenceRuntimeInstalled
                && hasActiveDownloadedModelRoute
        )
    }
}
