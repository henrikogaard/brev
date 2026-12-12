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

struct AIProviderSettingsPanel: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.openURL) private var openURL
    @State private var draft = AIProviderSettingsDraft.new(kind: .openAICompatible)
    @State private var baselineDraft: AIProviderSettingsDraft?
    @State private var configurations: [AIProviderConfiguration] = []
    @State private var selectedProviderID: AIProviderID?
    @State private var installedLocalModelIDs: Set<String> = []
    @State private var hasLoaded = false
    @State private var isChoosingProviderPreset = false
    @State private var isEditingProvider = false
    @State private var isWorking = false
    @State private var isLoadingModels = false
    @State private var discoveredModels: [AIProviderDiscoveredModel] = []
    @State private var modelDiscoveryGeneration: UInt64 = 0
    @State private var activeDiscoveryBinding: AIProviderSettingsDraft.ModelDiscoveryBinding?
    @State private var statusMessage: ProviderStatusMessage?
    #if os(macOS)
    @State private var isProviderOptionsExpanded = false
    @State private var isProviderActionsExpanded = false
    #endif

    private let settingsStore: SettingsPersistenceStore
    private let secretStore: any AIProviderSecretStore
    private let accounts: [BrevAccount]
    private let appleIntelligenceAvailability: AppleIntelligenceAvailability
    private let localModelDownloadManager: LocalModelDownloadManager
    private let isLocalModelPlatformSupported: Bool
    private let refreshRevision: Int
    private let installedModelsRevision: Int
    private let onProviderConfigurationChanged: () async -> Void

    init(
        settingsStore: SettingsPersistenceStore,
        secretStore: any AIProviderSecretStore,
        accounts: [BrevAccount] = [],
        appleIntelligenceAvailability: AppleIntelligenceAvailability = .current(),
        localModelDownloadManager: LocalModelDownloadManager = .shared,
        isLocalModelPlatformSupported: Bool = DefaultLocalModelInferenceRuntime.isPlatformSupported,
        refreshRevision: Int = 0,
        installedModelsRevision: Int = 0,
        onProviderConfigurationChanged: @escaping () async -> Void = {}
    ) {
        self.settingsStore = settingsStore
        self.secretStore = secretStore
        self.accounts = accounts
        self.appleIntelligenceAvailability = appleIntelligenceAvailability
        self.localModelDownloadManager = localModelDownloadManager
        self.isLocalModelPlatformSupported = isLocalModelPlatformSupported
        self.refreshRevision = refreshRevision
        self.installedModelsRevision = installedModelsRevision
        self.onProviderConfigurationChanged = onProviderConfigurationChanged
    }

    var body: some View {
        SettingsGroup(
            title: String(localized: "AI provider", bundle: .module),
            subtitle: String(localized: "Choose where Brev processes requests when you invoke an AI feature.", bundle: .module),
            symbolName: "server.rack"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                onDeviceAppleIntelligenceCard
                #if os(macOS)
                BrevDivider()
                #endif
                providerContent
            }
            .task {
                await loadDraftIfNeeded()
                await refreshInstalledLocalModels()
            }
            .onChange(of: refreshRevision) { _, _ in
                Task {
                    await handleExternalRefresh()
                }
            }
            .onChange(of: installedModelsRevision) { _, _ in
                Task {
                    await refreshInstalledLocalModels()
                }
            }
            .onChange(of: isEditingProvider) { _, editing in
                if editing {
                    Task { await refreshInstalledLocalModels() }
                }
            }
            .onChange(of: selectedProviderID) { _, providerID in
                Task { await selectProvider(providerID) }
            }
        }
    }

    private var isAppleIntelligenceActiveDefault: Bool {
        configurations.contains {
            $0.kind == .appleIntelligence && $0.isEnabled && $0.isDefault
        }
    }

    private var onDeviceAppleIntelligenceCard: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                #if os(iOS)
                Image(systemName: "cpu")
                    .foregroundStyle(
                        appleIntelligenceAvailability.isSelectable
                            ? theme.accent.color
                            : theme.textSecondary.color
                    )
                #else
                SettingsSymbol(symbolName: "cpu")
                #endif
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    Text(OnDeviceAIPlatformLabel.appleIntelligenceDisplayName)
                    #if os(iOS)
                        .brevFont(.headline)
                    #else
                        .brevFont(.body)
                    #endif
                        .foregroundStyle(theme.textPrimary.color)
                    Text(appleIntelligenceAvailability.settingsStatusMessage)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: BrevSpacing.sm)
                if isAppleIntelligenceActiveDefault && appleIntelligenceAvailability.isSelectable {
                    Text(OnDeviceAIPlatformLabel.transparencyLabel)
                        .brevFont(.caption)
                        .foregroundStyle(theme.accent.color)
                } else {
                    SettingsButton(
                        String(localized: "Use on this device", bundle: .module),
                        style: .secondary
                    ) {
                        Task { await enableAppleIntelligence() }
                    }
                    .disabled(isWorking || !appleIntelligenceAvailability.isSelectable)
                }
            }
        }
        #if os(iOS)
        .padding(BrevSpacing.md)
        #endif
        .opacity(appleIntelligenceAvailability.isSelectable ? 1 : 0.72)
    }

    @ViewBuilder
    private var providerContent: some View {
        if isChoosingProviderPreset {
            providerCategoryChooser
        } else if configurations.isEmpty && !isEditingProvider {
            providerSetup
        } else if isEditingProvider {
            providerEditor
        } else {
            configuredProviderOverview
        }
    }

    private var providerCategoryChooser: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            HStack {
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    Text("Choose how to connect AI", bundle: .module)
                        .brevFont(.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    Text(
                        "Pick a preset to pre-fill its endpoint and model, or connect with one-click OAuth sign-in.",
                        bundle: .module
                    )
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: BrevSpacing.sm)
                SettingsButton(String(localized: "Back", bundle: .module), style: .secondary) {
                    isChoosingProviderPreset = false
                }
            }

            ForEach(AIProviderSetupCategory.allCases) { category in
                let kinds = category.providerKinds.filter { $0 != .appleIntelligence }
                if !kinds.isEmpty {
                    VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                        Text(category.settingsTitle)
                            .brevFont(.subheadline)
                            .foregroundStyle(theme.textPrimary.color)
                        Text(category.settingsSubtitle)
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)

                        VStack(spacing: BrevSpacing.xs) {
                            ForEach(kinds, id: \.self) { kind in
                                Button {
                                    beginEditingNewPreset(kind)
                                } label: {
                                    HStack(alignment: .center, spacing: BrevSpacing.sm) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(kind.settingsTitle)
                                                .brevFont(.body)
                                                .foregroundStyle(theme.textPrimary.color)
                                            Text(kind.settingsSubtitle)
                                                .brevFont(.caption)
                                                .foregroundStyle(theme.textSecondary.color)
                                                .multilineTextAlignment(.leading)
                                        }
                                        Spacer(minLength: BrevSpacing.sm)
                                        Image(systemName: "chevron.right")
                                            .font(.caption)
                                            .foregroundStyle(theme.textSecondary.color)
                                    }
                                    .padding(BrevSpacing.sm)
                                    .background(theme.bgSecondary.color)
                                    .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    private var providerSetup: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            SettingsInfoCallout(
                symbolName: "hand.raised",
                message: String(
                    localized: "No provider is configured. Brev connects directly to the provider you choose, stores provider metadata locally, and keeps API keys in Keychain only.",
                    bundle: .module
                ),
                tone: .info
            )

            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text("Set up a provider", bundle: .module)
                #if os(macOS)
                    .brevFont(.body)
                #else
                    .brevFont(.headline)
                #endif
                    .foregroundStyle(theme.textPrimary.color)
                Text("Use OpenAI-compatible services, a self-hosted endpoint, or a local model such as Ollama.", bundle: .module)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            }

            SettingsButton(String(localized: "Choose provider", bundle: .module), style: .primary) {
                beginAddingProvider()
            }
            .disabled(isWorking)

            statusCallout
        }
    }

    private var configuredProviderOverview: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            if configurations.count > 1 {
                configuredProviderPicker
            }

            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(selectedConfiguration?.displayName ?? String(localized: "Configured provider", bundle: .module))
                #if os(macOS)
                    .brevFont(.body)
                #else
                    .brevFont(.headline)
                #endif
                    .foregroundStyle(theme.textPrimary.color)
                Text(selectedConfiguration?.transparencyLabel ?? draft.transparencyPreview)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
                Text(selectedConfiguration?
                    .isEnabled == true ? String(localized: "Available for AI features after consent.", bundle: .module) : String(
                        localized: "Disabled for AI features.",
                        bundle: .module
                    ))
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            #if os(iOS)
            .padding(BrevSpacing.md)
            #endif

            ViewThatFits(in: .horizontal) {
                SettingsButtonRow {
                    SettingsButton(String(localized: "Edit provider", bundle: .module)) {
                        isEditingProvider = true
                        statusMessage = nil
                    }
                    SettingsButton(
                        String(localized: "Add provider", bundle: .module),
                        systemImage: SettingsButton.addSymbol,
                        style: .secondary
                    ) {
                        beginAddingProvider()
                    }
                }

                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    SettingsButton(String(localized: "Edit provider", bundle: .module)) {
                        isEditingProvider = true
                        statusMessage = nil
                    }
                    SettingsButton(
                        String(localized: "Add provider", bundle: .module),
                        systemImage: SettingsButton.addSymbol,
                        style: .secondary
                    ) {
                        beginAddingProvider()
                    }
                }
            }
            .disabled(isWorking)

            statusCallout
        }
    }

    private var providerEditor: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            SettingsPickerRow(
                symbolName: "square.stack.3d.up",
                title: String(localized: "Provider preset", bundle: .module),
                subtitle: draft.kind.settingsSubtitle,
                selection: presetBinding
            ) {
                ForEach(editablePresets, id: \.self) { kind in
                    Text(kind.settingsTitle).tag(kind)
                }
            }
            .disabled(draft.kind.isOnDevice)

            providerTextField(
                title: String(localized: "Display name", bundle: .module),
                text: $draft.displayName,
                prompt: draft.kind.settingsDisplayName
            )

            if !draft.kind.isOnDevice {
                providerTextField(
                    title: String(localized: "Endpoint URL", bundle: .module),
                    text: endpointURLBinding,
                    prompt: draft.kind.defaultEndpointString
                )
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif

                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    providerTextField(
                        title: String(localized: "Model ID", bundle: .module),
                        text: $draft.modelID,
                        prompt: draft.kind.defaultModelID.isEmpty ? "model-name" : draft.kind.defaultModelID
                    )
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif

                    if draft.kind.supportsModelDiscovery {
                        HStack(spacing: BrevSpacing.sm) {
                            SettingsButton(
                                isLoadingModels
                                    ? String(localized: "Loading models…", bundle: .module)
                                    : String(localized: "Load models", bundle: .module),
                                style: .secondary
                            ) {
                                Task { await loadAvailableModels() }
                            }
                            .disabled(isWorking || isLoadingModels)

                            if !discoveredModels.isEmpty {
                                Picker(
                                    String(localized: "Available models", bundle: .module),
                                    selection: $draft.modelID
                                ) {
                                    ForEach(discoveredModels) { model in
                                        Text(model.displayName).tag(model.id)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                            }
                        }
                    }
                }
            } else if draft.kind == .onDeviceDownloadedModel {
                SettingsPickerRow(
                    symbolName: "arrow.down.circle",
                    title: String(localized: "Downloaded model", bundle: .module),
                    subtitle: String(
                        localized: "Manage model downloads and SHA-256 verification in Local Models below.",
                        bundle: .module
                    ),
                    selection: $draft.modelID
                ) {
                    ForEach(LocalModelCatalog.curatedModels) { model in
                        Text(model.displayName).tag(model.id)
                    }
                }
                if let blockingReason = editorBlockingReason {
                    SettingsInfoCallout(
                        symbolName: "exclamationmark.triangle",
                        message: blockingReason,
                        tone: .warning
                    )
                }
            } else if !appleIntelligenceAvailability.isSelectable {
                SettingsInfoCallout(
                    symbolName: "exclamationmark.triangle",
                    message: appleIntelligenceAvailability.settingsStatusMessage,
                    tone: .warning
                )
            }

            if draft.kind.supportsOAuthSignIn {
                oauthSignInSection
            }

            if draft.requiresAPIKey, draft.kind != .chatGPTOAuth {
                apiKeyField
            } else if !draft.requiresAPIKey {
                SettingsInfoCallout(
                    symbolName: "key.slash",
                    message: draft.apiKeyStatusText,
                    tone: .success
                )
            }

            if let consoleURL = draft.kind.consoleURL {
                SettingsButton(String(localized: "Open provider console…", bundle: .module), style: .secondary) {
                    openURL(consoleURL)
                }
            }

            SettingsInfoCallout(
                symbolName: "lock.shield",
                message: draft.transparencyPreview,
                tone: .info
            )

            SettingsToggleRow(
                symbolName: "power",
                title: String(localized: "Enable provider", bundle: .module),
                subtitle: String(localized: "Allow AI features to use this provider after consent.", bundle: .module),
                isOn: $draft.isEnabled
            )

            if let caveat = draft.platformCaveatMessage {
                SettingsInfoCallout(
                    symbolName: "network",
                    message: caveat,
                    tone: .info
                )
            }

            if let transportWarning = draft.transportWarning {
                SettingsInfoCallout(
                    symbolName: "exclamationmark.shield",
                    message: transportWarning,
                    tone: .warning
                )
            }

            #if os(macOS)
            SettingsDisclosureRow(
                symbolName: "slider.horizontal.3",
                title: String(localized: "Provider options", bundle: .module),
                isExpanded: $isProviderOptionsExpanded
            )
            if isProviderOptionsExpanded {
                providerOptionsContent
            }
            #else
            DisclosureGroup(String(localized: "Provider options", bundle: .module)) {
                providerOptionsContent
                    .padding(.top, BrevSpacing.sm)
            }
            #endif

            validationMessages
            statusCallout
            editorActionButtons

            if selectedProviderID != nil {
                existingProviderActions
            }
        }
    }

    private var providerOptionsContent: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            SettingsToggleRow(
                symbolName: "star",
                title: String(localized: "Default provider", bundle: .module),
                subtitle: String(localized: "Use this when an account has no override.", bundle: .module),
                isOn: $draft.isDefault
            )

            accountRoutingPicker
        }
    }

    private var configuredProviderPicker: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text("Configured providers", bundle: .module)
                .brevFont(.subheadline)
                .foregroundStyle(theme.textPrimary.color)
            Picker(String(localized: "Configured provider", bundle: .module), selection: $selectedProviderID) {
                ForEach(configurations) { configuration in
                    Text(configuration.displayName).tag(Optional(configuration.id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
    }

    private var selectedConfiguration: AIProviderConfiguration? {
        configurations.first(where: { $0.id == selectedProviderID }) ?? configurations.first
    }

    private var accountRoutingPicker: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text("Account routing", bundle: .module)
                .brevFont(.subheadline)
                .foregroundStyle(theme.textPrimary.color)
            Picker(String(localized: "Account routing", bundle: .module), selection: $draft.assignedAccountID) {
                Text("No account override", bundle: .module).tag(String?.none)
                ForEach(accounts) { account in
                    Text(account.emailAddress).tag(Optional(account.id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            Text(
                "An account override wins over the default provider. A missing key never falls back to another provider.",
                bundle: .module
            )
            .brevFont(.caption)
            .foregroundStyle(theme.textSecondary.color)
        }
    }

    private var editablePresets: [AIProviderKind] {
        switch draft.kind {
        case .appleIntelligence:
            return [.appleIntelligence]
        case .onDeviceDownloadedModel:
            return [.onDeviceDownloadedModel]
        case .openRouter, .openCode, .chatGPTOAuth, .anthropic, .openAIResponses,
             .openAICompatible, .mistral, .gemini, .ollamaLocal, .lmStudio,
             .openCodeLocalServer, .customOpenAICompatible:
            return AIProviderKind.allCases.filter { !$0.isOnDevice }
        }
    }

    @ViewBuilder
    private var oauthSignInSection: some View {
        switch draft.kind {
        case .openRouter:
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                SettingsButton(
                    String(localized: "Sign in with OpenRouter", bundle: .module),
                    style: .primary
                ) {
                    Task { await signInWithOpenRouter() }
                }
                .disabled(isWorking)
                Text(
                    "Opens OpenRouter in a secure sign-in sheet and saves a user-scoped key directly into Keychain.",
                    bundle: .module
                )
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
            }
        case .chatGPTOAuth:
            let oauthConfig = ChatGPTOAuthConfiguration.fromBundle()
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                SettingsButton(
                    String(localized: "Sign in with ChatGPT", bundle: .module),
                    style: .primary
                ) {
                    Task { await signInWithChatGPT() }
                }
                .disabled(isWorking || !oauthConfig.isConfigured)
                Text(draft.apiKeyStatusText)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                if !oauthConfig.isConfigured,
                   let message = ChatGPTOAuthFlowError.missingClientID.errorDescription {
                    SettingsInfoCallout(
                        symbolName: "info.circle",
                        message: message,
                        tone: .info
                    )
                }
            }
        default:
            EmptyView()
        }
    }

    private var presetBinding: Binding<AIProviderKind> {
        Binding(
            get: { draft.kind },
            set: { newValue in
                draft.applyPreset(newValue)
                invalidateDiscoveredModels()
                statusMessage = nil
            }
        )
    }

    private var endpointURLBinding: Binding<String> {
        Binding(
            get: { draft.endpointURLString },
            set: { newValue in
                let previousBinding = draft.modelDiscoveryBinding()
                draft.updateEndpointURLString(newValue)
                if draft.modelDiscoveryBinding() != previousBinding {
                    invalidateDiscoveredModels()
                }
            }
        )
    }

    private var pendingAPIKeyBinding: Binding<String> {
        Binding(
            get: { draft.pendingAPIKey },
            set: { newValue in
                draft.setPendingAPIKey(newValue)
            }
        )
    }

    private var apiKeyField: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text("API key", bundle: .module)
                .brevFont(.subheadline)
                .foregroundStyle(theme.textPrimary.color)
            SecureField(draft.redactedKeyPresentation, text: pendingAPIKeyBinding)
                .textFieldStyle(.roundedBorder)
            Text(draft.apiKeyStatusText)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    @ViewBuilder
    private var validationMessages: some View {
        if !draft.validationIssues.isEmpty {
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                ForEach(draft.validationIssues, id: \.message) { issue in
                    SettingsInfoCallout(
                        symbolName: "exclamationmark.triangle",
                        message: issue.message,
                        tone: .warning
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var statusCallout: some View {
        if let statusMessage {
            SettingsInfoCallout(
                symbolName: statusMessage.symbolName,
                message: statusMessage.message,
                tone: statusMessage.tone
            )
        }
    }

    private var editorActionButtons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: BrevSpacing.sm) {
                saveButton
                cancelButton
            }

            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                saveButton
                cancelButton
            }
        }
    }

    private var editorBlockingReason: String? {
        AIProviderEditorValidation.blockingReason(
            for: draft,
            appleIntelligenceAvailability: appleIntelligenceAvailability,
            isLocalModelPlatformSupported: isLocalModelPlatformSupported,
            installedLocalModelIDs: installedLocalModelIDs
        )
    }

    private var saveButton: some View {
        SettingsButton(String(localized: "Save provider", bundle: .module), style: .primary) {
            Task { await saveDraft() }
        }
        .disabled(
            isWorking
                || !draft.validationIssues.isEmpty
                || editorBlockingReason != nil
        )
    }

    private var cancelButton: some View {
        SettingsButton(String(localized: "Cancel", bundle: .module), style: .secondary) {
            Task { await cancelEditing() }
        }
        .disabled(isWorking)
    }

    @ViewBuilder
    private var existingProviderActions: some View {
        #if os(macOS)
        SettingsDisclosureRow(
            symbolName: "ellipsis.circle",
            title: String(localized: "Provider actions", bundle: .module),
            isExpanded: $isProviderActionsExpanded
        )
        if isProviderActionsExpanded {
            providerActionsContent
                .settingsStackedControl()
        }
        #else
        DisclosureGroup(String(localized: "Provider actions", bundle: .module)) {
            providerActionsContent
                .padding(.top, BrevSpacing.sm)
        }
        #endif
    }

    private var providerActionsContent: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            SettingsButton(String(localized: "Restore preset", bundle: .module), style: .secondary) {
                draft.applyPreset(draft.kind)
                statusMessage = ProviderStatusMessage(
                    message: String(localized: "Provider fields restored to the selected preset.", bundle: .module),
                    tone: .info
                )
            }
            .disabled(isWorking)

            disableButton
            deleteButton
        }
    }

    private var disableButton: some View {
        SettingsButton(String(localized: "Disable", bundle: .module), style: .secondary) {
            Task { await disableProvider() }
        }
        .disabled(isWorking || !draft.isEnabled)
    }

    private var deleteButton: some View {
        SettingsButton(
            String(localized: "Delete", bundle: .module),
            style: .destructive,
            confirmationTitle: String(localized: "Delete this AI provider?", bundle: .module)
        ) {
            Task { await deleteProvider() }
        }
        .disabled(isWorking)
    }

    private func providerTextField(
        title: String,
        text: Binding<String>,
        prompt: String
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(title)
                .brevFont(.subheadline)
                .foregroundStyle(theme.textPrimary.color)
            TextField(prompt, text: text)
                .textFieldStyle(.roundedBorder)
        }
    }

    @MainActor
    private func loadDraftIfNeeded() async {
        guard !hasLoaded else { return }
        configurations = (try? settingsStore.aiProviderConfigurations()) ?? []
        selectedProviderID = configurations.first?.id
        await loadSelectedDraft()
        hasLoaded = true
    }

    private func invalidateDiscoveredModels() {
        modelDiscoveryGeneration &+= 1
        discoveredModels = []
        activeDiscoveryBinding = nil
        isLoadingModels = false
    }

    private func beginAddingProvider() {
        selectedProviderID = nil
        invalidateDiscoveredModels()
        statusMessage = nil
        isChoosingProviderPreset = true
        isEditingProvider = false
    }

    private func beginEditingNewPreset(_ kind: AIProviderKind) {
        selectedProviderID = nil
        invalidateDiscoveredModels()
        let newDraft = AIProviderSettingsDraft.new(kind: kind)
        draft = newDraft
        baselineDraft = newDraft
        statusMessage = nil
        isChoosingProviderPreset = false
        isEditingProvider = true
    }

    @MainActor
    private func signInWithOpenRouter() async {
        guard isEditingProvider,
              let binding = draft.oauthInitiationBinding(for: .openRouter)
        else {
            statusMessage = ProviderStatusMessage(
                message: String(
                    localized: "OpenRouter sign-in requires the official OpenRouter endpoint (https://openrouter.ai).",
                    bundle: .module
                ),
                tone: .warning
            )
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let flow = OpenRouterOAuthFlow()
            let apiKey = try await flow.signIn()
            guard isEditingProvider, draft.applyOAuthCredential(apiKey, matching: binding) else {
                statusMessage = ProviderStatusMessage(
                    message: String(
                        localized: "Provider settings changed while signing in. The returned OpenRouter key was discarded — retry sign-in for this provider.",
                        bundle: .module
                    ),
                    tone: .warning
                )
                return
            }
            statusMessage = ProviderStatusMessage(
                message: String(
                    localized: "Signed in with OpenRouter. Click Save provider to store the key in Keychain and enable it.",
                    bundle: .module
                ),
                tone: .success
            )
        } catch OpenRouterOAuthFlowError.userCancelled {
            statusMessage = nil
        } catch {
            statusMessage = ProviderStatusMessage(
                message: safeErrorMessage(error),
                tone: .warning
            )
        }
    }

    @MainActor
    private func signInWithChatGPT() async {
        guard isEditingProvider,
              let binding = draft.oauthInitiationBinding(for: .chatGPTOAuth)
        else {
            statusMessage = ProviderStatusMessage(
                message: String(
                    localized: "ChatGPT sign-in requires the official OpenAI endpoint (https://api.openai.com).",
                    bundle: .module
                ),
                tone: .warning
            )
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let flow = ChatGPTOAuthFlow()
            let bundle = try await flow.signIn()
            let encoded = try bundle.encodeStoredSecret()
            guard isEditingProvider, draft.applyOAuthCredential(encoded, matching: binding) else {
                statusMessage = ProviderStatusMessage(
                    message: String(
                        localized: "Provider settings changed while signing in. The returned ChatGPT session was discarded — retry sign-in for this provider.",
                        bundle: .module
                    ),
                    tone: .warning
                )
                return
            }
            statusMessage = ProviderStatusMessage(
                message: String(
                    localized: "Signed in with ChatGPT. Click Save provider to store the session in Keychain on this device.",
                    bundle: .module
                ),
                tone: .success
            )
        } catch ChatGPTOAuthFlowError.userCancelled {
            statusMessage = nil
        } catch {
            statusMessage = ProviderStatusMessage(
                message: safeErrorMessage(error),
                tone: .warning
            )
        }
    }

    @MainActor
    private func loadAvailableModels() async {
        guard isEditingProvider,
              let discoveryBinding = draft.modelDiscoveryBinding(),
              let endpointURL = URL(string: draft.endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            statusMessage = ProviderStatusMessage(
                message: AIProviderModelDiscoveryError.invalidEndpoint.errorDescription ?? "",
                tone: .warning
            )
            return
        }
        let initiatingKind = draft.kind
        let initiatingProviderID = draft.id
        let pending = draft.pendingAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let usePendingKey = draft.canUsePendingAPIKey
        let useSavedKey = draft.canUseSavedAPIKey

        modelDiscoveryGeneration &+= 1
        let requestGeneration = modelDiscoveryGeneration
        activeDiscoveryBinding = discoveryBinding
        isLoadingModels = true
        defer {
            if modelDiscoveryGeneration == requestGeneration {
                isLoadingModels = false
            }
        }
        do {
            let apiKey: String?
            if usePendingKey {
                if initiatingKind == .chatGPTOAuth,
                   let bundle = ChatGPTOAuthTokenBundle.decodeStoredSecret(pending) {
                    apiKey = bundle.accessToken
                } else {
                    apiKey = pending
                }
            } else if useSavedKey {
                if initiatingKind == .chatGPTOAuth {
                    apiKey = try await ChatGPTOAuthTokenCoordinator.shared.validAccessToken(
                        providerID: initiatingProviderID,
                        secretStore: secretStore
                    )
                } else {
                    apiKey = try? await secretStore.apiKey(for: initiatingProviderID)
                }
            } else {
                apiKey = nil
            }
            guard isEditingProvider,
                  modelDiscoveryGeneration == requestGeneration,
                  draft.matchesModelDiscoveryBinding(discoveryBinding)
            else {
                return
            }
            let models = try await AIProviderModelDiscovery.fetchModels(
                kind: initiatingKind,
                baseURL: endpointURL,
                apiKey: apiKey
            )
            guard isEditingProvider,
                  modelDiscoveryGeneration == requestGeneration,
                  draft.matchesModelDiscoveryBinding(discoveryBinding)
            else {
                return
            }
            discoveredModels = models
            if draft.modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let first = models.first {
                draft.modelID = first.id
            }
            statusMessage = ProviderStatusMessage(
                message: String(
                    format: String(localized: "Loaded %lld models from provider.", bundle: .module),
                    Int64(models.count)
                ),
                tone: .success
            )
        } catch {
            guard isEditingProvider,
                  modelDiscoveryGeneration == requestGeneration,
                  draft.matchesModelDiscoveryBinding(discoveryBinding)
            else {
                return
            }
            statusMessage = ProviderStatusMessage(
                message: safeErrorMessage(error),
                tone: .warning
            )
        }
    }

    @MainActor
    private func cancelEditing() async {
        selectedProviderID = AIProviderEditorPresentation.selectionAfterCancellingAdd(
            selectedProviderID: selectedProviderID,
            configuredProviderIDs: configurations.map(\.id)
        )
        await loadSelectedDraft()
        invalidateDiscoveredModels()
        statusMessage = nil
        isChoosingProviderPreset = false
        isEditingProvider = false
    }

    @MainActor
    private func selectProvider(_ providerID: AIProviderID?) async {
        guard hasLoaded, providerID != nil else { return }
        selectedProviderID = providerID
        invalidateDiscoveredModels()
        await loadSelectedDraft()
        statusMessage = nil
    }

    @MainActor
    private func loadSelectedDraft() async {
        invalidateDiscoveredModels()
        let loaded = await AIProviderSettingsPersistence.loadDraft(
            providerID: selectedProviderID,
            settingsStore: settingsStore,
            secretStore: secretStore
        )
        draft = loaded
        baselineDraft = loaded
    }

    @MainActor
    private func refreshInstalledLocalModels() async {
        let installed = await localModelDownloadManager.installedModels()
        installedLocalModelIDs = Set(installed.map(\.id))
        if editorBlockingReason == nil, statusMessage?.tone == .warning {
            statusMessage = nil
        }
    }

    @MainActor
    private func handleExternalRefresh() async {
        await refreshInstalledLocalModels()
        let updatedConfigurations = (try? settingsStore.aiProviderConfigurations()) ?? []
        let outcome = AIProviderEditorPresentation.stateAfterExternalRefresh(
            isEditingProvider: isEditingProvider,
            selectedProviderID: selectedProviderID,
            currentDraft: draft,
            baselineDraft: baselineDraft,
            updatedConfigurations: updatedConfigurations
        )
        configurations = updatedConfigurations
        selectedProviderID = outcome.selectedProviderID
        if outcome.shouldExitEditing {
            isEditingProvider = false
            invalidateDiscoveredModels()
        }
        if let rebasedDraft = outcome.rebasedDraft {
            draft = rebasedDraft
            if let activeDiscoveryBinding, !rebasedDraft.matchesModelDiscoveryBinding(activeDiscoveryBinding) {
                invalidateDiscoveredModels()
            }
        }
        if let updatedBaselineDraft = outcome.updatedBaselineDraft {
            baselineDraft = updatedBaselineDraft
        }
        if outcome.shouldReloadDraft {
            await loadSelectedDraft()
        }
    }

    @MainActor
    private func refreshConfigurations(selecting providerID: AIProviderID?) {
        configurations = (try? settingsStore.aiProviderConfigurations()) ?? []
        selectedProviderID = providerID ?? configurations.first?.id
    }

    @MainActor
    private func enableAppleIntelligence() async {
        guard appleIntelligenceAvailability.isSelectable else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let existing = ((try? settingsStore.aiProviderConfigurations()) ?? [])
                .first { $0.id == AppleIntelligenceAIBackend.providerID }
            let configuration = AIProviderConfiguration.appleIntelligence(
                isEnabled: true,
                isDefault: true,
                assignedAccountID: existing?.assignedAccountID
            )
            let onDeviceDraft = AIProviderSettingsDraft(
                configuration: configuration,
                hasSavedAPIKey: false
            )
            let saved = try await AIProviderSettingsPersistence.save(
                onDeviceDraft,
                settingsStore: settingsStore,
                secretStore: secretStore
            )
            let savedDraft = AIProviderSettingsDraft(configuration: saved, hasSavedAPIKey: false)
            draft = savedDraft
            baselineDraft = savedDraft
            refreshConfigurations(selecting: saved.id)
            await onProviderConfigurationChanged()
            isEditingProvider = false
            statusMessage = ProviderStatusMessage(
                message: String(
                    localized: "Apple Intelligence selected for on-device AI. Requests stay on this device.",
                    bundle: .module
                ),
                tone: .success
            )
        } catch {
            statusMessage = ProviderStatusMessage(
                message: safeErrorMessage(error),
                tone: .warning
            )
        }
    }

    @MainActor
    private func saveDraft() async {
        await refreshInstalledLocalModels()
        if let blockingReason = editorBlockingReason {
            statusMessage = ProviderStatusMessage(
                message: blockingReason,
                tone: .warning
            )
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let saved = try await AIProviderSettingsPersistence.save(
                draft,
                settingsStore: settingsStore,
                secretStore: secretStore
            )
            let hasSavedKey = saved.requiresAPIKey
                && (draft.canUseSavedAPIKey || !draft.pendingAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            let savedDraft = AIProviderSettingsDraft(
                configuration: saved,
                hasSavedAPIKey: hasSavedKey
            )
            draft = savedDraft
            baselineDraft = savedDraft
            refreshConfigurations(selecting: saved.id)
            await onProviderConfigurationChanged()
            isEditingProvider = false
            statusMessage = ProviderStatusMessage(
                message: String(
                    localized: "Provider saved locally and its account routes are active. API keys stay in Keychain.",
                    bundle: .module
                ),
                tone: .success
            )
        } catch {
            statusMessage = ProviderStatusMessage(
                message: safeErrorMessage(error),
                tone: .warning
            )
        }
    }

    @MainActor
    private func disableProvider() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try AIProviderSettingsPersistence.disable(
                providerID: draft.id,
                settingsStore: settingsStore
            )
            draft.isEnabled = false
            refreshConfigurations(selecting: draft.id)
            await onProviderConfigurationChanged()
            isEditingProvider = false
            statusMessage = ProviderStatusMessage(
                message: String(localized: "Provider disabled.", bundle: .module),
                tone: .success
            )
        } catch {
            statusMessage = ProviderStatusMessage(
                message: safeErrorMessage(error),
                tone: .warning
            )
        }
    }

    @MainActor
    private func deleteProvider() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await AIProviderSettingsPersistence.delete(
                providerID: draft.id,
                settingsStore: settingsStore,
                secretStore: secretStore
            )
            refreshConfigurations(selecting: nil)
            await loadSelectedDraft()
            await onProviderConfigurationChanged()
            isEditingProvider = false
            statusMessage = ProviderStatusMessage(
                message: String(localized: "Provider deleted and saved API key removed from Keychain.", bundle: .module),
                tone: .success
            )
        } catch {
            statusMessage = ProviderStatusMessage(
                message: safeErrorMessage(error),
                tone: .warning
            )
        }
    }

    private func safeErrorMessage(_ error: Error) -> String {
        let rawMessage = (error as? LocalizedError)?.errorDescription
            ?? String(describing: error)
        let apiKey = draft.pendingAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else { return rawMessage }
        return rawMessage.replacingOccurrences(of: apiKey, with: "[redacted]")
    }
}

