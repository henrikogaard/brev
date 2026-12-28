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

/// Adds a mail account, or repairs the sign-in of one, step by step: provider,
/// address, password and, when they are needed, the server details.
///
/// The steps share one ``AccountSetupPage``. iOS pushes them on a navigation
/// stack. macOS swaps them in the same sheet.
public struct IMAPAccountSetupSheet: View {
    typealias Step = IMAPAccountSetupPresentation.Step

    @Environment(\.brevTheme) private var theme
    @Bindable private var session: AppSession

    @State private var path: [Step] = []
    @State private var emailAddress = ""
    @State private var displayName = ""
    /// The name the last lookup filled in, replaced when another one is found.
    @State private var suggestedName = ""
    @State private var password = ""
    @State private var discovery: MailAccountDiscoveryResult?
    @State private var setupPath: IMAPAccountSetupPresentation.SetupPath = .undiscovered
    @State private var incomingHost = ""
    @State private var incomingPort = "993"
    @State private var incomingTLSMode = MailServerTLSMode.implicit
    @State private var incomingAuthentication = MailServerAuthentication.password
    @State private var incomingUsernameTemplate = "%EMAILADDRESS%"
    @State private var outgoingHost = ""
    @State private var outgoingPort = "587"
    @State private var outgoingTLSMode = MailServerTLSMode.startTLS
    @State private var outgoingAuthentication = MailServerAuthentication.password
    @State private var outgoingUsernameTemplate = "%EMAILADDRESS%"
    @State private var isManageSieveEnabled = false
    @State private var manageSieveHost = ""
    @State private var manageSievePort = "4190"
    @State private var manageSieveTLSMode = MailServerTLSMode.implicit
    @State private var isDiscovering = false
    @State private var isTestingConnection = false
    /// Set at once, so a second Return before the sign-in shows can't send the form again.
    @State private var isAddingAccount = false
    @State private var localStatus: SetupStatus?
    @State private var hasRunReauthDiscovery = false
    @State private var serverProtocol: MailAccountSetupSheet.ProtocolChoice
    @State private var oauthSignInTask: Task<Void, Never>?
    @State private var nextOAuthSignInTaskRequestID = 0
    @State private var activeOAuthSignInTaskRequest: AuthenticationTaskRequest?
    @FocusState private var focusedField: Field?

    /// The address and the password also appear on the server step, which can be
    /// on screen together with the step under it while iOS slides it in.
    private enum Field: Hashable { case email, password, displayName, serverEmail, serverPassword }

    private let onClose: () -> Void
    private let oauthConfiguration: OAuthClientConfiguration
    /// When non-empty, this sheet is updating credentials for an existing account.
    private let isReauthentication: Bool
    private let root: Step

    /// Creates the sheet at the address step, or at the password step for an
    /// account that has to sign in again.
    /// - Parameters:
    ///   - session: Owns the lookup and the sign-in.
    ///   - initialEmailAddress: The account to repair. Empty adds a new account.
    ///   - oauthConfiguration: Tells whether Google and Microsoft can be used.
    ///   - onClose: Runs when the setup is cancelled or done.
    public init(
        session: AppSession,
        initialEmailAddress: String = "",
        oauthConfiguration: OAuthClientConfiguration = .shared,
        onClose: @escaping () -> Void
    ) {
        self.init(
            session: session,
            initialEmailAddress: initialEmailAddress,
            oauthConfiguration: oauthConfiguration,
            root: .address,
            onClose: onClose
        )
    }

    /// Creates the sheet at a given step.
    init(
        session: AppSession,
        initialEmailAddress: String = "",
        oauthConfiguration: OAuthClientConfiguration = .shared,
        root: Step,
        initialProtocol: MailAccountSetupSheet.ProtocolChoice = .imapSMTP,
        onClose: @escaping () -> Void
    ) {
        self.session = session
        _emailAddress = State(initialValue: initialEmailAddress)
        _serverProtocol = State(initialValue: initialProtocol)
        self.oauthConfiguration = oauthConfiguration
        self.onClose = onClose
        let repairs = !initialEmailAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        isReauthentication = repairs
        self.root = repairs ? .signIn : root
    }

    public var body: some View {
        flow
            .task {
                // Re-auth only: one-shot discover for the known failed address.
                guard isReauthentication, !hasRunReauthDiscovery else { return }
                hasRunReauthDiscovery = true
                discover(asPath: .discovered)
            }
            .onChange(of: session.signInError) { _, signInError in
                guard let signInError else { return }
                showFailure(signInError)
            }
            .onDisappear {
                cancelOAuthSignIn()
            }
    }

    // MARK: - Steps

    @ViewBuilder
    private var flow: some View {
        #if os(iOS)
        NavigationStack(path: $path) {
            page(root)
                .navigationDestination(for: Step.self) { page($0) }
        }
        .onChange(of: path) { old, new in
            // The system's own back button and swipe.
            if new.count < old.count { localStatus = nil }
        }
        #else
        page(path.last ?? root)
        #endif
    }

