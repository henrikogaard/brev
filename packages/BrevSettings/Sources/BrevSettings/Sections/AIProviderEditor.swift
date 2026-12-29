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
import BrevDesign
import BrevThemes
import Observation
import SwiftUI

/// A provider that is being set up or changed, and what its service is asked meanwhile.
@MainActor
@Observable
final class AIProviderEditorModel {
    var draft: AIProviderSettingsDraft
    let isNew: Bool
    /// Brev is signing in, saving or removing.
    private(set) var isWorking = false
    private(set) var isLoadingModels = false
    private(set) var problem: String?
    private var loadedModels: [AIProviderDiscoveredModel] = []
    /// The service ``loadedModels`` came from.
    private var loadedFrom: AIProviderSettingsDraft.ModelDiscoveryBinding?
    @ObservationIgnored private let assistants: AIAssistantsModel

    /// Sets up a new provider.
    init(kind: AIProviderKind, assistants: AIAssistantsModel) {
        var draft = AIProviderSettingsDraft.new(kind: kind)
        // Named after its address unless someone gives it a name.
        if kind == .customOpenAICompatible { draft.displayName = "" }
        self.draft = draft
        isNew = true
        self.assistants = assistants
    }

    /// Changes a provider that is set up already.
    init(id: AIProviderID, assistants: AIAssistantsModel) {
        let provider = assistants.providers.first { $0.id == id }
        draft = provider.map { AIProviderSettingsDraft(configuration: $0, hasSavedAPIKey: false) }
            ?? .new(kind: .customOpenAICompatible)
        isNew = false
        self.assistants = assistants
    }

    /// Finds out whether a key is saved. The key itself is never shown.
    func load() async {
        guard !isNew else { return }
        let stored = await AIProviderSettingsPersistence.loadDraft(
            providerID: draft.id, settingsStore: assistants.settingsStore, secretStore: assistants.secretStore
        )
        guard stored.id == draft.id else { return }
        draft.hasSavedAPIKey = stored.hasSavedAPIKey
        draft.savedCredentialKind = stored.savedCredentialKind
        draft.savedCredentialOrigin = stored.savedCredentialOrigin
    }

    /// The models of the service the draft points to now.
    var models: [AIProviderDiscoveredModel] { loadedFrom == draft.modelDiscoveryBinding() ? loadedModels : [] }

    var hasCredential: Bool { draft.canUsePendingAPIKey || draft.canUseSavedAPIKey }