/// Resolves the provider selection after cancelling the Add provider editor or refreshing externally.
enum AIProviderEditorPresentation {
    struct RefreshOutcome: Equatable {
        let selectedProviderID: AIProviderID?
        let rebasedDraft: AIProviderSettingsDraft?
        let updatedBaselineDraft: AIProviderSettingsDraft?
        let shouldReloadDraft: Bool
        let shouldExitEditing: Bool
    }

    static func selectionAfterCancellingAdd(
        selectedProviderID: AIProviderID?,
        configuredProviderIDs: [AIProviderID]
    ) -> AIProviderID? {
        selectedProviderID ?? configuredProviderIDs.first
    }

    /// Computes how an external configuration refresh (such as selecting or deleting a local model)
    /// updates the provider panel via a field-level three-way rebase:
    /// user-edited fields stay intact, untouched fields pull the latest stored values, and
    /// `updatedBaselineDraft` advances to the latest stored configuration.
    static func stateAfterExternalRefresh(
        isEditingProvider: Bool,
        selectedProviderID: AIProviderID?,
        currentDraft: AIProviderSettingsDraft,
        baselineDraft: AIProviderSettingsDraft?,
        updatedConfigurations: [AIProviderConfiguration]
    ) -> RefreshOutcome {
        let fallbackSelection = updatedConfigurations.first(where: \.isDefault)?.id
            ?? updatedConfigurations.first?.id

        guard isEditingProvider else {
            let preserved = selectedProviderID.flatMap { id in
                updatedConfigurations.contains(where: { $0.id == id }) ? id : nil
            }
            return RefreshOutcome(
                selectedProviderID: preserved ?? fallbackSelection,
                rebasedDraft: nil,
                updatedBaselineDraft: nil,
                shouldReloadDraft: true,
                shouldExitEditing: false
            )
        }

        // Adding a new provider: never clobber the unsaved draft.
        guard let selectedProviderID else {
            return RefreshOutcome(
                selectedProviderID: nil,
                rebasedDraft: nil,
                updatedBaselineDraft: nil,
                shouldReloadDraft: false,
                shouldExitEditing: false
            )
        }

        // Edited provider was removed externally: fall back cleanly.
        guard let latestConfig = updatedConfigurations.first(where: { $0.id == selectedProviderID }) else {
            return RefreshOutcome(
                selectedProviderID: fallbackSelection,
                rebasedDraft: nil,
                updatedBaselineDraft: nil,
                shouldReloadDraft: true,
                shouldExitEditing: updatedConfigurations.isEmpty
            )
        }

        let latestDraft = AIProviderSettingsDraft(
            configuration: latestConfig,
            hasSavedAPIKey: currentDraft.hasSavedAPIKey
        )
        let rebased = rebaseDraft(
            current: currentDraft,
            baseline: baselineDraft,
            latest: latestDraft
        )
        return RefreshOutcome(
            selectedProviderID: selectedProviderID,
            rebasedDraft: rebased,
            updatedBaselineDraft: latestDraft,
            shouldReloadDraft: false,
            shouldExitEditing: false
        )
    }