    @ViewBuilder
    private func page(_ step: Step) -> some View {
        switch step {
        case .providers:
            LoginView(session: session, otherAccount: openOtherAccount, onClose: close)
        case .address:
            addressPage
        case .signIn:
            if showsOutlookRecovery, let oauthAction {
                outlookRecovery(oauthAction)
            } else {
                signInPage
            }
        case .servers:
            if serverProtocol == .jmap {
                JMAPAccountSetupView(
                    session: session,
                    emailAddress: $emailAddress,
                    protocolChoice: session.canUseIMAPAccountSetup || session.canDiscoverIMAPSettings
                        ? $serverProtocol : nil,
                    back: back(from: .servers),
                    onClose: close
                )
            } else {
                serversPage
            }
        }
    }

    private func back(from step: Step) -> (() -> Void)? {
        guard step != root else { return nil }
        return {
            localStatus = nil
            if !path.isEmpty { path.removeLast() }
        }
    }

    /// Opens a step, or returns to it when it is already under the current one.
    private func go(to step: Step) {
        if step == root {
            path = []
        } else if let index = path.firstIndex(of: step) {
            path = Array(path[...index])
        } else {
            path.append(step)
        }
    }

    private func close() {
        cancelOAuthSignIn()
        onClose()
    }

    private func openOtherAccount() {
        localStatus = nil
        if session.canUseIMAPAccountSetup || session.canDiscoverIMAPSettings {
            go(to: .address)
        } else {
            serverProtocol = .jmap
            go(to: .servers)
        }
    }

    // MARK: Address

    private var addressPage: some View {
        AccountSetupPage(
            mark: .mail,
            title: String(localized: "Add mail account", bundle: .module),
            detail: IMAPAccountSetupPresentation.emailFirstSubtitle,
            back: back(from: .address),
            cancel: close
        ) {
            emailField(focus: .email)
                .submitLabel(.go)
                .onSubmit { discover(asPath: .discovered, focusPasswordOnSuccess: true) }
        } actions: {
            message
            BrevButton(
                verbatim: isDiscovering
                    ? String(localized: "Finding…", bundle: .module)
                    : String(localized: "Continue", bundle: .module),
                expands: true
            ) {
                discover(asPath: .discovered, focusPasswordOnSuccess: true)
            }
            // Enabled even with a malformed address, so pressing it says what
            // is wrong instead of doing nothing.
            .keyboardShortcut(.defaultAction)
            .disabled(isDiscovering)
        } notes: {
            VStack(spacing: BrevSpacing.lg) {
                AccountSetupLink(String(localized: "Set Up Manually", bundle: .module)) {
                    applySkip(.manual)
                }
                .disabled(isDiscovering)
                AccountSetupNote(IMAPAccountSetupPresentation.privacyDisclosure)
            }
        }
        .task { focusedField = .email }
    }

    // MARK: Password or provider sign-in

    private var signInPage: some View {
        AccountSetupPage(
            mark: providerMark,
            title: signInTitle,
            detail: trimmed(emailAddress),
            back: back(from: .signIn),
            cancel: close
        ) {
            if showsPasswordField {
                passwordFields(focus: .password)
            } else if isDiscovering {
                HStack(spacing: BrevSpacing.sm) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Finding…", bundle: .module)
                        .brevFont(.body)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .frame(maxWidth: .infinity)
            }
        } actions: {
            message
            if showsOAuthPrimary, let oauthAction {
                oauthButton(oauthAction)
            } else if showsPasswordField {
                addAccountButton
            }
        } notes: {
            signInNotes
        }
    }

    private var signInNotes: some View {
        VStack(spacing: BrevSpacing.lg) {
            VStack(spacing: BrevSpacing.sm) {
                if showsOAuthPrimary, let oauthAction {
                    if session.canStartNativeMicrosoftSignIn, oauthAction.provider == .microsoft,
                       session.canStartIMAPOAuthBrowserSetup, oauthAction.isEnabled {
                        AccountSetupLink(String(localized: "Connect with IMAP Instead", bundle: .module)) {
                            startOAuthSignIn {
                                await session.signInWithIMAPOAuthProvider(.microsoft, useIMAPFallback: true)
                            }
                        }
                        .disabled(session.isSigningIn)
                    }
                    if showsGoogleAppPasswordSecondary {
                        AccountSetupLink(String(localized: "Use App Password Instead", bundle: .module)) {
                            useGoogleAppPassword()
                        }
                        .disabled(session.isSigningIn)
                    }
                } else if discovery != nil {
                    AccountSetupLink(String(localized: "Show Server Settings", bundle: .module)) {
                        go(to: .servers)
                    }
                    .disabled(session.isSigningIn)
                }
            }
            if showsOAuthPrimary, let oauthAction {
                AccountSetupNote(oauthAction.helpText)
            } else {
                AccountSetupNote(setupNote, systemImage: isSettingsPreview ? "info.circle" : "lock")
            }
        }
    }

