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

/// One result per presented view. Avoid reading the system model in a view
/// initializer, which SwiftUI can run on every unrelated session update.
struct SettingsModelAvailability: DynamicProperty {
    @Environment(\.scenePhase) private var scenePhase
    @State private var resolved: AppleIntelligenceAvailability?
    private let fixed: AppleIntelligenceAvailability?

    init(_ fixed: AppleIntelligenceAvailability?) {
        self.fixed = fixed
    }

    var phase: ScenePhase { scenePhase }

    var value: AppleIntelligenceAvailability {
        fixed ?? resolved ?? .unavailable(reason: String(localized: "Checking…", bundle: .module))
    }

    @MainActor
    func refresh() async {
        guard fixed == nil, phase == .active else { return }
        let result = await Self.read()
        guard !Task.isCancelled else { return }
        resolved = result
    }

    static func read(
        using probe: @escaping @Sendable () -> AppleIntelligenceAvailability = { .current() }
    ) async -> AppleIntelligenceAvailability {
        await Task.detached(priority: .userInitiated) { probe() }.value
    }
}

struct AIWriterSection: View {
    @Environment(\.brevTheme) private var theme
    @State private var settings: AIWriterSettings
    @State private var providerSummary: AIWriterSectionProviderSummary
    @State private var providerRefreshRevision = 0
    @State private var installedModelsRevision = 0
    #if os(macOS)
    @State private var isPrivacyExpanded = false
    #endif

    private let settingsStore: SettingsPersistenceStore
    private let providerSecretStore: any AIProviderSecretStore
    private let accounts: [BrevAccount]
    private var modelAvailability: SettingsModelAvailability
    private let localModelDownloadManager: LocalModelDownloadManager
    private let isLocalModelPlatformSupported: Bool
    private let isLocalInferenceRuntimeInstalled: Bool
    private let agentMemoryController: AgentMemorySettingsController?
    #if os(macOS)
    private let localCLIAgentsController: LocalCLIAgentsSettingsController?
    #endif
    private let onProviderConfigurationChanged: () async -> Void

    init(
        settingsStore: SettingsPersistenceStore = .standard,
        providerSecretStore: any AIProviderSecretStore = AIProviderKeychainSecretStore(),
        accounts: [BrevAccount] = [],
        appleIntelligenceAvailability: AppleIntelligenceAvailability? = nil,
        localModelDownloadManager: LocalModelDownloadManager = .shared,
        isLocalModelPlatformSupported: Bool = DefaultLocalModelInferenceRuntime.isPlatformSupported,
        isLocalInferenceRuntimeInstalled: Bool = LocalDownloadedModelAIBackend.isInferenceRuntimeInstalled,
        agentMemoryController: AgentMemorySettingsController? = nil,
        localCLIAgentsController: Any? = nil,
        onProviderConfigurationChanged: @escaping () async -> Void = {}
    ) {
        self.settingsStore = settingsStore
        self.providerSecretStore = providerSecretStore
        self.accounts = accounts
        modelAvailability = SettingsModelAvailability(appleIntelligenceAvailability)
        self.localModelDownloadManager = localModelDownloadManager
        self.isLocalModelPlatformSupported = isLocalModelPlatformSupported
        self.isLocalInferenceRuntimeInstalled = isLocalInferenceRuntimeInstalled
        self.agentMemoryController = agentMemoryController
        #if os(macOS)
        self.localCLIAgentsController = localCLIAgentsController as? LocalCLIAgentsSettingsController
        #else
        _ = localCLIAgentsController
        #endif
        self.onProviderConfigurationChanged = onProviderConfigurationChanged
        _settings = State(initialValue: settingsStore.aiWriterSettings())
        _providerSummary = State(
            initialValue: AIWriterSectionProviderSummary.load(
                from: settingsStore,
                accounts: accounts,
                appleIntelligenceAvailability: appleIntelligenceAvailability ?? .modelNotReady,
                isLocalInferenceRuntimeInstalled: isLocalInferenceRuntimeInstalled
            )
        )
    }

