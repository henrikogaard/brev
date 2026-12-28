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
import SwiftUI

/// Adds a provider: first which one, then what it needs.
struct AIProviderSetupPage: View {
    let model: AIProviderPanelModel
    let onDone: () -> Void
    @State private var kind: AIProviderKind?

    var body: some View {
        #if os(macOS)
        if kind == nil {
            AIProviderChooser { chosen in
                model.beginAdding(chosen)
                kind = chosen
            } onClose: { onDone() }
        } else {
            AIProviderForm(model: model, onBack: { kind = nil }, onDone: onDone)
        }
        #else
        AIProviderChooser { chosen in
            model.beginAdding(chosen)
            kind = chosen
        }
        .navigationDestination(item: $kind) { _ in
            AIProviderForm(model: model, onDone: onDone)
        }
        #endif
    }
}

/// Changes a provider that has been added before.
struct AIProviderEditPage: View {
    let providerID: AIProviderID
    let model: AIProviderPanelModel
    let onDone: () -> Void
    @State private var isLoaded = false

    var body: some View {
        AIProviderForm(model: model, onDone: onDone)
            // Until the provider is read, the form still holds the last one.
            .opacity(isLoaded ? 1 : 0)
            .task {
                await model.beginEditing(providerID)
                isLoaded = true
            }
    }
}

// MARK: - Which one

/// The providers to choose from, sorted by what the user needs to have.
private struct AIProviderChooser: View {
    @Environment(\.brevTheme) private var theme

    let onChoose: (AIProviderKind) -> Void
    #if os(macOS)
    let onClose: () -> Void
    #endif

    private var title: String { String(localized: "Add a provider", bundle: .module) }