    private func oauthButton(_ action: IMAPAccountSetupPresentation.OAuthAction) -> some View {
        BrevButton(verbatim: action.title, expands: true) {
            startOAuthSignIn {
                await session.signInWithIMAPOAuthProvider(action.provider)
            }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!action.isEnabled || session.isSigningIn)
    }

    // MARK: Outlook without Microsoft sign-in

    private var showsOutlookRecovery: Bool {
        showsOAuthPrimary && oauthAction?.needsOutlookRecovery == true
    }

    private func outlookRecovery(_ action: IMAPAccountSetupPresentation.OAuthAction) -> some View {
        OutlookRecoveryView(
            emailAddress: trimmed(emailAddress),
            technicalDetails: action.helpText,
            back: back(from: .signIn),
            cancel: close,
            // Keep the discovered hosts and any edits. Authentication stays explicit.
            setUpManually: { go(to: .servers) }
        )
    }

    // MARK: Server details

    private var serversPage: some View {
        AccountSetupPage(
            mark: nil,
            title: String(localized: "Server settings", bundle: .module),
            detail: IMAPAccountSetupPresentation.serverStepSubtitle,
            length: .long,
            back: back(from: .servers),
            cancel: close
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.xl) {
                if !isReauthentication {
                    if session.canUseJMAPAccountSetup {
                        AccountSetupProtocolPicker(selection: $serverProtocol)
                    }
                    providerShortcuts
                }
                VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                    emailField(focus: .serverEmail)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .serverPassword }
                    passwordFields(focus: .serverPassword)
                }
                serverSection(
                    title: String(localized: "Incoming IMAP", bundle: .module),
                    host: $incomingHost,
                    port: $incomingPort,
                    portPrompt: "993",
                    tlsMode: $incomingTLSMode,
                    authentication: $incomingAuthentication,
                    server: discovery?.incoming,
                    usernameTemplate: $incomingUsernameTemplate
                )
                serverSection(
                    title: String(localized: "Outgoing SMTP", bundle: .module),
                    host: $outgoingHost,
                    port: $outgoingPort,
                    portPrompt: "587",
                    tlsMode: $outgoingTLSMode,
                    authentication: $outgoingAuthentication,
                    server: discovery?.outgoing,
                    usernameTemplate: $outgoingUsernameTemplate
                )
                manageSieveSection
                if session.canValidateIMAPAccountSetup {
                    testConnectionButton
                }
            }
        } actions: {
            message
            addAccountButton
        } notes: {
            AccountSetupNote(setupNote, systemImage: isSettingsPreview ? "info.circle" : "lock")
        }
    }

    /// Google and Microsoft have their own sign-in, which needs no server details.
    private var providerShortcuts: some View {
        HStack(spacing: BrevSpacing.sm) {
            providerShortcut(.google, mark: "GoogleMark")
            providerShortcut(.outlook, mark: "MicrosoftMark")
        }
    }

    private func providerShortcut(
        _ shortcut: IMAPAccountSetupPresentation.SkipShortcut,
        mark: String
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
        return Button {
            applySkip(shortcut)
        } label: {
            HStack(spacing: BrevSpacing.sm) {
                Image(mark, bundle: .module)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
                Text(verbatim: shortcut.title)
                    .brevFont(.body)
                    .fontWeight(.medium)
                    .foregroundStyle(theme.textPrimary.color)
            }
            .frame(maxWidth: .infinity, minHeight: 36)
            .accountSetupTouchTarget()
            .background(shape.fill(theme.bgSecondary.color))
            .overlay { shape.strokeBorder(theme.border.color, lineWidth: 1) }
        }
        .brevPlainButtonStyle(disabledOpacity: 0.5)
        .disabled(isDiscovering || session.isSigningIn)
    }

    private func serverSection(
        title: String,
        host: Binding<String>,
        port: Binding<String>,
        portPrompt: String,
        tlsMode: Binding<MailServerTLSMode>,
        authentication: Binding<MailServerAuthentication>,
        server: MailServerSettings?,
        usernameTemplate: Binding<String>
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            sectionTitle(title)
            hostAndPort(host: host, port: port, hostPrompt: "mail.example.org", portPrompt: portPrompt)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: BrevSpacing.md) {
                    securityPicker(selection: tlsMode)
                    authenticationPicker(selection: authentication)
                }
                .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: BrevSpacing.md) {
                    securityPicker(selection: tlsMode)
                    authenticationPicker(selection: authentication)
                }
            }
            AccountSetupField(
                String(localized: "Username", bundle: .module),
                text: IMAPAccountSetupPresentation.usernameBinding(
                    usernameTemplate, server: server, emailAddress: emailAddress
                ),
                prompt: String(localized: "Same as the email address", bundle: .module)
            )
            .serverIdentifierTraits()
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(verbatim: title)
            .brevFont(.headline)
            .foregroundStyle(theme.textPrimary.color)
            .accessibilityAddTraits(.isHeader)
    }

    private func hostAndPort(
        host: Binding<String>,
        port: Binding<String>,
        hostPrompt: String,
        portPrompt: String
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: BrevSpacing.md) {
                hostField(host, prompt: hostPrompt)
                    .frame(minWidth: 200)
                portField(port, prompt: portPrompt)
                    .frame(width: 84)
            }
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                hostField(host, prompt: hostPrompt)
                portField(port, prompt: portPrompt)
            }
        }
    }

    private func hostField(_ text: Binding<String>, prompt: String) -> some View {
        AccountSetupField(String(localized: "Host", bundle: .module), text: text, prompt: prompt)
            .serverHostTraits()
    }

    private func portField(_ text: Binding<String>, prompt: String) -> some View {
        AccountSetupField(String(localized: "Port", bundle: .module), text: text, prompt: prompt)
            .serverPortTraits()
    }

    private func securityPicker(selection: Binding<MailServerTLSMode>) -> some View {
        AccountSetupMenuField(String(localized: "Security", bundle: .module), selection: selection) {
            Text(verbatim: "TLS").tag(MailServerTLSMode.implicit)
            Text(verbatim: "STARTTLS").tag(MailServerTLSMode.startTLS)
        }
    }

    private func authenticationPicker(selection: Binding<MailServerAuthentication>) -> some View {
        AccountSetupMenuField(String(localized: "Authentication", bundle: .module), selection: selection) {
            ForEach(authenticationOptions, id: \.self) { option in
                Text(verbatim: authenticationLabel(option)).tag(option)
            }
        }
    }

    private var manageSieveSection: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            Toggle(isOn: manageSieveEnabledBinding) {
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    Text("Server-side filters", bundle: .module)
                        .brevFont(.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    Text("Lets your rules run on the mail server, also when Brev is closed.", bundle: .module)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .tint(theme.accent.color)
            #if os(macOS)
                .controlSize(.small)
            #endif

            if isManageSieveEnabled {
                hostAndPort(
                    host: $manageSieveHost,
                    port: $manageSievePort,
                    hostPrompt: "sieve.example.org",
                    portPrompt: "4190"
                )
                securityPicker(selection: $manageSieveTLSMode)
                Text(
                    "Brev uses this server only when you sync rules from Settings. It then receives your sign-in details and the rules.",
                    bundle: .module
                )
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var testConnectionButton: some View {
        BrevButton(
            verbatim: isTestingConnection
                ? String(localized: "Testing…", bundle: .module)
                : String(localized: "Test Connection", bundle: .module),
            style: .secondary,
            expands: true
        ) {
            testConnection()
        }
        .disabled(!canTestConnection)
    }

    // MARK: - Fields

    private func emailField(focus: Field) -> some View {
        AccountSetupField(
            String(localized: "Email address", bundle: .module),
            text: $emailAddress,
            prompt: "name@example.org"
        )
        .focused($focusedField, equals: focus)
        #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.emailAddress)
            .textContentType(.username)
            .autocorrectionDisabled()
        #endif
            .disabled(isReauthentication)
    }

    /// The password with help for getting an app password, and the account's
    /// name. A repaired account keeps the name it has.
    @ViewBuilder
    private func passwordFields(focus: Field) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            AccountSetupField(
                incomingAuthentication == .appPassword
                    ? String(localized: "App password", bundle: .module)
                    : String(localized: "Password", bundle: .module),
                text: $password,
                prompt: "",
                isSecure: true
            )
            .disabled(isSettingsPreview)
            .focused($focusedField, equals: focus)
            .submitLabel(.go)
            .onSubmit { if canAddAccount { addAccount() } }
            #if os(iOS)
                .textContentType(.password)
            #endif
            if incomingAuthentication == .appPassword {
                appPasswordHelp
            }
        }
        if !isReauthentication {
            AccountSetupField(
                String(localized: "Display name (optional)", bundle: .module),
                text: $displayName,
                prompt: String(localized: "Name shown on the account", bundle: .module)
            )
            .focused($focusedField, equals: .displayName)
            .submitLabel(.done)
        }
    }

    private var appPasswordHelp: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Text(verbatim: IMAPAccountSetupPresentation.appPasswordGuidance(providerName: discovery?.displayName))
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            if let title = IMAPAccountSetupPresentation.appPasswordHelpActionTitle(providerName: discovery?.displayName),
               let url = IMAPAccountSetupPresentation.appPasswordHelpURL(providerName: discovery?.displayName) {
                Link(title, destination: url)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.accent.color)
                    .accountSetupTouchTarget()
            }
        }
    }

    private var addAccountButton: some View {
        BrevButton(verbatim: addAccountTitle, expands: true) {
            addAccount()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!canAddAccount)
    }

    private var addAccountTitle: String {
        switch (isReauthentication, session.isSigningIn) {
        case (false, false): String(localized: "Add Account", bundle: .module)
        case (false, true): String(localized: "Adding…", bundle: .module)
        case (true, false): String(localized: "Update Password", bundle: .module)
        case (true, true): String(localized: "Updating…", bundle: .module)
        }
    }

    // MARK: - Message

    /// The one message above the main button. A failure the user can act on
    /// comes first, then the result of the last action, then what is wrong with
    /// the details on screen.
    @ViewBuilder
    private var message: some View {
        if session.canUseGoogleIMAPFallback {
            BrevInlineStatus(
                message: String(
                    localized: "Google doesn't allow this account to use the Gmail connection. You can connect it as a standard mail account instead.",
                    bundle: .module
                ),
                tone: .info,
                actionTitle: String(localized: "Connect with IMAP Instead", bundle: .module),
                onAction: {
                    startOAuthSignIn { await session.signInWithGoogleIMAPFallback() }
                },
                lineLimit: nil
            )
        } else if let status = localStatus ?? repairStatus ?? fieldStatus {
            BrevInlineStatus(message: status.message, tone: status.tone, lineLimit: nil)
        }
    }

    /// What made the account need a repair. A failure in another account says
    /// nothing about a new one, so it never shows while adding.
    private var repairStatus: SetupStatus? {
        guard isReauthentication, let signInError = session.signInError else { return nil }
        return SetupStatus(
            message: IMAPAccountSetupPresentation.setupFailureMessage(forSessionSignInError: signInError),
            tone: .danger
        )
    }

    private var fieldStatus: SetupStatus? {
        guard setupPath != .undiscovered, !showsOAuthPrimary else { return nil }
        let warning = IMAPAccountSetupPresentation.authenticationWarning(
            setupState, oauthAvailable: oauthAction?.isEnabled == true
        )
            ?? IMAPAccountSetupPresentation.credentialWarning(setupState)
            ?? IMAPAccountSetupPresentation.usernameTemplateWarning(setupState)
        return warning.map { SetupStatus(message: $0, tone: .warning) }
    }

    private func showFailure(_ signInError: String) {
        localStatus = SetupStatus(
            message: IMAPAccountSetupPresentation.setupFailureMessage(forSessionSignInError: signInError),
            tone: .danger
        )
    }

    // MARK: - Texts

    private var isSettingsPreview: Bool {
        session.canDiscoverIMAPSettings && !session.canUseIMAPAccountSetup && !session.canValidateIMAPAccountSetup
            && !session.canStartGoogleSignIn && !session.canStartMicrosoftSignIn
    }

    private var setupNote: String {
        if isSettingsPreview {
            return String(localized: "Preview only. Testing and adding accounts are unavailable.", bundle: .module)
        }
        return IMAPAccountSetupPresentation.keychainPrivacyNote
    }

    private var providerMark: AccountSetupMark {
        switch oauthAction?.provider {
        case .google: .google
        case .microsoft: .microsoft
        case nil: .mail
        }
    }

    private var signInTitle: String {
        if isReauthentication {
            return showsOAuthPrimary
                ? String(localized: "Sign In Again", bundle: .module)
                : String(localized: "Update mail password", bundle: .module)
        }
        return IMAPAccountSetupPresentation.signInTitle(for: discovery)
    }

    // MARK: - Sign-in task

    private func startOAuthSignIn(
        _ operation: @escaping @MainActor () async -> Void
    ) {
        oauthSignInTask?.cancel()
        nextOAuthSignInTaskRequestID += 1
        let request = AuthenticationTaskRequest(id: nextOAuthSignInTaskRequestID)
        activeOAuthSignInTaskRequest = request
        localStatus = nil
        oauthSignInTask = Task { @MainActor in
            await operation()
            guard AuthenticationTaskResponsePolicy.canClear(
                completedRequest: request,
                activeRequest: activeOAuthSignInTaskRequest
            ) else { return }
            activeOAuthSignInTaskRequest = nil
            oauthSignInTask = nil
            if session.signInError == nil, session.backend != nil {
                onClose()
            }
        }
    }

    private func cancelOAuthSignIn() {
        activeOAuthSignInTaskRequest = nil
        oauthSignInTask?.cancel()
        oauthSignInTask = nil
        session.cancelSignIn()
    }

    // MARK: - Rules

    private var showsPasswordField: Bool {
        if discovery == nil, isReauthentication, setupPath == .undiscovered {
            // A password repair has its field from the start. Only an account
            // that signs in with its provider waits for the lookup.
            return !IMAPAccountSetupPresentation.usesProviderSignIn(emailAddress: emailAddress)
        }
        return IMAPAccountSetupPresentation.showsPasswordField(
            path: setupPath,
            incomingAuthentication: incomingAuthentication
        )
    }

    private var showsOAuthPrimary: Bool {
        IMAPAccountSetupPresentation.showsOAuthPrimary(
            path: setupPath,
            discovery: discovery,
            incomingAuthentication: incomingAuthentication
        )
    }

    private var showsGoogleAppPasswordSecondary: Bool {
        IMAPAccountSetupPresentation.showsGoogleAppPasswordSecondary(
            path: setupPath,
            discovery: discovery,
            incomingAuthentication: incomingAuthentication
        )
    }

    /// Return in the password field also sends the form, so the rule is not only the button's.
    private var canAddAccount: Bool {
        session.canUseIMAPAccountSetup && hasValidSettings && !isBusy
    }

    private var isBusy: Bool {
        isAddingAccount || session.isSigningIn || isTestingConnection
    }

    private var hasValidSettings: Bool {
        editedDiscovery != nil
            && IMAPAccountSetupPresentation.canSubmit(setupState)
    }

    private var canTestConnection: Bool {
        hasValidSettings
            && session.canValidateIMAPAccountSetup
            && !isBusy
    }

    private var setupState: IMAPAccountSetupPresentation.State {
        IMAPAccountSetupPresentation.State(
            emailAddress: emailAddress,
            password: password,
            incomingHost: incomingHost,
            incomingPort: incomingPort,
            incomingTLSMode: incomingTLSMode,
            incomingAuthentication: incomingAuthentication,
            incomingUsernameTemplate: incomingUsernameTemplate,
            outgoingHost: outgoingHost,
            outgoingPort: outgoingPort,
            outgoingTLSMode: outgoingTLSMode,
            outgoingAuthentication: outgoingAuthentication,
            outgoingUsernameTemplate: outgoingUsernameTemplate
        )
    }

    private var editedDiscovery: MailAccountDiscoveryResult? {
        guard var result = IMAPAccountSetupPresentation.editedDiscovery(
            state: setupState,
            baseDiscovery: discovery
        ) else {
            return nil
        }
        if isManageSieveEnabled {
            guard let manageSieveSettings else { return nil }
            result.manageSieve = manageSieveSettings
        }
        return result
    }

    private var oauthAction: IMAPAccountSetupPresentation.OAuthAction? {
        switch setupPath {
        case .google:
            return IMAPAccountSetupPresentation.oauthAction(
                for: .google,
                isOAuthSetupAvailable: session.canStartIMAPOAuthBrowserSetup,
                configuration: oauthConfiguration
            )
        case .outlook:
            return IMAPAccountSetupPresentation.oauthAction(
                for: .microsoft,
                isOAuthSetupAvailable: session.canStartIMAPOAuthBrowserSetup,
                configuration: oauthConfiguration,
                isNativeMicrosoftGraphAvailable: session.canStartNativeMicrosoftSignIn
            )
        case .discovered, .manual, .undiscovered:
            guard let discovery else { return nil }
            return IMAPAccountSetupPresentation.oauthAction(
                for: discovery,
                isOAuthSetupAvailable: session.canStartIMAPOAuthBrowserSetup,
                configuration: oauthConfiguration,
                isNativeMicrosoftGraphAvailable: session.canStartNativeMicrosoftSignIn
            )
        }
    }

    private var authenticationOptions: [MailServerAuthentication] {
        [.password, .appPassword, .encryptedPassword, .xoauth2]
    }

    private var manageSieveSettings: MailServerSettings? {
        guard let port = UInt16(trimmed(manageSievePort)),
              !trimmed(manageSieveHost).isEmpty
        else {
            return nil
        }
        return MailServerSettings(
            kind: .imap,
            host: trimmed(manageSieveHost),
            port: port,
            tlsMode: manageSieveTLSMode,
            authentication: incomingAuthentication,
            usernameTemplate: incomingUsernameTemplate
        )
    }

    private var manageSieveEnabledBinding: Binding<Bool> {
        Binding(
            get: { isManageSieveEnabled },
            set: { isEnabled in
                isManageSieveEnabled = isEnabled
                if isEnabled, trimmed(manageSieveHost).isEmpty {
                    manageSieveHost = defaultManageSieveHost
                }
            }
        )
    }

    private var defaultManageSieveHost: String {
        let domain = emailAddress.split(separator: "@", maxSplits: 1).dropFirst().first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let domain, !domain.isEmpty else {
            return "sieve.example.org"
        }
        return "sieve.\(domain)"
    }

    private func authenticationLabel(_ authentication: MailServerAuthentication) -> String {
        switch authentication {
        case .password:
            return String(localized: "Password", bundle: .module)
        case .encryptedPassword:
            return String(localized: "Encrypted password", bundle: .module)
        case .appPassword:
            return String(localized: "App password", bundle: .module)
        case .xoauth2:
            return String(localized: "OAuth2", bundle: .module)
        case .none:
            return String(localized: "None", bundle: .module)
        }
    }

    // MARK: - Actions

    /// Looks the settings up. Runs only from Continue, or once when an account
    /// has to sign in again.
    /// - Parameter focusPasswordOnSuccess: Moves on to the password field, so
    ///   Return leads from the address straight to the password.
    private func discover(
        asPath path: IMAPAccountSetupPresentation.SetupPath,
        focusPasswordOnSuccess: Bool = false
    ) {
        let email = trimmed(emailAddress)
        guard MailAccountAutodiscovery.isValidEmailAddress(email) else {
            localStatus = SetupStatus(message: IMAPAccountSetupPresentation.invalidEmailMessage, tone: .warning)
            focusedField = .email
            return
        }
        guard session.canDiscoverIMAPSettings else {
            applySkip(.manual)
            localStatus = SetupStatus(
                message: IMAPAccountSetupPresentation.discoveryUnavailableMessage,
                tone: .info
            )
            return
        }
        localStatus = nil
        isDiscovering = true
        Task {
            defer { isDiscovering = false }
            do {
                let result = try await session.discoverIMAPSettings(forEmailAddress: email)
                // The address may have been edited while the lookup ran.
                guard trimmed(emailAddress) == email else { return }
                applyDiscovery(result, path: result.requiresManualReview ? .manual : path)
                if result.requiresManualReview {
                    localStatus = SetupStatus(
                        message: IMAPAccountSetupPresentation.manualFallbackMessage,
                        tone: .info
                    )
                } else if focusPasswordOnSuccess, showsPasswordField {
                    // The password field mounts on the next render pass.
                    await Task.yield()
                    focusedField = passwordFocus
                }
            } catch {
                guard trimmed(emailAddress) == email else { return }
                applyDiscovery(MailAccountAutodiscovery.manualFallback(forEmailAddress: email), path: .manual)
                localStatus = SetupStatus(
                    message: AppSessionPresentation.signInErrorMessage(for: error),
                    tone: .warning
                )
            }
        }
    }

    private func applySkip(_ shortcut: IMAPAccountSetupPresentation.SkipShortcut) {
        let email = trimmed(emailAddress)
        let isValid = MailAccountAutodiscovery.isValidEmailAddress(email)
        if shortcut != .manual, !isValid {
            localStatus = SetupStatus(message: IMAPAccountSetupPresentation.invalidEmailMessage, tone: .warning)
            focusedField = .serverEmail
            return
        }

        let result: MailAccountDiscoveryResult
        if shortcut == .manual, !isValid {
            result = IMAPAccountSetupPresentation.manualBlankServers(forEmailAddress: email)
        } else if let discovered = IMAPAccountSetupPresentation.skipDiscovery(for: shortcut, emailAddress: email) {
            result = discovered
        } else {
            localStatus = SetupStatus(
                message: String(localized: "Couldn't load the settings for \(shortcut.title).", bundle: .module),
                tone: .warning
            )
            return
        }

        let path: IMAPAccountSetupPresentation.SetupPath = switch shortcut {
        case .google: .google
        case .outlook: .outlook
        case .manual: .manual
        }
        localStatus = nil
        applyDiscovery(result, path: path)
    }

    private func useGoogleAppPassword() {
        incomingAuthentication = .appPassword
        outgoingAuthentication = .appPassword
        focusedField = passwordFocus
    }

    /// The offline preview shows the password field but never accepts input there.
    private var passwordFocus: Field? {
        showsPasswordField && !isSettingsPreview ? .password : nil
    }

    private func addAccount() {
        guard !isBusy else { return }
        guard MailAccountAutodiscovery.isValidEmailAddress(emailAddress) else {
            localStatus = SetupStatus(message: IMAPAccountSetupPresentation.invalidEmailMessage, tone: .warning)
            focusedField = .serverEmail
            return
        }
        guard let discovery = editedDiscovery else {
            localStatus = SetupStatus(
                message: String(localized: "Review the IMAP and SMTP settings before adding the account.", bundle: .module),
                tone: .warning
            )
            return
        }
        localStatus = nil
        let request = IMAPAccountSetupPresentation.setupRequest(
            emailAddress: emailAddress,
            // The name field isn't shown for an account that signs in again, which keeps its name.
            displayName: isReauthentication ? "" : displayName,
            password: password,
            discovery: discovery
        )
        isAddingAccount = true
        Task {
            defer { isAddingAccount = false }
            await session.signIn(with: request)
            if session.signInError == nil,
               session.backend != nil {
                onClose()
            } else if let signInError = session.signInError {
                showFailure(signInError)
            }
        }
    }

    private func testConnection() {
        guard session.canValidateIMAPAccountSetup else {
            localStatus = SetupStatus(
                message: IMAPAccountSetupPresentation.connectionTestUnavailableMessage,
                tone: .warning
            )
            return
        }
        guard let discovery = editedDiscovery else {
            localStatus = SetupStatus(
                message: String(localized: "Review the IMAP and SMTP settings before testing the connection.", bundle: .module),
                tone: .warning
            )
            return
        }
        localStatus = nil
        isTestingConnection = true
        let request = IMAPAccountSetupPresentation.setupRequest(
            emailAddress: emailAddress,
            displayName: displayName,
            password: password,
            discovery: discovery
        )
        Task {
            defer { isTestingConnection = false }
            do {
                try await session.validateIMAPAccountSetup(request)
                localStatus = SetupStatus(
                    message: IMAPAccountSetupPresentation.connectionTestSuccessMessage,
                    tone: .success
                )
            } catch {
                localStatus = SetupStatus(
                    message: IMAPAccountSetupPresentation.connectionTestFailureMessage(for: error),
                    tone: .danger
                )
            }
        }
    }

    /// Fills in what was found and opens the step that needs it.
    private func applyDiscovery(
        _ result: MailAccountDiscoveryResult,
        path: IMAPAccountSetupPresentation.SetupPath
    ) {
        discovery = result
        setupPath = path
        if displayName.isEmpty || displayName == suggestedName {
            // Don't use "Gmail"/"Outlook" from a shortcut as the account's name.
            suggestedName = path == .google || path == .outlook ? "" : result.displayName ?? ""
            displayName = suggestedName
        }
        if let incoming = result.incoming {
            incomingHost = incoming.host
            incomingPort = String(incoming.port)
            incomingTLSMode = incoming.tlsMode
            incomingAuthentication = incoming.authentication
            incomingUsernameTemplate = incoming.usernameTemplate
        }
        if let outgoing = result.outgoing {
            outgoingHost = outgoing.host
            outgoingPort = String(outgoing.port)
            outgoingTLSMode = outgoing.tlsMode
            outgoingAuthentication = outgoing.authentication
            outgoingUsernameTemplate = outgoing.usernameTemplate
        }
        if let manageSieve = result.manageSieve {
            isManageSieveEnabled = true
            manageSieveHost = manageSieve.host
            manageSievePort = String(manageSieve.port)
            manageSieveTLSMode = manageSieve.tlsMode
        }
        if let oauthAction, oauthAction.provider == .google, !oauthAction.isEnabled {
            // Without Google's own sign-in an app password is the way in.
            incomingAuthentication = .appPassword
            outgoingAuthentication = .appPassword
        }
        go(to: IMAPAccountSetupPresentation.step(
            after: path,
            incomingAuthentication: incomingAuthentication,
            offersProviderSignIn: showsOAuthPrimary && oauthAction != nil
        ))
    }

    private func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct SetupStatus: Equatable {
    let message: String
    let tone: BrevInlineStatusTone
}