    private var configuredProvider: AIProviderConfiguration? {
        providerSummary.configuredProvider
    }

    private var hasNonOnDeviceAccountOverride: Bool {
        providerSummary.hasNonOnDeviceAccountOverride
    }

    private var canInteractWithProactiveOnDeviceTriage: Bool {
        providerSummary.isProactiveTriageSwitchInteractive(for: settings)
    }

    /// The Mac shows this after the provider, which has to be chosen first.
    private var availabilityGroup: some View {
        SettingsGroup(
            title: String(localized: "Availability", bundle: .module),
            subtitle: settingsText(
                mac: "",
                phone: String(localized: "Turn the compose shortcuts on or off.", bundle: .module)
            ),
            symbolName: "wand.and.stars"
        ) {
            SettingsToggleRow(
                symbolName: "sparkles",
                title: String(localized: "Enable AI Writer", bundle: .module),
                subtitle: settingsText(
                    mac: String(localized: "Rewrites, translates and polishes drafts from the composer.", bundle: .module),
                    phone: String(
                        localized: "Compose shortcuts for rewriting, translating, and polishing drafts.",
                        bundle: .module
                    )
                ),
                isOn: enabledBinding
            )

            providerStatus

            SettingsToggleRow(
                symbolName: "text.badge.star",
                title: String(localized: "Automatic on-device summaries & priority", bundle: .module),
                subtitle: settingsText(
                    mac: String(
                        localized: "Short summaries, and Urgent or Needs reply badges. Works only with a provider on this Mac, so no mail leaves it.",
                        bundle: .module
                    ),
                    phone: String(
                        localized: "Generates short thread summaries and Urgent or Needs reply badges automatically only when an on-device AI provider is active. Never sends mail to cloud providers.",
                        bundle: .module
                    )
                ),
                isOn: proactiveOnDeviceBinding,
                isEnabled: canInteractWithProactiveOnDeviceTriage
            )

            if let proactiveStatusNote {
                statusNote(Text(proactiveStatusNote))
            }
        }
    }