    /// Performs a field-level three-way merge between `current` (user edits), `baseline`
    /// (loaded snapshot), and `latest` (updated stored configuration).
    private static func rebaseDraft(
        current: AIProviderSettingsDraft,
        baseline: AIProviderSettingsDraft?,
        latest: AIProviderSettingsDraft
    ) -> AIProviderSettingsDraft {
        guard let baseline else { return current }
        let mergedKind = current.kind != baseline.kind ? current.kind : latest.kind
        let mergedEndpoint = current.endpointURLString != baseline.endpointURLString
            ? current.endpointURLString
            : latest.endpointURLString
        let mergedOrigin = AIProviderSettingsDraft.normalizedOrigin(from: mergedEndpoint)
        let pendingStillMatches = !current.pendingAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && current.pendingCredentialKind == mergedKind
            && current.pendingCredentialOrigin != nil
            && current.pendingCredentialOrigin == mergedOrigin
        return AIProviderSettingsDraft(
            id: latest.id,
            kind: mergedKind,
            displayName: current.displayName != baseline.displayName ? current.displayName : latest.displayName,
            endpointURLString: mergedEndpoint,
            modelID: current.modelID != baseline.modelID ? current.modelID : latest.modelID,
            isEnabled: current.isEnabled != baseline.isEnabled ? current.isEnabled : latest.isEnabled,
            isDefault: current.isDefault != baseline.isDefault ? current.isDefault : latest.isDefault,
            assignedAccountID: current.assignedAccountID != baseline.assignedAccountID
                ? current.assignedAccountID
                : latest.assignedAccountID,
            pendingAPIKey: pendingStillMatches ? current.pendingAPIKey : "",
            pendingCredentialKind: pendingStillMatches ? current.pendingCredentialKind : nil,
            pendingCredentialOrigin: pendingStillMatches ? current.pendingCredentialOrigin : nil,
            hasSavedAPIKey: current.hasSavedAPIKey,
            savedCredentialKind: latest.savedCredentialKind ?? current.savedCredentialKind,
            savedCredentialOrigin: latest.savedCredentialOrigin ?? current.savedCredentialOrigin
        )
    }
}

private struct ProviderStatusMessage: Equatable {
    let message: String
    let tone: SettingsCalloutTone

    var symbolName: String {
        switch tone {
        case .info:
            return "info.circle"
        case .success:
            return "checkmark.circle"
        case .warning:
            return "exclamationmark.triangle"
        }
    }
}
