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

public struct IMAPAccountSetupSheet: View {
    @Environment(\.brevTheme) private var theme
    @Bindable private var session: AppSession

    @State private var emailAddress = ""
    @State private var displayName = ""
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
    @State private var editingOutlook = false
    @State private var isDiscovering = false
    @State private var isTestingConnection = false
    @State private var localStatus: SetupStatus?
    @State private var showServerFields = false
    @State private var isAdvancedSetupExpanded = false
    @State private var hasRunReauthDiscovery = false
    @State private var didStartDiscoveryProbe = false
    @State private var oauthSignInTask: Task<Void, Never>?
    @State private var nextOAuthSignInTaskRequestID = 0
    @State private var activeOAuthSignInTaskRequest: AuthenticationTaskRequest?
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case email, displayName, password }

    private let onClose: () -> Void
    private let oauthConfiguration: OAuthClientConfiguration
    /// When non-empty, this sheet is updating credentials for an existing account.
    private let isReauthentication: Bool
    /// True when embedded inside `MailAccountSetupSheet`, which draws the shared header.
    private let hidesHeader: Bool

    public init(
        session: AppSession,
        initialEmailAddress: String = "",
        oauthConfiguration: OAuthClientConfiguration = .shared,
        hidesHeader: Bool = false,
        onClose: @escaping () -> Void
    ) {
        self.session = session
        _emailAddress = State(initialValue: initialEmailAddress)
        self.oauthConfiguration = oauthConfiguration
        self.hidesHeader = hidesHeader
        self.onClose = onClose
        isReauthentication = !initialEmailAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var body: some View {
        #if os(iOS)
        NavigationStack {
            setupContent
                .navigationTitle(setupTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel", bundle: .module)) {
                            cancelOAuthSignIn()
                            onClose()
                        }
                    }
                    if showsAccountDetails, IMAPAccountSetupPresentation.showsToolbarAddAction(
                        showsOAuthPrimary: showsOAuthPrimary
                    ) {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(
                                session.isSigningIn
                                    ? String(localized: "Adding...", bundle: .module)
                                    : String(localized: "Add", bundle: .module)
                            ) {
                                addAccount()
                            }
                            .disabled(!canAddAccount || session.isSigningIn || isTestingConnection)
                        }
                    }
                }
        }
        #else
        setupContent
        #endif
    }

    private var scrollableContent: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.lg) {
            if showsOutlookRecovery, let action = oauthAction {
                outlookRecovery(action)
            } else {
                if !hidesHeader { header }
                accountFields
                advancedSetupSection
                if didStartDiscoveryProbe || setupPath != .undiscovered {
                    statusAndGuidanceSection
                }
            }
        }
        .frame(maxWidth: setupContentMaxWidth, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    private var showsOutlookRecovery: Bool {
        !editingOutlook && showsOAuthPrimary && oauthAction?.needsOutlookRecovery == true
    }

    private func outlookRecovery(_ action: IMAPAccountSetupPresentation.OAuthAction) -> some View {
        OutlookRecoveryView(
            emailAddress: emailAddress,
            edit: isReauthentication ? nil : {
                editingOutlook = true
                focusedField = .email
            },
            setUpManually: {
                // Keep the discovered hosts and any edits. Authentication stays explicit.
                editingOutlook = true
                showServerFields = true
                isAdvancedSetupExpanded = true
            }
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                Text(verbatim: action.helpText)
                Text(verbatim: IMAPAccountSetupPresentation.privacyDisclosure)
                nativeExchangeGuidanceSection
                statusView
            }
        }
    }

    /// The latest status, pinned outside the scroll content: the scrollable
    /// status section is gated on discovery and sits below the fold on
    /// iPhone, so a connect failure must render here to be seen.
    @ViewBuilder
    private var pinnedActionStatus: some View {
        if let actionStatus {
            BrevInlineStatus(
                message: actionStatus.message,
                tone: actionStatus.tone,
                lineLimit: nil
            )
            .frame(maxWidth: setupContentMaxWidth, alignment: .leading)
        }
    }

    private var setupContent: some View {
        platformLayout
            .background(theme.bgPrimary.color)
            .task {
                // Re-auth only: one-shot discover for the known failed address.
                guard isReauthentication, !hasRunReauthDiscovery else { return }
                hasRunReauthDiscovery = true
                discover(asPath: .discovered)
            }
            .onChange(of: session.signInError) { _, signInError in
                guard let signInError else { return }
                localStatus = SetupStatus(
                    message: IMAPAccountSetupPresentation.setupFailureMessage(
                        forSessionSignInError: signInError
                    ),
                    tone: .danger
                )
            }
            .onDisappear {
                cancelOAuthSignIn()
            }
    }

    @ViewBuilder
    private var platformLayout: some View {
        #if os(iOS)
        // Padding lives inside the scroll view so content scrolls under the
        // navigation bar edge instead of being clipped below it. Add and
        // Cancel are in the navigation bar; only the status stays pinned.
        ScrollView {
            scrollableContent
                .padding(.horizontal, BrevSpacing.lg)
                .padding(.vertical, BrevSpacing.xl)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if actionStatus != nil {
                pinnedActionStatus
                    .padding(.horizontal, BrevSpacing.lg)
                    .padding(.vertical, BrevSpacing.sm)
                    .frame(maxWidth: .infinity)
                    .background(theme.bgPrimary.color)
            }
        }
        #else
        // The shortcut row fits at its intrinsic height. Only the detailed form needs scrolling.
        let isExpanded = showsAccountDetails || showsAdvancedServerFields
        VStack(spacing: 0) {
            Group {
                if isExpanded {
                    ScrollView {
                        scrollableContent
                            .padding(.horizontal, BrevSpacing.xl)
                            .padding(.top, hidesHeader ? BrevSpacing.xs : BrevSpacing.xl)
                            .padding(.bottom, BrevSpacing.lg)
                    }
                } else {
                    scrollableContent
                        .padding(.horizontal, BrevSpacing.xl)
                        .padding(.top, hidesHeader ? BrevSpacing.xs : BrevSpacing.xl)
                        .padding(.bottom, BrevSpacing.lg)
                }
            }

            if actionStatus != nil {
                pinnedActionStatus
                    .padding(.horizontal, BrevSpacing.xl)
                    .padding(.bottom, BrevSpacing.md)
            }

            Rectangle()
                .fill(theme.separator.color)
                .frame(height: 0.5)

            actions
                .frame(maxWidth: setupContentMaxWidth)
                .padding(.horizontal, BrevSpacing.xl)
                .padding(.vertical, BrevSpacing.md)
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: isExpanded ? 420 : nil)
        #endif
    }

    private var setupTitle: String {
        guard isReauthentication else {
            return String(localized: "Add mail account", bundle: .module)
        }
        let oauthReauthentication = setupPath == .google || setupPath == .outlook
            || incomingAuthentication == .xoauth2 || outgoingAuthentication == .xoauth2
        return oauthReauthentication
            ? String(localized: "Sign in again", bundle: .module)
            : String(localized: "Update mail password", bundle: .module)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            HStack(alignment: .top, spacing: BrevSpacing.md) {
                BrevBrandIcon(size: 32, cornerRadius: BrevRadius.sm)
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    #if os(macOS)
                    Text(verbatim: setupTitle)
                        .brevFont(.title)
                        .foregroundStyle(theme.textPrimary.color)
                    #endif
                    Text(verbatim: IMAPAccountSetupPresentation.emailFirstSubtitle)
                        .brevFont(.body)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Label {
                Text(verbatim: setupNote)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: isSettingsPreview ? "info.circle" : "lock")
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
    }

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

    private var accountFields: some View {
        setupSection {
            setupField(String(localized: "Email address", bundle: .module)) {
                #if os(macOS)
                HStack(alignment: .center, spacing: BrevSpacing.sm) {
                    emailAddressField
                    if showsAccountDetails { findSettingsButton() }
                }
                #else
                emailAddressField
                #endif
            }

            #if os(iOS)
            findSettingsButton(style: showsAccountDetails ? .secondary : .primary, expands: true)
            #endif

            if showsAccountDetails {
                setupField(String(localized: "Display name (optional)", bundle: .module)) {
                    TextField(String(localized: "Name shown on the account", bundle: .module), text: $displayName)
                        .focused($focusedField, equals: .displayName)
                        .submitLabel(passwordFocus == nil ? .done : .next)
                        .onSubmit { focusedField = passwordFocus }
                }

                if showsPasswordField {
                    setupField(String(localized: "Password or app password", bundle: .module)) {
                        SecureField(
                            isSettingsPreview ? "" : String(localized: "Stored locally in Keychain", bundle: .module),
                            text: $password
                        )
                        .disabled(isSettingsPreview)
                        .focused($focusedField, equals: .password)
                        .submitLabel(.done)
                        #if os(iOS)
                            .textContentType(.password)
                        #endif
                    }
                    if incomingAuthentication == .appPassword {
                        Text(verbatim: IMAPAccountSetupPresentation.appPasswordGuidance(providerName: discovery?.displayName))
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                        appPasswordHelpLink
                    }
                }

                if showsOAuthPrimary, let oauthAction, !oauthAction.needsOutlookRecovery {
                    oauthPrimaryButton(oauthAction)
                }

                if showsGoogleAppPasswordSecondary {
                    Button(String(localized: "Use app password instead", bundle: .module)) {
                        useGoogleAppPassword()
                    }
                    .buttonStyle(.borderless)
                    .brevFont(.caption)
                    .foregroundStyle(theme.accent.color)
                    .imapSetupTouchTarget()
                }
            }
        }
    }

    private var advancedSetupSection: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Button {
                isAdvancedSetupExpanded.toggle()
            } label: {
                HStack(spacing: BrevSpacing.sm) {
                    Label(String(localized: "Advanced setup", bundle: .module), systemImage: "gearshape")
                        .brevFont(.subheadline)
                        .foregroundStyle(theme.textSecondary.color)
                    Spacer(minLength: BrevSpacing.sm)
                    Image(systemName: "chevron.right")
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .rotationEffect(.degrees(isAdvancedSetupExpanded ? 90 : 0))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(
                String(
                    localized: isAdvancedSetupExpanded ? "Expanded" : "Collapsed",
                    bundle: .module
                )
            )
            .imapSetupTouchTarget()

            if isAdvancedSetupExpanded {
                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    Text(verbatim: IMAPAccountSetupPresentation.advancedSetupCaption)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)

                    // One row; wraps only when the buttons no longer fit.
                    FlowLayout(spacing: BrevSpacing.sm) {
                        advancedSetupShortcuts
                    }

                    if showsAdvancedServerFields {
                        if serverFieldVisibility == .editable { statusView }
                        serverFields
                        #if os(iOS)
                        if IMAPAccountSetupPresentation.showsInlineTestConnection(
                            isAdvancedSetupExpanded: isAdvancedSetupExpanded,
                            visibility: serverFieldVisibility
                        ) {
                            testConnectionButton
                                .frame(maxWidth: .infinity)
                        }
                        #endif
                        if serverFieldVisibility == .editable {
                            manageSieveSection
                        }
                    }
                }
                .padding(.top, BrevSpacing.sm)
            }
        }
    }

    @ViewBuilder
    private var advancedSetupShortcuts: some View {
        ForEach(IMAPAccountSetupPresentation.SkipShortcut.allCases) { shortcut in
            #if os(iOS)
            // Compact variant of the secondary BrevButton so all three
            // shortcuts fit one row on iPhone widths.
            Button {
                applySkip(shortcut)
            } label: {
                Text(verbatim: shortcut.title)
                    .brevFont(.subheadline)
                    .foregroundStyle(theme.textPrimary.color)
                    .padding(.horizontal, BrevSpacing.md)
                    .frame(minHeight: 44)
                    .overlay {
                        RoundedRectangle(cornerRadius: BrevRadius.md)
                            .stroke(theme.border.color, lineWidth: 1)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: BrevRadius.md))
            }
            .buttonStyle(.plain)
            .disabled(isDiscovering || session.isSigningIn)
            .opacity(isDiscovering || session.isSigningIn ? 0.5 : 1)
            #else
            BrevButton(verbatim: shortcut.title, style: .secondary) {
                applySkip(shortcut)
            }
            .disabled(isDiscovering || session.isSigningIn)
            #endif
        }
    }

    private var statusAndGuidanceSection: some View {
        setupSection {
            discoverySummaryText

            Text(verbatim: IMAPAccountSetupPresentation.privacyDisclosure)
                .brevFont(.callout)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)

            nativeExchangeGuidanceSection
            if !showsAdvancedServerFields || serverFieldVisibility != .editable { statusView }
        }
    }

    @ViewBuilder
    private func oauthPrimaryButton(_ action: IMAPAccountSetupPresentation.OAuthAction) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            BrevButton(verbatim: action.title, style: .primary) {
                startOAuthSignIn {
                    await session.signInWithIMAPOAuthProvider(action.provider)
                    if session.signInError == nil, session.backend != nil {
                        onClose()
                    }
                }
            }
            .disabled(!action.isEnabled || session.isSigningIn)
            .imapSetupTouchTarget()

            Text(verbatim: action.helpText)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)

            if action.provider == .microsoft,
               session.canStartNativeMicrosoftSignIn,
               session.canStartIMAPOAuthBrowserSetup,
               action.isEnabled {
                Button(String(localized: "Use Microsoft IMAP/SMTP instead", bundle: .module)) {
                    startOAuthSignIn {
                        await session.signInWithIMAPOAuthProvider(.microsoft, useIMAPFallback: true)
                        if session.signInError == nil, session.backend != nil {
                            onClose()
                        }
                    }
                }
                .buttonStyle(.borderless)
                .brevFont(.caption)
                .foregroundStyle(theme.accent.color)
                .disabled(session.isSigningIn)
                .imapSetupTouchTarget()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var appPasswordHelpLink: some View {
        if let title = IMAPAccountSetupPresentation.appPasswordHelpActionTitle(
            providerName: discovery?.displayName
        ),
            let url = IMAPAccountSetupPresentation.appPasswordHelpURL(
                providerName: discovery?.displayName
            ) {
            Link(title, destination: url)
                .brevFont(.caption)
                .foregroundStyle(theme.accent.color)
        }
    }

    private func findSettingsButton(style: BrevButtonStyle = .secondary, expands: Bool = false) -> some View {
        BrevButton(
            verbatim: isDiscovering
                ? String(localized: "Finding...", bundle: .module)
                : String(localized: "Find settings", bundle: .module),
            style: style,
            expands: expands
        ) {
            discover(asPath: .discovered)
        }
        // Enabled even with a malformed email so tapping surfaces the
        // validation warning from `discover` instead of being a silent
        // disabled no-op.
        .disabled(isDiscovering || !session.canDiscoverIMAPSettings)
        .imapSetupTouchTarget()
    }

    @ViewBuilder
    private var serverFields: some View {
        switch serverFieldVisibility {
        case .hidden:
            EmptyView()
        case .summaryOnly:
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                Button(String(localized: "Show server settings", bundle: .module)) {
                    showServerFields = true
                    isAdvancedSetupExpanded = true
                }
                .buttonStyle(.borderless)
                .brevFont(.caption)
                .foregroundStyle(theme.accent.color)
                .imapSetupTouchTarget()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .editable:
            serverSection(
                title: String(localized: "Incoming IMAP", bundle: .module),
                host: $incomingHost,
                port: $incomingPort,
                tlsMode: $incomingTLSMode,
                authentication: $incomingAuthentication,
                server: discovery?.incoming,
                usernameTemplate: $incomingUsernameTemplate
            )

            serverSection(
                title: String(localized: "Outgoing SMTP", bundle: .module),
                host: $outgoingHost,
                port: $outgoingPort,
                tlsMode: $outgoingTLSMode,
                authentication: $outgoingAuthentication,
                server: discovery?.outgoing,
                usernameTemplate: $outgoingUsernameTemplate
            )
        }
    }

    @ViewBuilder
    private var nativeExchangeGuidanceSection: some View {
        if let nativeExchangeGuidance {
            BrevInlineStatus(
                message: [nativeExchangeGuidance.title, nativeExchangeGuidance.message]
                    .joined(separator: ". "),
                tone: .info,
                lineLimit: nil
            )
        }
    }

    private var manageSieveSection: some View {
        setupSection {
            Toggle(isOn: manageSieveEnabledBinding) {
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    Text("Server-side filters", bundle: .module)
                        .brevFont(.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    Text("Sync compatible local rules to a Brev-owned ManageSieve script.", bundle: .module)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .tint(theme.accent.color)

            Text(
                "Brev will use this endpoint only when you choose to sync rules from Settings. It sends your account credentials and generated Sieve script to the configured mail provider.",
                bundle: .module
            )
            .brevFont(.caption)
            .foregroundStyle(theme.textTertiary.color)
            .fixedSize(horizontal: false, vertical: true)

            if isManageSieveEnabled {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: BrevSpacing.md) {
                        setupField(String(localized: "Host", bundle: .module)) {
                            TextField(String("sieve.example.org"), text: $manageSieveHost)
                                .serverHostTraits()
                        }
                        .frame(minWidth: 260)

                        setupField(String(localized: "Port", bundle: .module)) {
                            TextField(String("4190"), text: $manageSievePort)
                                .serverPortTraits()
                        }
                        .frame(width: 96)
                    }

                    VStack(alignment: .leading, spacing: BrevSpacing.md) {
                        setupField(String(localized: "Host", bundle: .module)) {
                            TextField(String("sieve.example.org"), text: $manageSieveHost)
                                .serverHostTraits()
                        }

                        setupField(String(localized: "Port", bundle: .module)) {
                            TextField(String("4190"), text: $manageSievePort)
                                .serverPortTraits()
                        }
                    }
                }

                securityPicker(selection: $manageSieveTLSMode)
            }
        }
    }

    private var discoverySummaryText: some View {
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.xs) {
            if isDiscovering {
                ProgressView()
                    .controlSize(.small)
            } else if let discovery, !discovery.requiresManualReview {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(theme.accent.color)
                    .accessibilityHidden(true)
            }
            Text(verbatim: discoverySummary)
                .brevFont(.caption)
                .foregroundStyle(isConfidentDiscovery ? theme.textPrimary.color : theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// `true` once discovery has resolved a provider that needs no manual review.
    private var isConfidentDiscovery: Bool {
        guard let discovery else { return false }
        return !discovery.requiresManualReview
    }

    @ViewBuilder
    private var statusView: some View {
        if let authenticationWarning = IMAPAccountSetupPresentation.authenticationWarning(
            setupState, oauthAvailable: oauthAction?.isEnabled == true
        ) {
            BrevInlineStatus(
                message: authenticationWarning,
                tone: .warning,
                lineLimit: nil
            )
        } else if let credentialWarning = IMAPAccountSetupPresentation.credentialWarning(
            setupState
        ) {
            BrevInlineStatus(
                message: credentialWarning,
                tone: .warning,
                lineLimit: nil
            )
        } else if let usernameTemplateWarning = IMAPAccountSetupPresentation.usernameTemplateWarning(
            setupState
        ) {
            BrevInlineStatus(
                message: usernameTemplateWarning,
                tone: .warning,
                lineLimit: nil
            )
        } else if let discovery,
                  let guidance = IMAPAccountSetupPresentation.discoveryGuidance(
                      for: discovery
                  ) {
            BrevInlineStatus(
                message: guidance,
                tone: .info,
                lineLimit: nil
            )
        }

        if session.canUseGoogleIMAPFallback {
            BrevInlineStatus(
                message: String(
                    localized: "Gmail API access is unavailable for this account. You can continue with Google IMAP/SMTP using XOAUTH2.",
                    bundle: .module
                ),
                tone: .info,
                actionTitle: String(localized: "Use Google IMAP/SMTP instead", bundle: .module),
                onAction: {
                    startOAuthSignIn {
                        await session.signInWithGoogleIMAPFallback()
                        if session.signInError == nil, session.backend != nil {
                            onClose()
                        }
                    }
                },
                lineLimit: nil
            )
            .imapSetupTouchTarget()
        }
    }

    /// The status shown directly above the action buttons. Prefers the
    /// sheet's own `localStatus`; otherwise surfaces an existing
    /// `session.signInError` (e.g. carried over from a previous attempt or
    /// the restore banner) so the failure is never invisible in-sheet.
    private var actionStatus: SetupStatus? {
        if let localStatus { return localStatus }
        guard let signInError = session.signInError else { return nil }
        return SetupStatus(
            message: IMAPAccountSetupPresentation.setupFailureMessage(
                forSessionSignInError: signInError
            ),
            tone: .danger
        )
    }

    private var testConnectionButton: some View {
        BrevButton(
            verbatim: isTestingConnection
                ? String(localized: "Testing...", bundle: .module)
                : String(localized: "Test connection", bundle: .module),
            style: .secondary
        ) {
            testConnection()
        }
        .disabled(!canTestConnection)
        .imapSetupTouchTarget()
    }

    private var emailAddressField: some View {
        TextField(String("name@example.org"), text: $emailAddress)
            .focused($focusedField, equals: .email)
            // Return is Find settings until the details appear, so it
            // never moves focus to a field that is not on screen.
            .submitLabel(showsAccountDetails ? .next : .go)
        #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.emailAddress)
            .textContentType(.username)
            .autocorrectionDisabled()
        #endif
            .disabled(isReauthentication)
            .onSubmit(submitEmail)
    }

    #if os(macOS)
    private var actions: some View {
        HStack(spacing: BrevSpacing.sm) {
            cancelButton
            Spacer()
            if !showsAccountDetails {
                findSettingsButton(style: .primary)
                    .keyboardShortcut(.defaultAction)
            } else if !showsOAuthPrimary {
                if session.canValidateIMAPAccountSetup && isAdvancedSetupExpanded {
                    testConnectionButton
                }
                addAccountButton
            }
        }
    }

    private var cancelButton: some View {
        BrevButton("Cancel", style: .secondary, bundle: .module) {
            cancelOAuthSignIn()
            onClose()
        }
        .keyboardShortcut(.cancelAction)
        .imapSetupTouchTarget()
    }

    private var addAccountButton: some View {
        BrevButton(
            verbatim: session.isSigningIn
                ? String(localized: "Adding...", bundle: .module)
                : String(localized: "Add account", bundle: .module)
        ) {
            addAccount()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!canAddAccount || session.isSigningIn || isTestingConnection)
        .imapSetupTouchTarget()
    }
    #endif

    private func startOAuthSignIn(
        _ operation: @escaping @MainActor () async -> Void
    ) {
        oauthSignInTask?.cancel()
        nextOAuthSignInTaskRequestID += 1
        let request = AuthenticationTaskRequest(id: nextOAuthSignInTaskRequestID)
        activeOAuthSignInTaskRequest = request
        oauthSignInTask = Task { @MainActor in
            await operation()
            guard AuthenticationTaskResponsePolicy.canClear(
                completedRequest: request,
                activeRequest: activeOAuthSignInTaskRequest
            ) else { return }
            activeOAuthSignInTaskRequest = nil
            oauthSignInTask = nil
        }
    }

    private func cancelOAuthSignIn() {
        activeOAuthSignInTaskRequest = nil
        oauthSignInTask?.cancel()
        oauthSignInTask = nil
        session.cancelSignIn()
    }

    private func setupSection<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            content()
        }
        .setupSectionSurface(theme: theme)
    }

    private func serverSection(
        title: String,
        host: Binding<String>,
        port: Binding<String>,
        tlsMode: Binding<MailServerTLSMode>,
        authentication: Binding<MailServerAuthentication>,
        server: MailServerSettings?,
        usernameTemplate: Binding<String>
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            Text(verbatim: title)
                .brevFont(.headline)
                .foregroundStyle(theme.textPrimary.color)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: BrevSpacing.md) {
                    setupField(String(localized: "Host", bundle: .module)) {
                        TextField(String("mail.example.org"), text: host)
                            .serverHostTraits()
                    }
                    .frame(minWidth: 260)

                    setupField(String(localized: "Port", bundle: .module)) {
                        TextField(String("993"), text: port)
                            .serverPortTraits()
                    }
                    .frame(width: 96)
                }

                VStack(alignment: .leading, spacing: BrevSpacing.md) {
                    setupField(String(localized: "Host", bundle: .module)) {
                        TextField(String("mail.example.org"), text: host)
                            .serverHostTraits()
                    }

                    setupField(String(localized: "Port", bundle: .module)) {
                        TextField(String("993"), text: port)
                            .serverPortTraits()
                    }
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: BrevSpacing.md) {
                    securityPicker(selection: tlsMode)
                        .frame(minWidth: 180)
                    authenticationPicker(selection: authentication)
                        .frame(minWidth: 180)
                }

                VStack(alignment: .leading, spacing: BrevSpacing.md) {
                    securityPicker(selection: tlsMode)
                    authenticationPicker(selection: authentication)
                }
            }

            DisclosureGroup {
                setupField(String(localized: "Username template", bundle: .module)) {
                    TextField(String("%EMAILADDRESS%"), text: usernameTemplate)
                        .serverIdentifierTraits()
                }
            } label: {
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    fieldLabel(String(localized: "Username", bundle: .module))
                    if let username = IMAPAccountSetupPresentation.usernamePreview(
                        usernameTemplate.wrappedValue, server: server, emailAddress: emailAddress
                    ) {
                        Text(verbatim: username)
                            .brevFont(.body)
                            .foregroundStyle(theme.textPrimary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .setupSectionSurface(theme: theme)
    }

    private func securityPicker(
        selection: Binding<MailServerTLSMode>
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            fieldLabel(String(localized: "Security", bundle: .module))
            Picker(String(localized: "Security", bundle: .module), selection: selection) {
                Text(verbatim: "TLS").tag(MailServerTLSMode.implicit)
                Text(verbatim: "STARTTLS").tag(MailServerTLSMode.startTLS)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private func authenticationPicker(
        selection: Binding<MailServerAuthentication>
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            fieldLabel(String(localized: "Authentication", bundle: .module))
            Picker(String(localized: "Authentication", bundle: .module), selection: selection) {
                ForEach(authenticationOptions, id: \.self) { option in
                    Text(verbatim: authenticationLabel(option)).tag(option)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }

    private func setupField<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            // The field carries the label for VoiceOver; the visible caption
            // above it would otherwise be read a second time.
            fieldLabel(title)
                .accessibilityHidden(true)
            #if os(iOS)
            // The system rounded-border style paints near-black boxes inside
            // the themed card in dark mode; use theme surfaces instead.
            content()
                .textFieldStyle(.plain)
                .accessibilityLabel(title)
                .setupFieldSurface(theme: theme)
            #else
            content()
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(title)
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(verbatim: title)
            .brevFont(.subheadline)
            .foregroundStyle(theme.textSecondary.color)
    }

    private var discoverySummary: String {
        guard let discovery else {
            return String(localized: "Enter your email, then choose Find settings.", bundle: .module)
        }

        switch discovery.source {
        case .builtInProfile:
            return String(localized: "Found settings for \(discovery.displayName ?? discovery.domain).", bundle: .module)
        case .providerAutoconfig:
            return String(localized: "Found your provider's settings.", bundle: .module)
        case .dnsSRV:
            return String(localized: "Found settings from your domain's DNS records.", bundle: .module)
        case .dnsMXProvider:
            let providerName = discovery.displayName ?? String(localized: "your provider", bundle: .module)
            return String(localized: "Found \(providerName) from your domain's mail records.", bundle: .module)
        case .manualFallback:
            if isAdvancedSetupExpanded {
                return String(localized: "Review the IMAP and SMTP settings before adding the account.", bundle: .module)
            }
            return String(
                localized: "Couldn't find settings automatically. Open Advanced setup to enter IMAP and SMTP details.",
                bundle: .module
            )
        }
    }

    private var serverFieldVisibility: IMAPAccountSetupPresentation.ServerFieldVisibility {
        IMAPAccountSetupPresentation.serverFieldVisibility(
            discovery: discovery,
            showServerFields: showServerFields,
            path: setupPath
        )
    }

    private var showsPasswordField: Bool {
        IMAPAccountSetupPresentation.showsPasswordField(
            path: setupPath,
            incomingAuthentication: incomingAuthentication
        )
    }

    // The offline preview shows the credential row but never accepts input there.
    private var passwordFocus: Field? {
        showsPasswordField && !isSettingsPreview ? .password : nil
    }

    private var showsAccountDetails: Bool {
        IMAPAccountSetupPresentation.showsAccountDetails(
            path: setupPath,
            isReauthentication: isReauthentication
        )
    }

    private var showsAdvancedServerFields: Bool {
        IMAPAccountSetupPresentation.showsAdvancedServerFields(
            isAdvancedSetupExpanded: isAdvancedSetupExpanded,
            visibility: serverFieldVisibility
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

    private var setupContentMaxWidth: CGFloat {
        #if os(iOS)
        560
        #else
        520
        #endif
    }

    private var canAddAccount: Bool {
        session.canUseIMAPAccountSetup && hasValidSettings
    }

    private var hasValidSettings: Bool {
        editedDiscovery != nil
            && IMAPAccountSetupPresentation.canSubmit(setupState)
    }

    private var canTestConnection: Bool {
        hasValidSettings
            && session.canValidateIMAPAccountSetup
            && !session.isSigningIn
            && !isTestingConnection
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

    private var nativeExchangeGuidance: IMAPAccountSetupPresentation.NativeExchangeGuidance? {
        if setupPath == .outlook {
            let seed = discovery
                ?? IMAPAccountSetupPresentation.skipDiscovery(for: .outlook, emailAddress: emailAddress)
            guard let seed else { return nil }
            return IMAPAccountSetupPresentation.nativeExchangeGuidance(
                for: seed,
                isNativeMicrosoftGraphAvailable: session.canStartNativeMicrosoftSignIn
            )
        }
        guard let discovery else { return nil }
        return IMAPAccountSetupPresentation.nativeExchangeGuidance(
            for: discovery,
            isNativeMicrosoftGraphAvailable: session.canStartNativeMicrosoftSignIn
        )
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

    /// Return in the Email field: run Find settings while the details are
    /// hidden, otherwise move on to the next field.
    private func submitEmail() {
        switch IMAPAccountSetupPresentation.emailSubmitAction(showsAccountDetails: showsAccountDetails) {
        case .findSettings:
            discover(asPath: .discovered, focusPasswordOnSuccess: true)
        case .advance:
            focusedField = .displayName
        }
    }

    /// Runs discovery only from Find settings (or one-shot re-auth).
    /// - Parameter focusPasswordOnSuccess: Moves focus to the password field
    ///   once the details are on screen, so Return flows from Email to Password.
    private func discover(
        asPath path: IMAPAccountSetupPresentation.SetupPath,
        focusPasswordOnSuccess: Bool = false
    ) {
        // Mark the probe before validation so its status section mounts and
        // the warning actually renders instead of being a silent no-op.
        didStartDiscoveryProbe = true
        let email = trimmed(emailAddress)
        if let validationMessage = IMAPAccountSetupPresentation.discoveryValidationMessage(
            emailAddress: email,
            isDiscoveryAvailable: session.canDiscoverIMAPSettings
        ) {
            localStatus = SetupStatus(
                message: validationMessage,
                tone: .warning
            )
            focusedField = .email
            return
        }
        localStatus = nil
        isDiscovering = true
        Task {
            defer { isDiscovering = false }
            do {
                let result = try await session.discoverIMAPSettings(
                    forEmailAddress: email
                )
                applyDiscovery(result, path: path == .manual ? .manual : resolvedPath(for: result, preferred: path))
                if focusPasswordOnSuccess, showsPasswordField {
                    // The password field mounts on the next render pass.
                    await Task.yield()
                    focusedField = passwordFocus ?? .displayName
                }
            } catch {
                applyDiscovery(
                    MailAccountAutodiscovery.manualFallback(forEmailAddress: email),
                    path: .manual
                )
                localStatus = SetupStatus(
                    message: AppSessionPresentation.signInErrorMessage(for: error),
                    tone: .warning
                )
            }
        }
    }

    private func applySkip(_ shortcut: IMAPAccountSetupPresentation.SkipShortcut) {
        didStartDiscoveryProbe = true
        let email = trimmed(emailAddress)
        if shortcut != .manual {
            guard MailAccountAutodiscovery.isValidEmailAddress(email) else {
                localStatus = SetupStatus(
                    message: String(
                        localized: "Enter a valid email address before skipping to \(shortcut.title).",
                        bundle: .module
                    ),
                    tone: .warning
                )
                focusedField = .email
                return
            }
        }

        let result: MailAccountDiscoveryResult
        if shortcut == .manual,
           !MailAccountAutodiscovery.isValidEmailAddress(email) {
            result = IMAPAccountSetupPresentation.manualBlankServers(
                forEmailAddress: email
            )
        } else if let discovered = IMAPAccountSetupPresentation.skipDiscovery(
            for: shortcut,
            emailAddress: email
        ) {
            result = discovered
        } else {
            localStatus = SetupStatus(
                message: String(localized: "Could not load \(shortcut.title) settings.", bundle: .module),
                tone: .warning
            )
            return
        }

        let path: IMAPAccountSetupPresentation.SetupPath = switch shortcut {
        case .google: .google
        case .outlook: .outlook
        case .manual: .manual
        }
        applyDiscovery(result, path: path)
        if shortcut == .manual {
            showServerFields = true
            isAdvancedSetupExpanded = true
        }
        localStatus = nil
    }

    private func useGoogleAppPassword() {
        incomingAuthentication = .appPassword
        outgoingAuthentication = .appPassword
        focusedField = passwordFocus
    }

    private func resolvedPath(
        for result: MailAccountDiscoveryResult,
        preferred: IMAPAccountSetupPresentation.SetupPath
    ) -> IMAPAccountSetupPresentation.SetupPath {
        if result.requiresManualReview {
            return .manual
        }
        if preferred == .discovered {
            return .discovered
        }
        return preferred
    }

    private func addAccount() {
        guard MailAccountAutodiscovery.isValidEmailAddress(emailAddress) else {
            localStatus = SetupStatus(
                message: String(localized: "Enter a valid email address before adding the account.", bundle: .module),
                tone: .warning
            )
            focusedField = .email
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
            displayName: displayName,
            password: password,
            discovery: discovery
        )
        Task {
            await session.signIn(with: request)
            if session.signInError == nil,
               session.backend != nil {
                onClose()
            } else if let signInError = session.signInError {
                localStatus = SetupStatus(
                    message: IMAPAccountSetupPresentation.setupFailureMessage(
                        forSessionSignInError: signInError
                    ),
                    tone: .danger
                )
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

    private func applyDiscovery(
        _ result: MailAccountDiscoveryResult,
        path: IMAPAccountSetupPresentation.SetupPath
    ) {
        editingOutlook = false
        discovery = result
        setupPath = path
        // Keep the common path clean: only auto-expand the server fields when
        // the result needs manual review or the user chose Manual.
        showServerFields = path == .manual || result.requiresManualReview
        #if os(macOS)
        if showServerFields { isAdvancedSetupExpanded = true }
        #endif
        if displayName.isEmpty,
           let discoveredName = result.displayName,
           path != .google, path != .outlook {
            // Don't overwrite with "Gmail"/"Outlook" brand from skip profiles.
            displayName = discoveredName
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
    }

    private func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct SetupStatus: Equatable {
    let message: String
    let tone: BrevInlineStatusTone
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

    @ViewBuilder
    func imapSetupTouchTarget() -> some View {
        #if os(iOS)
        frame(minHeight: 44)
            .contentShape(Rectangle())
        #else
        self
        #endif
    }

    func setupFieldSurface(theme: BrevTheme) -> some View {
        brevFont(.body)
            .foregroundStyle(theme.textPrimary.color)
            .padding(.horizontal, BrevSpacing.md)
            .frame(minHeight: 44)
            .background(theme.bgPrimary.color)
            .clipShape(RoundedRectangle(cornerRadius: BrevRadius.md))
            .overlay {
                RoundedRectangle(cornerRadius: BrevRadius.md)
                    .stroke(theme.border.color, lineWidth: 1)
            }
    }

    func setupSectionSurface(theme: BrevTheme) -> some View {
        padding(BrevSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: BrevRadius.lg, style: .continuous)
                    .fill(theme.bgSecondary.color)
            )
            .overlay {
                RoundedRectangle(cornerRadius: BrevRadius.lg, style: .continuous)
                    .strokeBorder(theme.border.color, lineWidth: 1)
            }
    }
}

struct OutlookRecoveryView<Details: View>: View {
    @Environment(\.brevTheme) private var theme
    let emailAddress: String
    let edit: (() -> Void)?
    let setUpManually: () -> Void
    @ViewBuilder let details: Details

    var body: some View {
        VStack(spacing: BrevSpacing.lg) {
            Image("MicrosoftMark", bundle: .module)
                .resizable()
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
            Text("Connect to Outlook", bundle: .module)
                .brevFont(.largeTitle)
                .foregroundStyle(theme.textPrimary.color)
            HStack {
                Text(verbatim: emailAddress)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(2)
                    .truncationMode(.middle)
                if let edit {
                    Button(String(localized: "Edit", bundle: .module), action: edit)
                        .buttonStyle(.borderless)
                        .imapSetupTouchTarget()
                }
            }
            BrevInlineStatus(
                message: String(
                    localized: "Microsoft sign-in isn’t available in this build. You can set up IMAP manually if your provider allows it.",
                    bundle: .module
                ),
                tone: .warning,
                lineLimit: nil
            )
            DisclosureGroup {
                details
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.top, BrevSpacing.sm)
            } label: {
                Text("Technical details", bundle: .module)
            }
            BrevButton("Set up manually", bundle: .module, expands: true) { setUpManually() }
                .imapSetupTouchTarget()
        }
        .frame(maxWidth: .infinity)
    }
}
