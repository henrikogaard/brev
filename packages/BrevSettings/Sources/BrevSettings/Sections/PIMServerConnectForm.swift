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

import BrevBackend
import BrevCalendar
import BrevDesign
import BrevThemes
import SwiftUI

/// Connects a calendar, contacts or tasks server through the settings model.
/// From an account the service and the address are already known.
struct PIMServerConnectForm: View {
    @Environment(\.dismiss) private var dismiss

    let account: BrevAccount?
    let kind: PIMSourceKind?
    let model: PIMSourceSettingsModel
    /// Whether it is a page on a navigation stack, not a sheet. Its back button leaves it.
    var isPushed = false
    @State private var isConnected = false

    var body: some View {
        PIMSourceConnectSheet(
            kind: kind,
            accountAddress: account?.emailAddress,
            isSubmitting: model.isConnecting,
            connectError: model.lastError,
            isPushed: isPushed
        ) { form in
            guard await model.connectDAV(form, linkedAccountID: account?.id) else { return }
            isConnected = true
            dismiss()
        }
        .onDisappear {
            // What the server answered belongs to the form that was given up.
            if !isConnected { model.dismissError() }
        }
    }
}

/// The form for a calendar, contacts or tasks server: its address, the sign-in
/// and whether Brev may edit. One field takes both an email address, which
/// finds the server by itself, and a server's own address.
struct PIMSourceConnectSheet: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    /// The service to connect, or `nil` to let the user choose.
    let kind: PIMSourceKind?
    /// The mail account the service belongs to. `nil` for a server of its own.
    let accountAddress: String?
    let isSubmitting: Bool
    /// The server's latest answer, shown once this form has been sent.
    let connectError: String?
    /// Whether it is a page on a navigation stack, not a sheet. Its back button leaves it.
    let isPushed: Bool
    let onSubmit: (PIMDAVConnectForm) async -> Void

    @State private var form: PIMDAVConnectForm
    @State private var hasSubmitted: Bool
    @State private var submission: Task<Void, Never>?
    @FocusState private var isAddressFocused: Bool

    init(
        kind: PIMSourceKind?,
        accountAddress: String?,
        isSubmitting: Bool,
        connectError: String?,
        isPushed: Bool = false,
        initialForm: PIMDAVConnectForm? = nil,
        /// Seeds the state after sending; only tests and previews pass true.
        hasSubmitted: Bool = false,
        onSubmit: @escaping (PIMDAVConnectForm) async -> Void
    ) {
        self.kind = kind
        self.accountAddress = accountAddress
        self.isSubmitting = isSubmitting
        self.connectError = connectError
        self.isPushed = isPushed
        self.onSubmit = onSubmit
        _form = State(initialValue: initialForm ?? PIMDAVConnectForm(
            kind: kind.map(PIMDAVConnectForm.SourceKind.init), accountAddress: accountAddress
        ))
        _hasSubmitted = State(initialValue: hasSubmitted)
    }

    private var title: String {
        switch kind {
        case .calendar: String(localized: "Connect Calendar", bundle: .module)
        case .contacts: String(localized: "Connect Contacts", bundle: .module)
        case .tasks: String(localized: "Connect Tasks", bundle: .module)
        case nil: String(localized: "Connect a Server", bundle: .module)
        }
    }

    private var address: Binding<String> {
        Binding(get: { form.address }, set: { form.enterAddress($0) })
    }

    private var addressTitle: String { String(localized: "Email or server address", bundle: .module) }

    private var addressPrompt: String { String(localized: "name@example.com", bundle: .module) }

    private var addressNote: String {
        form.endpointMode == .discover
            ? String(localized: "Brev finds the server from your email address.", bundle: .module)
            : String(localized: "Brev connects to this server.", bundle: .module)
    }

    /// Said under the field once the user has moved on, not while typing.
    private var addressProblem: String? {
        guard !isAddressFocused, !form.address.isEmpty else { return nil }
        return form.issues.first(where: \.isAboutAddress)?.message
    }

    private var savingNote: String {
        PIMSourceSetupCopy.syncConsent + " "
            + String(localized: "Your password is kept in the keychain.", bundle: .module)
    }

    private var failure: String? { hasSubmitted && !isSubmitting ? connectError : nil }

    private var canSubmit: Bool { !isSubmitting && submission == nil && form.isValid }

    private func submit() {
        guard canSubmit else { return }
        hasSubmitted = true
        submission = Task {
            defer { submission = nil }
            await onSubmit(form)
        }
    }

    // MARK: - Body

    #if os(macOS)
    var body: some View {
        BrevDialog(title, subtitle: accountAddress, systemImage: kind?.serviceSymbolName ?? "server.rack") {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                if let failure {
                    BrevInlineStatus(message: failure, tone: .danger, lineLimit: nil)
                }
                if kind == nil {
                    BrevFormField(String(localized: "What to connect", bundle: .module)) { kindPicker }
                }
                BrevFormField(addressTitle, note: addressNote, problem: addressProblem) {
                    BrevTextField(addressTitle, text: address, prompt: addressPrompt)
                        .autocorrectionDisabled()
                        .focused($isAddressFocused)
                }
                PIMCredentialFields(form: $form)
                if kind == nil {
                    BrevFormField(String(localized: "Name (optional)", bundle: .module)) {
                        BrevTextField(
                            String(localized: "Name (optional)", bundle: .module),
                            text: $form.displayName,
                            prompt: String(localized: "For example Nextcloud", bundle: .module)
                        )
                    }
                }
                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    Toggle(isOn: $form.allowEditing) {
                        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                            Text("Allow editing", bundle: .module)
                                .brevFont(.body)
                                .foregroundStyle(theme.textPrimary.color)
                            note(PIMSourceSetupCopy.editingConsent)
                        }
                    }
                    .toggleStyle(.checkbox)
                    note(savingNote)
                }
            }
            .disabled(isSubmitting)
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: String(localized: "Connect", bundle: .module),
                canConfirm: canSubmit,
                onCancel: { dismiss() },
                onConfirm: submit
            ) {
                if isSubmitting {
                    ProgressView().controlSize(.small)
                    Text("Connecting…", bundle: .module)
                        .brevFont(.body)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
        }
        .brevDialogSize(width: 440, maxHeight: 700)
        .onDisappear { submission?.cancel() }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .brevFont(.caption)
            .foregroundStyle(theme.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
    }
    #else
    var body: some View {
        if isPushed {
            page
        } else {
            NavigationStack {
                page.toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                    }
                }
            }
        }
    }

    private var page: some View {
        Form {
            Group {
                if let failure {
                    Section {
                        BrevInlineStatus(message: failure, tone: .danger, lineLimit: nil)
                            .brevInlineStatusPlacement(.row)
                    }
                }
                if kind == nil {
                    Section { kindPicker }
                }
                Section {
                    TextField(
                        addressTitle, text: address,
                        prompt: Text(verbatim: addressPrompt).foregroundStyle(theme.placeholderText.color)
                    )
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($isAddressFocused)
                } header: {
                    heading(addressTitle)
                } footer: {
                    footnote(addressProblem ?? addressNote, isProblem: addressProblem != nil)
                }
                Section {
                    PIMCredentialFields(form: $form)
                } header: {
                    heading(String(localized: "Sign In", bundle: .module))
                } footer: {
                    footnote(PIMCredentialFields.note)
                }
                if kind == nil {
                    Section {
                        TextField(
                            String(localized: "Name (optional)", bundle: .module), text: $form.displayName,
                            prompt: Text("For example Nextcloud", bundle: .module)
                                .foregroundStyle(theme.placeholderText.color)
                        )
                    } header: {
                        heading(String(localized: "Name (optional)", bundle: .module))
                    }
                }
                Section {
                    Toggle(String(localized: "Allow editing", bundle: .module), isOn: $form.allowEditing)
                        .tint(theme.accent.color)
                } footer: {
                    footnote(PIMSourceSetupCopy.editingConsent + " " + savingNote)
                }
            }
            .brevFont(.body)
            .foregroundStyle(theme.textPrimary.color)
            .listRowBackground(theme.bgPrimary.color)
            .listRowSeparatorTint(theme.separator.color)
            .disabled(isSubmitting)
        }
        .settingsFormChrome()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isSubmitting {
                    ProgressView()
                } else {
                    Button(String(localized: "Connect", bundle: .module), action: submit)
                        .disabled(!canSubmit)
                }
            }
        }
        .onDisappear { submission?.cancel() }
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

    private var kindPicker: some View {
        BrevSegmentedControl(
            String(localized: "What to connect", bundle: .module), selection: $form.kind,
            segments: PIMDAVConnectForm.SourceKind.allCases.map { .init($0.sourceKind.serviceTitle, value: $0) },
            expands: true
        )
    }
}