    /// Where the text goes, or `nil` until the draft has a complete address.
    var host: String? {
        URL(string: draft.endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines))?.host()
    }

    /// The draft with a name, also when the field is empty.
    private var namedDraft: AIProviderSettingsDraft {
        var draft = draft
        if draft.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draft.displayName = host ?? "" }
        return draft
    }

    var canSave: Bool {
        !isWorking && namedDraft.validationIssues.isEmpty && (hasCredential || !draft.requiresAPIKey)
    }

    /// Signing in works only with the service's own address.
    var canSignIn: Bool { !isWorking && draft.oauthInitiationBinding(for: draft.kind) != nil }

    /// Opens the service's sign-in page in the browser and keeps what it gives back until the draft is saved.
    func signIn() async {
        guard canSignIn, let binding = draft.oauthInitiationBinding(for: draft.kind) else { return }
        await work(orSay: String(localized: "Couldn't sign in.", bundle: .module)) {
            let secret = switch self.draft.kind {
            case .chatGPTOAuth: try await ChatGPTOAuthFlow().signIn().encodeStoredSecret()
            default: try await OpenRouterOAuthFlow().signIn()
            }
            // The address may have changed meanwhile. The key must not go to another service.
            self.draft.applyOAuthCredential(secret, matching: binding)
        }
    }

    /// Asks the service which models it has. Only ever runs when someone asks for the list.
    func loadModels() async {
        guard !isLoadingModels else { return }
        guard let binding = draft.modelDiscoveryBinding(),
              let address = URL(string: draft.endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            problem = AIProviderModelDiscoveryError.invalidEndpoint.errorDescription
            return
        }
        isLoadingModels = true
        defer { isLoadingModels = false }
        do {
            let found = try await AIProviderModelDiscovery.fetchModels(kind: draft.kind, baseURL: address, apiKey: key())
            guard draft.matchesModelDiscoveryBinding(binding) else { return }
            loadedModels = found
            loadedFrom = binding
            if draft.modelID.isEmpty, let first = found.first { draft.modelID = first.id }
            problem = nil
        } catch {
            guard draft.matchesModelDiscoveryBinding(binding) else { return }
            problem = message(for: error, summary: String(localized: "Couldn't load the models.", bundle: .module))
        }
    }

    /// Saves the provider. A new one is used right away. Returns whether it worked.
    func save() async -> Bool {
        await work(orSay: String(localized: "Couldn't save the AI service.", bundle: .module)) {
            try await self.assistants.save(self.namedDraft, isNew: self.isNew)
        }
    }

    /// Removes the provider and its key. Returns whether it worked.
    func remove() async -> Bool {
        await work(orSay: String(localized: "Couldn't remove the AI service.", bundle: .module)) {
            try await self.assistants.removeProvider(self.draft.id)
        }
    }

    @discardableResult
    private func work(orSay summary: String, _ action: () async throws -> Void) async -> Bool {
        isWorking = true
        defer { isWorking = false }
        do {
            try await action()
            problem = nil
            return true
        } catch OpenRouterOAuthFlowError.userCancelled, ChatGPTOAuthFlowError.userCancelled {
            problem = nil
        } catch {
            problem = message(for: error, summary: summary)
        }
        return false
    }

    /// The key to ask for models with: the one just entered, otherwise the saved one.
    private func key() async throws -> String? {
        if draft.canUsePendingAPIKey {
            let key = draft.pendingAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard draft.kind == .chatGPTOAuth else { return key }
            return ChatGPTOAuthTokenBundle.decodeStoredSecret(key)?.accessToken ?? key
        }
        guard draft.canUseSavedAPIKey else { return nil }
        guard draft.kind == .chatGPTOAuth else { return try await assistants.secretStore.apiKey(for: draft.id) }
        return try await ChatGPTOAuthTokenCoordinator.shared.validAccessToken(
            providerID: draft.id, secretStore: assistants.secretStore
        )
    }

    /// What went wrong, without the key in case a service repeats it. Brev's own errors say it all.
    /// Those of the system only give a reason, so `summary` comes first.
    private func message(for error: any Error, summary: String) -> String {
        let key = draft.pendingAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = error is any LocalizedError ? error.localizedDescription : summary.explained(by: error)
        return key.isEmpty ? message : message.replacingOccurrences(of: key, with: "…")
    }
}