    #if os(macOS)
    var body: some View {
        BrevDialog(title, systemImage: "sparkles", onClose: onClose) {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                ForEach(AIProviderSetupGroup.allCases) { group in
                    let kinds = group.offeredKinds
                    let shape = RoundedRectangle(cornerRadius: BrevRadius.lg, style: .continuous)
                    VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                        Text(verbatim: group.title)
                            .brevFont(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.textSecondary.color)
                            .accessibilityAddTraits(.isHeader)
                        VStack(spacing: 0) {
                            ForEach(kinds, id: \.self) { kind in
                                if kind != kinds.first { BrevDivider() }
                                Button { onChoose(kind) } label: { row(kind) }
                                    .buttonStyle(.plain)
                            }
                        }
                        .background(shape.fill(theme.bgSecondary.color))
                        .overlay { shape.strokeBorder(theme.border.color, lineWidth: 1) }
                    }
                }
            }
        }
        .brevDialogSize(width: 440, maxHeight: 700)
    }

    private func row(_ kind: AIProviderKind) -> some View {
        HStack(spacing: BrevSpacing.sm) {
            Text(verbatim: kind.settingsTitle)
                .brevFont(.body, desktopSize: 14)
                .foregroundStyle(theme.textPrimary.color)
            Spacer(minLength: BrevSpacing.sm)
            Text(verbatim: kind.offerNote)
                .settingsListDetail()
                .foregroundStyle(theme.textSecondary.color)
            Image(systemName: "chevron.right")
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
    #else
    var body: some View {
        Form {
            ForEach(AIProviderSetupGroup.allCases) { group in
                Section {
                    ForEach(group.offeredKinds, id: \.self) { kind in
                        Button { onChoose(kind) } label: {
                            HStack(spacing: BrevSpacing.sm) {
                                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                                    Text(verbatim: kind.settingsTitle)
                                        .foregroundStyle(theme.textPrimary.color)
                                    if !kind.offerNote.isEmpty {
                                        Text(verbatim: kind.offerNote)
                                            .brevFont(.footnote)
                                            .foregroundStyle(theme.textSecondary.color)
                                    }
                                }
                                Spacer(minLength: BrevSpacing.sm)
                                Image(systemName: "chevron.forward")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(theme.textTertiary.color)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                } header: {
                    Text(verbatim: group.title)
                        .textCase(nil)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .listRowBackground(theme.bgPrimary.color)
                .listRowSeparatorTint(theme.separator.color)
            }
        }
        .brevFont(.body)
        .settingsFormChrome()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
    #endif
}

// MARK: - What it needs

/// Everything a provider needs: a sign-in or a key, the model, and its address
/// when it is not a well-known service.
struct AIProviderForm: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.openURL) private var openURL

    @Bindable var model: AIProviderPanelModel
    #if os(macOS)
    /// Returns to the list of providers. `nil` when the form was opened directly.
    var onBack: (() -> Void)?
    #endif
    let onDone: () -> Void

    @State private var showsMore = false
    @State private var isConfirmingRemoval = false

    private var kind: AIProviderKind { model.draft.kind }
    /// A server of the user's own has no known address.
    private var asksForAddress: Bool { kind.isLocalServer || kind == .customOpenAICompatible }

    private var nameTitle: String { String(localized: "Name", bundle: .module) }
    private var addressTitle: String { String(localized: "Address", bundle: .module) }
    private var modelTitle: String { String(localized: "Model", bundle: .module) }
    private var keyTitle: String { String(localized: "API key", bundle: .module) }
    private var moreTitle: String { String(localized: "More options", bundle: .module) }
    private var saveTitle: String {
        model.isNewProvider ? String(localized: "Add", bundle: .module) : String(localized: "Save", bundle: .module)
    }

    private var addressProblem: String? {
        guard !model.endpoint.isEmpty else { return nil }
        return model.draft.transportWarning
            ?? (model.draft.validationIssues.contains(.httpEndpointRequired)
                ? AIProviderConfigurationValidationIssue.httpEndpointRequired.message : nil)
    }

    private var addressNote: String? {
        #if os(iOS)
        kind.isLocalServer
            ? String(
                localized: "On iPhone and iPad, localhost is the device itself. A server on another computer needs an HTTPS address.",
                bundle: .module
            )
            : nil
        #else
        nil
        #endif
    }

    private var keyPrompt: String {
        model.draft.canUseSavedAPIKey ? String(localized: "Saved in Keychain.", bundle: .module) : ""
    }

    private var keyNote: String { String(localized: "Kept in Keychain on this device.", bundle: .module) }

    /// A key belongs to one address and is never sent to another.
    private var keyProblem: String? {
        guard model.draft.hasSavedAPIKey, !model.hasCredential else { return nil }
        return String(localized: "The address has changed, so enter the key again.", bundle: .module)
    }

    private var signInNote: String {
        if model.draft.canUsePendingAPIKey {
            return model.isNewProvider
                ? String(localized: "Signed in. Press Add to finish.", bundle: .module)
                : String(localized: "Signed in. Press Save to finish.", bundle: .module)
        }
        if model.draft.canUseSavedAPIKey { return String(localized: "Signed in.", bundle: .module) }
        if !model.canSignIn { return ChatGPTOAuthFlowError.missingClientID.errorDescription ?? "" }
        return String(localized: "Opens the provider’s own page. Brev never sees your password.", bundle: .module)
    }

    private var signInTitle: String {
        model.hasCredential
            ? String(localized: "signInAgain.action", bundle: .module)
            : String(localized: "Sign in with \(kind.settingsTitle)", bundle: .module)
    }

    private func signIn() { Task { await model.signIn() } }

    private func loadModels() { Task { await model.loadModels() } }

    private func save() {
        Task { if await model.save() { finish() } }
    }

    private func remove() {
        Task { if await model.delete() { finish() } }
    }

    private func finish() {
        model.endEditing()
        onDone()
    }

    private var removalQuestion: String {
        String(localized: "Remove \(model.draft.displayName) from Brev?", bundle: .module)
    }

    // MARK: - Body

    #if os(macOS)
    var body: some View {
        BrevDialog(kind.settingsTitle, subtitle: model.draft.destinationNote, systemImage: "sparkles") {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                if let status = model.formStatus {
                    BrevInlineStatus(message: status.message, tone: status.tone, lineLimit: nil)
                }
                if kind.supportsOAuthSignIn { signInField }
                if kind == .customOpenAICompatible { nameField }
                if asksForAddress { addressField }
                if model.draft.requiresAPIKey, !kind.supportsOAuthSignIn { keyField }
                modelField
                SettingsDisclosureRow(title: moreTitle, isExpanded: $showsMore)
                if showsMore {
                    if kind == .openRouter { keyField }
                    if kind != .customOpenAICompatible { nameField }
                    if !asksForAddress { addressField }
                    BrevButton(
                        verbatim: String(localized: "Use the standard address and model", bundle: .module),
                        style: .secondary, size: .compact, action: model.restoreDefaults
                    )
                }
            }
            .disabled(model.isWorking)
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: saveTitle,
                canConfirm: model.canSave,
                onCancel: finish,
                onConfirm: save
            ) {
                if !model.isNewProvider {
                    BrevButton(
                        verbatim: String(localized: "removeSource.menu", bundle: .module),
                        style: .destructive, size: .compact
                    ) { isConfirmingRemoval = true }
                        .settingsConfirmation(
                            removalQuestion,
                            confirm: String(localized: "Remove", bundle: .module),
                            isPresented: $isConfirmingRemoval,
                            action: remove
                        )
                } else if let onBack {
                    BrevButton(verbatim: String(localized: "Back", bundle: .module), style: .secondary, action: onBack)
                }
                if model.isWorking { ProgressView().controlSize(.small) }
            }
        }
        .brevDialogSize(width: 440, maxHeight: 700)
        .task(id: model.draft.id) { await model.loadModelsOnThisMac() }
        .onDisappear(perform: model.endEditing)
    }

    private var signInField: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            BrevButton(verbatim: signInTitle, style: model.hasCredential ? .secondary : .primary, action: signIn)
                .disabled(!model.canSignIn)
            Text(verbatim: signInNote)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var keyField: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            BrevFormField(keyTitle, note: keyNote, problem: keyProblem) {
                BrevTextField(keyTitle, text: $model.apiKey, prompt: keyPrompt, isSecure: true)
            }
            if let page = kind.consoleURL {
                Button(String(localized: "Get a Key…", bundle: .module)) { openURL(page) }
                    .brevPlainButtonStyle()
                    .brevFont(.footnote)
                    .foregroundStyle(theme.semanticAccent.color)
            }
        }
    }

    private var nameField: some View {
        BrevFormField(nameTitle) {
            BrevTextField(nameTitle, text: $model.draft.displayName, prompt: kind.settingsDisplayName)
        }
    }

    private var addressField: some View {
        BrevFormField(addressTitle, note: addressNote, problem: addressProblem) {
            BrevTextField(addressTitle, text: $model.endpoint, prompt: kind.defaultEndpointPrompt)
                .autocorrectionDisabled()
        }
    }

    private var modelField: some View {
        BrevFormField(modelTitle) {
            HStack(spacing: BrevSpacing.sm) {
                BrevTextField(modelTitle, text: $model.draft.modelID, prompt: kind.modelPrompt)
                    .autocorrectionDisabled()
                if kind.supportsModelDiscovery { modelMenu }
            }
        }
    }

    @ViewBuilder
    private var modelMenu: some View {
        if model.isLoadingModels {
            ProgressView().controlSize(.small)
        } else if model.discoveredModels.isEmpty {
            BrevButton(
                verbatim: String(localized: "Show Models", bundle: .module), style: .secondary, action: loadModels
            )
            .disabled(!model.hasCredential)
        } else {
            Picker(modelTitle, selection: $model.draft.modelID) { modelOptions }
                .labelsHidden()
                .fixedSize()
        }
    }
    #else
    var body: some View {
        Form {
            Group {
                if let status = model.formStatus {
                    Section {
                        BrevInlineStatus(message: status.message, tone: status.tone, lineLimit: nil)
                            .brevInlineStatusPlacement(.row)
                    }
                }
                if kind.supportsOAuthSignIn { signInSection }
                if asksForAddress { addressSection }
                if model.draft.requiresAPIKey, !kind.supportsOAuthSignIn { keySection }
                modelSection
                Section {
                    DisclosureGroup(moreTitle, isExpanded: $showsMore) {
                        if kind == .openRouter { keyInput }
                        LabeledContent(nameTitle) { nameInput }
                        if !asksForAddress { LabeledContent(addressTitle) { addressInput } }
                        Button(
                            String(localized: "Use the standard address and model", bundle: .module),
                            action: model.restoreDefaults
                        )
                        .foregroundStyle(theme.semanticAccent.color)
                    }
                } footer: {
                    footnote(model.draft.destinationNote)
                }
                if !model.isNewProvider {
                    Section {
                        Button(String(localized: "removeSource.menu", bundle: .module), role: .destructive) {
                            isConfirmingRemoval = true
                        }
                        .foregroundStyle(theme.danger.color)
                        .settingsConfirmation(
                            removalQuestion,
                            confirm: String(localized: "Remove", bundle: .module),
                            isPresented: $isConfirmingRemoval,
                            action: remove
                        )
                    }
                }
            }
            .brevFont(.body)
            .foregroundStyle(theme.textPrimary.color)
            .listRowBackground(theme.bgPrimary.color)
            .listRowSeparatorTint(theme.separator.color)
            .disabled(model.isWorking)
        }
        .settingsFormChrome()
        .navigationTitle(kind.settingsTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if model.isWorking {
                    ProgressView()
                } else {
                    Button(saveTitle, action: save)
                        .disabled(!model.canSave)
                }
            }
        }
        .onDisappear(perform: model.endEditing)
    }

    private var signInSection: some View {
        Section {
            Button(signInTitle, action: signIn)
                .foregroundStyle((model.canSignIn ? theme.semanticAccent : theme.textSecondary).color)
                .disabled(!model.canSignIn)
        } footer: {
            footnote(signInNote)
        }
    }

    private var keySection: some View {
        Section {
            keyInput
            if let page = kind.consoleURL {
                Button(String(localized: "Get a Key…", bundle: .module)) { openURL(page) }
                    .foregroundStyle(theme.semanticAccent.color)
            }
        } header: {
            heading(keyTitle)
        } footer: {
            footnote(keyProblem ?? keyNote, isProblem: keyProblem != nil)
        }
    }

    private var keyInput: some View {
        SecureField(keyTitle, text: $model.apiKey, prompt: prompt(keyPrompt.isEmpty ? keyTitle : keyPrompt))
    }

    private var nameInput: some View {
        TextField(nameTitle, text: $model.draft.displayName, prompt: prompt(kind.settingsDisplayName))
            .multilineTextAlignment(.trailing)
    }

    private var addressInput: some View {
        TextField(addressTitle, text: $model.endpoint, prompt: prompt(kind.defaultEndpointPrompt))
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    private var addressSection: some View {
        Section {
            addressInput
        } header: {
            heading(addressTitle)
        } footer: {
            if let line = addressProblem ?? addressNote { footnote(line, isProblem: addressProblem != nil) }
        }
    }

    private var modelSection: some View {
        Section {
            TextField(modelTitle, text: $model.draft.modelID, prompt: prompt(kind.modelPrompt))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if kind.supportsModelDiscovery {
                if model.isLoadingModels {
                    ProgressView()
                } else if model.discoveredModels.isEmpty {
                    Button(String(localized: "Show Models", bundle: .module), action: loadModels)
                        .foregroundStyle((model.hasCredential ? theme.semanticAccent : theme.textSecondary).color)
                        .disabled(!model.hasCredential)
                } else {
                    Picker(String(localized: "Choose a model", bundle: .module), selection: $model.draft.modelID) {
                        modelOptions
                    }
                    .pickerStyle(.navigationLink)
                }
            }
        } header: {
            heading(modelTitle)
        }
    }

    private func prompt(_ text: String) -> Text {
        Text(verbatim: text).foregroundStyle(theme.placeholderText.color)
    }

    private func heading(_ text: String) -> some View {
        Text(verbatim: text)
            .textCase(nil)
            .brevFont(.footnote)
            .foregroundStyle(theme.textSecondary.color)
    }

    private func footnote(_ text: String, isProblem: Bool = false) -> some View {
        Text(verbatim: text)
            .brevFont(.footnote)
            .foregroundStyle((isProblem ? theme.danger : theme.textSecondary).color)
    }
    #endif

    @ViewBuilder
    private var modelOptions: some View {
        ForEach(model.discoveredModels) { found in
            Text(verbatim: found.displayName).tag(found.id)
        }
        // The model in use may be one the provider no longer lists.
        if !model.discoveredModels.contains(where: { $0.id == model.draft.modelID }) {
            Text(verbatim: model.draft.modelID).tag(model.draft.modelID)
        }
    }
}
