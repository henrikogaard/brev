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
import BrevDesign
import BrevThemes
import SwiftUI

/// Account setup surface for connecting a native RFC 8620 / RFC 8621 JMAP mailbox
/// (such as Fastmail, Stalwart, or Cyrus) with Keychain-only API token storage.
///
/// Opened on its own, or as the JMAP half of the server step in
/// ``IMAPAccountSetupSheet``.
public struct JMAPAccountSetupView: View {
    @Environment(\.brevTheme) private var theme
    @Bindable private var session: AppSession

    @State private var selectedPreset: JMAPServerPreset
    @State private var sessionURLString: String
    @State private var ownEmailAddress: String
    @State private var displayName: String
    @State private var bearerToken: String
    @State private var localErrorMessage: String?
    /// Set at once, so a second Return before the sign-in shows can't send the form again.
    @State private var isAddingAccount = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case server, email, token, displayName }

    private let onClose: () -> Void
    private let isReauthentication: Bool
    /// The address typed in the surrounding setup, kept when switching protocol.
    private let sharedEmailAddress: Binding<String>?
    private let protocolChoice: Binding<MailAccountSetupSheet.ProtocolChoice>?
    private let back: (() -> Void)?

    /// Creates a JMAP account setup view.
    ///
    /// - Parameters:
    ///   - session: Active `AppSession` owning the JMAP setup coordinator.
    ///   - initialPreset: Default provider preset (`.fastmail` by default).
    ///   - initialEmailAddress: Optional email prefill (non-empty enters token-update mode).
    ///   - initialSessionURL: Optional custom session URL override.
    ///   - onClose: Invoked when the user cancels or completes setup.
    public init(
        session: AppSession,
        initialPreset: JMAPServerPreset = .fastmail,
        initialEmailAddress: String = "",
        initialSessionURL: String? = nil,
        onClose: @escaping () -> Void
    ) {
        self.session = session
        _selectedPreset = State(initialValue: initialPreset)
        _sessionURLString = State(
            initialValue: initialSessionURL ?? initialPreset.defaultSessionURLString
        )
        _ownEmailAddress = State(initialValue: initialEmailAddress)
        _displayName = State(initialValue: "")
        _bearerToken = State(initialValue: "")
        self.onClose = onClose
        sharedEmailAddress = nil
        protocolChoice = nil
        back = nil
        isReauthentication = !initialEmailAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Creates the JMAP half of the server step.
    /// - Parameters:
    ///   - session: Active `AppSession` owning the JMAP setup coordinator.
    ///   - emailAddress: The address typed so far.
    ///   - protocolChoice: Switches back to IMAP. `nil` where JMAP is the only way.
    ///   - back: Goes to the step before the server step.
    ///   - onClose: Invoked when the user cancels or completes setup.
    init(
        session: AppSession,
        emailAddress: Binding<String>,
        protocolChoice: Binding<MailAccountSetupSheet.ProtocolChoice>?,
        back: (() -> Void)?,
        onClose: @escaping () -> Void
    ) {
        self.session = session
        // Fastmail also hosts other domains, so only an address at another known
        // provider starts on the empty server address.
        let preset: JMAPServerPreset = IMAPAccountSetupPresentation
            .usesProviderSignIn(emailAddress: emailAddress.wrappedValue) ? .custom : .fastmail
        _selectedPreset = State(initialValue: preset)
        _sessionURLString = State(initialValue: preset.defaultSessionURLString)
        _ownEmailAddress = State(initialValue: "")
        _displayName = State(initialValue: "")
        _bearerToken = State(initialValue: "")
        self.onClose = onClose
        sharedEmailAddress = emailAddress
        self.protocolChoice = protocolChoice
        self.back = back
        isReauthentication = false
    }

    public var body: some View {
        #if os(iOS)
        // Inside the setup's own navigation stack when it is one of its steps.
        if sharedEmailAddress == nil {
            NavigationStack { page }
        } else {
            page
        }
        #else
        page
        #endif
    }

    private var page: some View {
        AccountSetupPage(
            mark: protocolChoice == nil ? .mail : nil,
            title: title,
            detail: isReauthentication ? emailAddress.wrappedValue : subtitle,
            length: protocolChoice == nil ? .short : .long,
            back: back,
            cancel: onClose
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                if let protocolChoice {
                    AccountSetupProtocolPicker(selection: protocolChoice)
                        .padding(.bottom, BrevSpacing.sm)
                }
                AccountSetupMenuField(
                    String(localized: "Mail service", bundle: .module),
                    selection: Binding(get: { selectedPreset }, set: selectPreset)
                ) {
                    Text("Fastmail", bundle: .module).tag(JMAPServerPreset.fastmail)
                    Text("Other server", bundle: .module).tag(JMAPServerPreset.custom)
                }
                if selectedPreset == .custom {
                    serverField
                }
                if !isReauthentication {
                    emailField
                }
                tokenField
                if !isReauthentication {
                    nameField
                }
            }
        } actions: {
            if let localErrorMessage {
                BrevInlineStatus(message: localErrorMessage, tone: .danger, lineLimit: nil)
            }
            BrevButton(verbatim: confirmTitle, expands: true) {
                connectAccount()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!canSubmit)
        } notes: {
            AccountSetupNote(
                String(
                    localized: "The token stays in the keychain and is only sent to your mail server.",
                    bundle: .module
                ),
                systemImage: "lock"
            )
        }
        .onAppear {
            // Why this account has to sign in again. A failure in another
            // account says nothing about a new one.
            if isReauthentication { localErrorMessage = session.signInError }
        }
        .onChange(of: session.signInError) { _, error in
            if let error {
                localErrorMessage = error
            }
        }
    }

    // MARK: - Fields

    private var serverField: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            AccountSetupField(
                String(localized: "Server address", bundle: .module),
                text: $sessionURLString,
                prompt: "https://mail.example.org/.well-known/jmap"
            )
            .focused($focusedField, equals: .server)
            .submitLabel(.next)
            .onSubmit { focusedField = isReauthentication ? .token : .email }
            #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .autocorrectionDisabled()
            #endif
            hint(String(localized: "A web address with HTTPS, or only the domain.", bundle: .module))
        }
    }

    private var emailField: some View {
        AccountSetupField(
            String(localized: "Email address", bundle: .module),
            text: emailAddress,
            prompt: selectedPreset == .fastmail ? "name@fastmail.com" : "name@example.org"
        )
        .focused($focusedField, equals: .email)
        .submitLabel(.next)
        .onSubmit { focusedField = .token }
        #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.emailAddress)
            .textContentType(.username)
            .autocorrectionDisabled()
        #endif
    }

    private var tokenField: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            AccountSetupField(
                String(localized: "API token", bundle: .module),
                text: $bearerToken,
                prompt: "",
                isSecure: true
            )
            .focused($focusedField, equals: .token)
            .submitLabel(.go)
            .onSubmit { if canSubmit { connectAccount() } }
            #if os(iOS)
                .textContentType(.password)
            #endif
            hint(
                String(
                    localized: "Create an API token with access to mail in your provider's settings.",
                    bundle: .module
                )
            )
        }
    }

    private var nameField: some View {
        AccountSetupField(
            String(localized: "Display name (optional)", bundle: .module),
            text: $displayName,
            prompt: String(localized: "Name shown on the account", bundle: .module)
        )
        .focused($focusedField, equals: .displayName)
        .submitLabel(.done)
    }

    private func hint(_ text: String) -> some View {
        Text(verbatim: text)
            .brevFont(.footnote)
            .foregroundStyle(theme.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Texts

    private var title: String {
        if isReauthentication {
            String(localized: "Update the API token", bundle: .module)
        } else if protocolChoice != nil {
            String(localized: "Server settings", bundle: .module)
        } else {
            String(localized: "Add mail account", bundle: .module)
        }
    }

    private var subtitle: String {
        protocolChoice == nil
            ? String(localized: "For Fastmail, Stalwart, Cyrus, or any JMAP server.", bundle: .module)
            : IMAPAccountSetupPresentation.serverStepSubtitle
    }

    private var confirmTitle: String {
        switch (isReauthentication, session.isSigningIn) {
        case (false, false): String(localized: "Add Account", bundle: .module)
        case (false, true): String(localized: "Adding…", bundle: .module)
        case (true, false): String(localized: "Update Token", bundle: .module)
        case (true, true): String(localized: "Updating…", bundle: .module)
        }
    }

    // MARK: - Rules and actions

    private var emailAddress: Binding<String> {
        sharedEmailAddress ?? $ownEmailAddress
    }

    private var canSubmit: Bool {
        let email = emailAddress.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = sessionURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        // A malformed server address is explained when the button is pressed,
        // not while it is being typed.
        // Return in the token field also sends the form, so the rule is not only the button's.
        return email.contains("@") && !token.isEmpty && !url.isEmpty && !isAddingAccount && !session.isSigningIn
    }

    private func selectPreset(_ preset: JMAPServerPreset) {
        selectedPreset = preset
        localErrorMessage = nil
        switch preset {
        case .fastmail:
            sessionURLString = preset.defaultSessionURLString
        case .custom:
            if sessionURLString == JMAPServerPreset.fastmail.defaultSessionURLString {
                sessionURLString = ""
            }
        }
    }

    private func connectAccount() {
        localErrorMessage = nil
        let trimmedURL = sessionURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try JMAPSetupURLValidator.discoveryURL(from: trimmedURL)
        } catch {
            localErrorMessage = error.localizedDescription
            focusedField = .server
            return
        }
        let request = JMAPAccountSetupRequest(
            emailAddress: emailAddress.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines),
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            sessionURLString: trimmedURL,
            bearerToken: bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        isAddingAccount = true
        Task { @MainActor in
            defer { isAddingAccount = false }
            await session.signIn(with: request)
            if session.signInError == nil, session.backend != nil {
                onClose()
            }
        }
    }
}