/// Chooses between the two kinds of mail server a user can enter by hand.
struct AccountSetupProtocolPicker: View {
    @Binding var selection: MailAccountSetupSheet.ProtocolChoice

    var body: some View {
        BrevSegmentedControl(
            String(localized: "Mail protocol", bundle: .module),
            selection: $selection,
            segments: [
                BrevSegment(String(localized: "IMAP / SMTP", bundle: .module), value: .imapSMTP),
                BrevSegment(String(localized: "JMAP", bundle: .module), value: .jmap),
            ],
            expands: true
        )
    }
}

private extension View {
    /// Host names are never sentences: no capitalisation or autocorrect, and
    /// the URL keyboard with its `.` and `/` keys on iOS.
    @ViewBuilder
    func serverHostTraits() -> some View {
        #if os(iOS)
        keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #else
        self
        #endif
    }

    /// Ports are digits only.
    @ViewBuilder
    func serverPortTraits() -> some View {
        #if os(iOS)
        keyboardType(.numberPad)
        #else
        self
        #endif
    }

    /// Identifiers such as the username template keep exactly what was typed.
    @ViewBuilder
    func serverIdentifierTraits() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #else
        self
        #endif
    }
}

/// Shown for an Outlook address in a build that cannot open Microsoft's sign-in.
struct OutlookRecoveryView: View {
    @Environment(\.brevTheme) private var theme
    let emailAddress: String
    let technicalDetails: String
    let back: (() -> Void)?
    let cancel: () -> Void
    let setUpManually: () -> Void

    var body: some View {
        AccountSetupPage(
            mark: .microsoft,
            title: String(localized: "Connect to Outlook", bundle: .module),
            detail: emailAddress,
            back: back,
            cancel: cancel
        ) {
            BrevInlineStatus(
                message: String(
                    localized: "This version of Brev can't sign in with Microsoft. You can enter the mail servers yourself if your provider allows it.",
                    bundle: .module
                ),
                tone: .warning,
                lineLimit: nil
            )
        } actions: {
            BrevButton("Set Up Manually", bundle: .module, expands: true) { setUpManually() }
                .keyboardShortcut(.defaultAction)
        } notes: {
            DisclosureGroup {
                Text(verbatim: technicalDetails)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, BrevSpacing.sm)
            } label: {
                Text("Technical details", bundle: .module)
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .tint(theme.textSecondary.color)
        }
    }
}