/// Username and password for a calendar or contacts server, or an access token
/// for the few that use one.
struct PIMCredentialFields: View {
    @Environment(\.brevTheme) private var theme
    @Binding var form: PIMDAVConnectForm

    /// Why a correct website password can be refused.
    static let note = String(
        localized: "Some providers want an app password, which you create on their website.",
        bundle: .module
    )

    private var usernameTitle: String { String(localized: "Username", bundle: .module) }
    private var usernamePrompt: String { String(localized: "Usually your email address", bundle: .module) }
    private var passwordTitle: String { String(localized: "Password", bundle: .module) }
    private var tokenTitle: String { String(localized: "Access token", bundle: .module) }

    private var otherModeTitle: String {
        form.credentialMode == .appPassword
            ? String(localized: "Use an access token instead", bundle: .module)
            : String(localized: "Use a password instead", bundle: .module)
    }

    private func switchMode() {
        form.credentialMode = form.credentialMode == .appPassword ? .bearerToken : .appPassword
    }

    #if os(macOS)
    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.lg) {
            switch form.credentialMode {
            case .appPassword:
                BrevFormField(usernameTitle) {
                    BrevTextField(usernameTitle, text: $form.username, prompt: usernamePrompt)
                        .textContentType(.username)
                        .autocorrectionDisabled()
                }
                BrevFormField(passwordTitle, note: Self.note) {
                    BrevTextField(passwordTitle, text: $form.password, prompt: "", isSecure: true)
                }
            case .bearerToken:
                BrevFormField(tokenTitle) {
                    BrevTextField(tokenTitle, text: $form.bearerToken, prompt: "", isSecure: true)
                }
            }
            Button(otherModeTitle, action: switchMode)
                .brevPlainButtonStyle()
                .brevFont(.footnote)
                .foregroundStyle(theme.semanticAccent.color)
        }
    }
    #else
    var body: some View {
        switch form.credentialMode {
        case .appPassword:
            TextField(
                usernameTitle, text: $form.username,
                prompt: Text(verbatim: usernameTitle).foregroundStyle(theme.placeholderText.color)
            )
            .textContentType(.username)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            SecureField(
                passwordTitle, text: $form.password,
                prompt: Text(verbatim: passwordTitle).foregroundStyle(theme.placeholderText.color)
            )
        case .bearerToken:
            SecureField(
                tokenTitle, text: $form.bearerToken,
                prompt: Text(verbatim: tokenTitle).foregroundStyle(theme.placeholderText.color)
            )
        }
        Button(otherModeTitle, action: switchMode)
            .foregroundStyle(theme.semanticAccent.color)
    }
    #endif
}