    var body: some View {
        SectionScaffold(
            title: String(localized: "AI Writer", bundle: .module),
            subtitle: settingsText(
                mac: String(
                    localized: "Choose who does the writing first. Brev sends text only when you ask it to, straight to that provider.",
                    bundle: .module
                ),
                phone: String(
                    localized: "Brev sends text only when you invoke it, directly to the provider you choose. Brev does not proxy requests, sell credits, or meter usage.",
                    bundle: .module
                )
            )
        ) {
            SettingsGroupStack {
                #if os(iOS)
                availabilityGroup
                #endif

                AIProviderSettingsPanel(
                    settingsStore: settingsStore,
                    secretStore: providerSecretStore,
                    accounts: accounts,
                    appleIntelligenceAvailability: modelAvailability.value,
                    localModelDownloadManager: localModelDownloadManager,
                    isLocalModelPlatformSupported: isLocalModelPlatformSupported,
                    refreshRevision: providerRefreshRevision,
                    installedModelsRevision: installedModelsRevision,
                    onProviderConfigurationChanged: {
                        await refreshConfiguredProvider()
                        await onProviderConfigurationChanged()
                    }
                )

                #if os(macOS)
                availabilityGroup
                #endif

                LocalModelsSettingsGroup(
                    downloadManager: localModelDownloadManager,
                    activeModelID: activeDownloadedModelID,
                    isPlatformSupported: isLocalModelPlatformSupported,
                    onSelectModel: { descriptor in
                        await selectDownloadedLocalModel(descriptor)
                    },
                    onModelDeleted: { descriptor in
                        await handleDeletedLocalModel(descriptor)
                    },
                    onInstalledModelsChanged: {
                        installedModelsRevision += 1
                    }
                )

                if let agentMemoryController {
                    AgentMemorySettingsGroup(controller: agentMemoryController)
                }

                #if os(macOS)
                if let localCLIAgentsController {
                    LocalCLIAgentsSettingsGroup(controller: localCLIAgentsController)
                }
                #endif

                #if os(macOS)
                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    SettingsDisclosureRow(
                        symbolName: "hand.raised",
                        title: String(localized: "Privacy and consent", bundle: .module),
                        isExpanded: $isPrivacyExpanded
                    )
                    if isPrivacyExpanded {
                        privacyConsentContent
                            .settingsStackedControl()
                    }
                }
                .settingsGroupedSurface()
                #else
                DisclosureGroup(String(localized: "Privacy and consent", bundle: .module)) {
                    privacyConsentContent
                        .padding(.top, BrevSpacing.xs)
                }
                #endif
            }
            .task(id: modelAvailability.phase) {
                await modelAvailability.refresh()
                guard !Task.isCancelled else { return }
                await refreshConfiguredProvider()
            }
        }
    }

    private var privacyConsentContent: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Text(privacySummary)
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)

            SettingsToggleRow(
                symbolName: "text.quote",
                title: String(localized: "Match my writing voice in Compose", bundle: .module),
                subtitle: String(
                    localized: "Includes local style preferences and up to 3 redacted Sent snippets matched strictly to the draft's recipients or domains when invoking Compose AI. Off by default.",
                    bundle: .module
                ),
                isOn: composeVoiceMatchingBinding,
                isEnabled: settings.isAvailable
            )

            SettingsToggleRow(
                symbolName: "calendar.badge.clock",
                title: String(localized: "Include thread-relevant calendar context in summaries", bundle: .module),
                subtitle: String(
                    localized: "Includes thread-relevant cached upcoming meetings and anonymized overlap warnings (never unrelated event titles) when summarizing a thread. Off by default.",
                    bundle: .module
                ),
                isOn: threadSummaryCalendarBinding,
                isEnabled: settings.isAvailable
            )

            SettingsButton(String(localized: "Reset AI consent", bundle: .module), style: .secondary) {
                settings.resetConsent()
                settingsStore.save(settings)
            }
            .disabled(!settings.consentGiven)
        }
    }

    private var composeVoiceMatchingBinding: Binding<Bool> {
        Binding(
            get: { settings.composeVoiceMatchingEnabled },
            set: { newValue in
                settings.composeVoiceMatchingEnabled = newValue
                settingsStore.save(settings)
            }
        )
    }

    private var threadSummaryCalendarBinding: Binding<Bool> {
        Binding(
            get: { settings.threadSummaryCalendarContextEnabled },
            set: { newValue in
                settings.threadSummaryCalendarContextEnabled = newValue
                settingsStore.save(settings)
            }
        )
    }

    /// A loose status sentence inside a group; on macOS it starts on the row text edge.
    @ViewBuilder
    private func statusNote(_ text: Text) -> some View {
        let note = text
            .brevFont(.caption)
            .foregroundStyle(theme.textSecondary.color)
        #if os(macOS)
        note.settingsStackedControl()
        #else
        note
        #endif
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { settings.isAvailable },
            set: { newValue in
                settings.setAvailable(newValue)
                settingsStore.save(settings)
            }
        )
    }

    private var proactiveOnDeviceBinding: Binding<Bool> {
        Binding(
            get: {
                providerSummary.proactiveTriageSwitchValue(for: settings)
            },
            set: { newValue in
                guard providerSummary.applyProactiveTriageToggle(newValue, to: &settings) else { return }
                settingsStore.save(settings)
            }
        )
    }

    private var proactiveStatusNote: String? {
        providerSummary.proactiveStatusNote(for: settings)
    }

    @ViewBuilder
    private var providerStatus: some View {
        if let configuredProvider {
            statusNote(Text("Using \(configuredProvider.displayName) · \(configuredProvider.transparencyLabel)", bundle: .module))
        } else {
            statusNote(Text("Choose a provider below before AI Writer can send a request.", bundle: .module))
        }
    }

    private var privacySummary: String {
        let consentState = settings.consentGiven
            ? String(localized: "granted", bundle: .module)
            : String(localized: "not granted", bundle: .module)
        if let configuredProvider {
            if configuredProvider.kind.isOnDevice {
                if hasNonOnDeviceAccountOverride {
                    return String(
                        localized: "Consent is \(consentState). Default AI Writer requests stay on this device (\(configuredProvider.transparencyLabel)); accounts with a custom provider override follow that provider’s policy.",
                        bundle: .module
                    )
                }
                return String(
                    localized: "Consent is \(consentState). When you use AI Writer, text is processed locally (\(configuredProvider.transparencyLabel)) and never leaves this device.",
                    bundle: .module
                )
            }
            return String(
                localized: "Consent is \(consentState). When you use AI Writer, \(configuredProvider.transparencyLabel). Review that provider’s privacy policy before enabling it.",
                bundle: .module
            )
        }
        return String(
            localized: "Consent is \(consentState). AI Writer cannot send anything until you configure a provider.",
            bundle: .module
        )
    }

    private var activeDownloadedModelID: String? {
        guard let configuredProvider,
              configuredProvider.kind == .onDeviceDownloadedModel,
              configuredProvider.isEnabled
        else { return nil }
        return configuredProvider.modelID
    }

    @MainActor
    private func selectDownloadedLocalModel(_ descriptor: LocalModelDescriptor) async {
        guard isLocalModelPlatformSupported else { return }
        let existing = ((try? settingsStore.aiProviderConfigurations()) ?? [])
            .first { $0.id == LocalDownloadedModelAIBackend.providerID }
        let configuration = AIProviderConfiguration.onDeviceDownloadedModel(
            modelID: descriptor.id,
            isEnabled: true,
            isDefault: true,
            assignedAccountID: existing?.assignedAccountID
        )
        let draft = AIProviderSettingsDraft(configuration: configuration, hasSavedAPIKey: false)
        _ = try? await AIProviderSettingsPersistence.save(
            draft,
            settingsStore: settingsStore,
            secretStore: providerSecretStore
        )
        providerRefreshRevision += 1
        await refreshConfiguredProvider()
        await onProviderConfigurationChanged()
    }

    @MainActor
    private func handleDeletedLocalModel(_ descriptor: LocalModelDescriptor) async {
        guard activeDownloadedModelID == descriptor.id else { return }
        try? AIProviderSettingsPersistence.disable(
            providerID: LocalDownloadedModelAIBackend.providerID,
            settingsStore: settingsStore
        )
        providerRefreshRevision += 1
        await refreshConfiguredProvider()
        await onProviderConfigurationChanged()
    }

    @MainActor
    private func refreshConfiguredProvider() async {
        providerSummary = AIWriterSectionProviderSummary.load(
            from: settingsStore,
            accounts: accounts,
            appleIntelligenceAvailability: modelAvailability.value,
            isLocalInferenceRuntimeInstalled: isLocalInferenceRuntimeInstalled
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
                localized: "Turn on AI Writer above and choose an on-device provider to enable automatic summaries.",
                bundle: .module
            )
        }
        if hasDownloadedModelMissingRuntime {
            return String(
                localized: "Install a compatible local inference helper (such as llama-cli) to run automatic summaries with a downloaded model.",
                bundle: .module
            )
        }
        if !hasActiveOnDeviceProvider {
            return String(
                localized: "Only available when an on-device AI provider is active. Cloud and BYOK providers require an explicit click.",
                bundle: .module
            )
        }
        if hasNonOnDeviceAccountOverride, settings.proactiveOnDeviceTriageEnabled {
            return String(
                localized: "Runs automatically only for accounts using on-device AI. Accounts with a cloud or BYOK override stay manual.",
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
        isLocalInferenceRuntimeInstalled: Bool = LocalDownloadedModelAIBackend.isInferenceRuntimeInstalled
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
            if let assignedProviderID = assignments.providerID(forAccountID: accountID) {
                return providersByID[assignedProviderID]
            }
            if let legacyProvider = legacyOverrideByAccountID[accountID] {
                return legacyProvider
            }
            return usableDefaultProvider
        }

        let hasNonOnDeviceAccountOverride = allAccountIDs.contains { accountID in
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