/// Sets up a provider or changes one: its key or sign-in, its model and, rarely, its name and address.
struct AIProviderEditor: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.openURL) private var openURL
    @State private var model: AIProviderEditorModel
    @State private var showsMore = false
    @State private var isRemoving = false
    private let isPushed: Bool
    /// Set when leaving leads back to the list of what can be added.
    private let back: (() -> Void)?
    private let close: () -> Void

    /// Changes a provider that is set up already.
    init(id: AIProviderID, assistants: AIAssistantsModel, isPushed: Bool, close: @escaping () -> Void) {
        _model = State(initialValue: AIProviderEditorModel(id: id, assistants: assistants))
        self.isPushed = isPushed
        back = nil
        self.close = close
    }

    /// Sets up a new provider.
    init(
        kind: AIProviderKind, assistants: AIAssistantsModel, isPushed: Bool,
        back: @escaping () -> Void, close: @escaping () -> Void
    ) {
        _model = State(initialValue: AIProviderEditorModel(kind: kind, assistants: assistants))
        self.isPushed = isPushed
        self.back = back
        self.close = close
    }

    #if os(macOS)
    var body: some View {
        BrevDialog(
            title, subtitle: destination, scrolls: false
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                if let problem = model.problem {
                    BrevInlineStatus(message: problem, tone: .danger, lineLimit: nil)
                }
                if needsAddress { addressField }
                if model.draft.kind.supportsOAuthSignIn { signInButton }
                if showsKey {
                    BrevFormField(Self.keyTitle, note: Self.keyNote) {
                        HStack(spacing: BrevSpacing.sm) {
                            BrevTextField(Self.keyTitle, text: $model.draft.pendingAPIKey, prompt: keyPrompt, isSecure: true)
                            getKeyButton
                        }
                    }
                }
                BrevFormField(Self.modelTitle) {
                    VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                        HStack(spacing: BrevSpacing.sm) {
                            BrevTextField(Self.modelTitle, text: $model.draft.modelID, prompt: Self.modelPrompt)
                                .autocorrectionDisabled()
                            loadModelsButton
                        }
                        if !model.models.isEmpty { modelPicker.labelsHidden().fixedSize() }
                    }
                }
                SettingsDisclosureRow(title: String(localized: "More", bundle: .module), isExpanded: $showsMore)
                if showsMore {
                    if !needsAddress { addressField }
                    BrevFormField(Self.nameTitle) {
                        BrevTextField(Self.nameTitle, text: $model.draft.displayName, prompt: model.host ?? "")
                    }
                }
            }
            .padding(BrevSpacing.lg)
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: saveTitle,
                canConfirm: model.canSave,
                canCancel: !model.isWorking,
                onCancel: back ?? close,
                onConfirm: save
            ) {
                if !model.isNew {
                    BrevButton(verbatim: Self.removeTitle, style: .secondary) { isRemoving = true }
                        .disabled(model.isWorking)
                }
                if model.isWorking { ProgressView().controlSize(.small) }
            }
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(removalQuestion)
        .task { await model.load() }
    }

    private var addressField: some View {
        BrevFormField(Self.addressTitle) {
            BrevTextField(
                Self.addressTitle, text: $model.draft.endpointURLString, prompt: "https://example.com/v1"
            )
            .autocorrectionDisabled()
        }
    }
    #else
    var body: some View {
        if isPushed {
            form
        } else {
            NavigationStack { form }
        }
    }

    private var form: some View {
        Form {
            Group {
                if let problem = model.problem {
                    Section {
                        BrevInlineStatus(message: problem, tone: .danger, lineLimit: nil)
                            .brevInlineStatusPlacement(.row)
                    }
                }
                if needsAddress {
                    Section { addressField } header: { Text(verbatim: Self.addressTitle).brevGroupCaption() }
                }
                if model.draft.kind.supportsOAuthSignIn { Section { signInButton } }
                if showsKey {
                    Section {
                        SettingsEditorTextField(
                            label: Self.keyTitle, text: $model.draft.pendingAPIKey, prompt: keyPrompt, isSecure: true
                        )
                        getKeyButton
                    } header: {
                        Text(verbatim: Self.keyTitle).brevGroupCaption()
                    } footer: {
                        Text(verbatim: Self.keyNote).brevGroupCaption()
                    }
                }
                Section {
                    SettingsEditorTextField(label: Self.modelTitle, text: $model.draft.modelID, prompt: Self.modelPrompt)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    loadModelsButton
                    if !model.models.isEmpty { modelPicker }
                } header: {
                    Text(verbatim: Self.modelTitle).brevGroupCaption()
                } footer: {
                    Text(verbatim: destination).brevGroupCaption()
                }
                Section {
                    SettingsDisclosureRow(title: String(localized: "More", bundle: .module), isExpanded: $showsMore)
                    if showsMore {
                        SettingsEditorTextField(
                            label: Self.nameTitle, text: $model.draft.displayName, prompt: model.host ?? Self.nameTitle
                        )
                        if !needsAddress { addressField }
                    }
                }
                if !model.isNew {
                    Section {
                        SettingsButton(Self.removeTitle, style: .destructive) { isRemoving = true }
                            .disabled(model.isWorking)
                    }
                }
            }
            .listRowBackground(theme.bgPrimary.color)
            .listRowSeparatorTint(theme.separator.color)
        }
        .settingsFormChrome()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isPushed, back == nil {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module), action: close).disabled(model.isWorking)
                        .brevBarButton()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                if model.isWorking {
                    ProgressView()
                } else {
                    Button(saveTitle, action: save).disabled(!model.canSave)
                }
            }
        }
        .modifier(removalQuestion)
        .task { await model.load() }
    }

    private var addressField: some View {
        SettingsEditorTextField(
            label: Self.addressTitle, text: $model.draft.endpointURLString, prompt: "https://example.com/v1"
        )
        .keyboardType(.URL)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
    }
    #endif

    // MARK: - Texts

    private var title: String {
        guard model.isNew else { return model.draft.displayName }
        return model.draft.kind == .customOpenAICompatible
            ? String(localized: "anotherService.title", defaultValue: "Another Service", bundle: .module)
            : model.draft.kind.settingsDisplayName
    }

    /// Says where the text goes before anything is entered.
    private var destination: String {
        guard let host = model.host else { return "" }
        return AIAssistantsModel.isThisDevice(host)
            ? OnDeviceAIPlatformLabel.transparencyLabel
            : String(localized: "Text is sent to \(host)", bundle: .module)
    }

    private var saveTitle: String {
        model.isNew ? String(localized: "Add and Use", bundle: .module) : String(localized: "Save", bundle: .module)
    }

    private static let keyTitle = String(localized: "API key", bundle: .module)
    private static let keyNote = String(localized: "Kept in the keychain on this device only.", bundle: .module)
    private static let modelTitle = String(localized: "Model", bundle: .module)
    private static let modelPrompt = String(localized: "Name of the model", bundle: .module)
    private static let nameTitle = String(localized: "Name", bundle: .module)
    private static let addressTitle = String(localized: "Address", bundle: .module)

    private static let removeTitle = String(localized: "Remove", bundle: .module).askingFirst

    /// What removing a provider means, for the question Brev asks first.
    static let removalMessage = String(
        localized: "Its key is deleted from the keychain. Accounts that use it are left without AI.", bundle: .module
    )

    private var keyPrompt: String {
        model.draft.canUseSavedAPIKey
            ? String(localized: "Saved. Enter a new key to replace it.", bundle: .module)
            : Self.keyTitle
    }

    // MARK: - Fields

    /// Only a service of one's own has no address to start with. A model server's may differ from the usual one.
    private var needsAddress: Bool {
        model.draft.kind == .customOpenAICompatible || model.draft.kind.isLocalServer
    }

    private var showsKey: Bool { model.draft.requiresAPIKey && !model.draft.kind.supportsOAuthSignIn }

    private var signInButton: some View {
        let title = model.draft.kind == .chatGPTOAuth
            ? String(localized: "Sign in with ChatGPT", bundle: .module)
            : String(localized: "Sign in with OpenRouter", bundle: .module)
        let signIn: () -> Void = { Task { await model.signIn() } }
        return HStack(spacing: BrevSpacing.sm) {
            Group {
                #if os(iOS)
                SettingsButton(title, action: signIn)
                #else
                BrevButton(verbatim: title, style: .secondary, action: signIn)
                #endif
            }
            .disabled(!model.canSignIn)
            if model.hasCredential {
                Label(String(localized: "Signed in", bundle: .module), systemImage: "checkmark")
                    .brevFont(.callout)
                    .foregroundStyle(theme.success.color)
            }
        }
    }

    @ViewBuilder
    private var getKeyButton: some View {
        if let website = model.draft.kind.consoleURL {
            SettingsButton(String(localized: "Get a Key", bundle: .module)) { openURL(website) }
        }
    }

    private var loadModelsButton: some View {
        SettingsButton(
            model.isLoadingModels
                ? String(localized: "Loading models…", bundle: .module)
                : String(localized: "Show Models", bundle: .module)
        ) {
            Task { await model.loadModels() }
        }
        .disabled(model.isLoadingModels || model.isWorking || (model.draft.requiresAPIKey && !model.hasCredential))
    }

    private var modelPicker: some View {
        Picker(String(localized: "Choose from the list", bundle: .module), selection: $model.draft.modelID) {
            if !model.models.contains(where: { $0.id == model.draft.modelID }) {
                Text("Choose from the list", bundle: .module).tag(model.draft.modelID)
            }
            ForEach(model.models) { Text(verbatim: $0.displayName).tag($0.id) }
        }
        .brevMenuPicker()
    }

    // MARK: - Actions

    private func save() {
        Task { if await model.save() { close() } }
    }

    private var removalQuestion: some ViewModifier {
        AIProviderRemovalQuestion(name: model.draft.displayName, isPresented: $isRemoving) {
            Task { if await model.remove() { close() } }
        }
    }
}

/// Asks before a provider and its key are removed.
struct AIProviderRemovalQuestion: ViewModifier {
    let name: String
    @Binding var isPresented: Bool
    let remove: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            String(localized: "Remove \(name) from Brev?", bundle: .module), isPresented: $isPresented, titleVisibility: .visible
        ) {
            Button(String(localized: "Remove", bundle: .module), role: .destructive, action: remove)
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: {
            Text(verbatim: AIProviderEditor.removalMessage)
        }
    }
}
