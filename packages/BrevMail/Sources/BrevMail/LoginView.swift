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

import BrevDesign
import BrevThemes
import SwiftUI

/// Brev-styled landing view shown when no account is signed in.
/// Account setup is driven by `AppSession.signIn()` when the app
/// target injects an interactive `LoginCoordinator`.
public struct LoginView: View {
    @Environment(\.brevTheme) private var theme
    @Bindable private var session: AppSession
    @State private var isShowingIMAPSetup = false
    @State private var isShowingJMAPSetup = false
    @State private var authenticationTask: Task<Void, Never>?
    @State private var nextAuthenticationTaskRequestID = 0
    @State private var activeAuthenticationTaskRequest: AuthenticationTaskRequest?
    @State private var hasTriedSignIn = false
    private let onAddAccount: (() -> Void)?

    private let closePicker: (() -> Void)?

    /// Creates the provider list, the first step of adding one more account.
    init(session: AppSession, otherAccount: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.session = session
        onAddAccount = otherAccount
        closePicker = onClose
    }

    public init(session: AppSession, onAddAccount: (() -> Void)? = nil) {
        self.session = session
        self.onAddAccount = onAddAccount
        closePicker = nil
    }

    public var body: some View {
        Group {
            if closePicker != nil {
                #if os(macOS)
                providerPicker
                    .frame(width: 440)
                    .background(theme.bgPrimary.color)
                #else
                landing
                    .interactiveDismissDisabled(isAuthenticationActionBlocked)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        if !isAuthenticationActionBlocked, let closePicker {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(String(localized: "Cancel", bundle: .module), action: closePicker)
                                    .brevBarButton()
                            }
                        }
                    }
                #endif
            } else {
                landing
            }
        }
        .onChange(of: session.signInError) { _, error in
            // The inline status appears without moving VoiceOver focus; say
            // it aloud so a failed restore or re-auth is not silent.
            if let error {
                AccessibilityNotification.Announcement(error).post()
            }
        }
        .sheet(isPresented: $isShowingIMAPSetup) {
            if let failedEmail = session.authFailedIMAPAccountEmail {
                if session.authFailureRequiresJMAPTokenUpdate {
                    JMAPAccountSetupView(
                        session: session,
                        initialEmailAddress: failedEmail,
                        onClose: { isShowingIMAPSetup = false }
                    )
                    .setupSheetAppearance(session: session, theme: theme)
                } else {
                    IMAPAccountSetupSheet(
                        session: session,
                        initialEmailAddress: failedEmail,
                        onClose: { isShowingIMAPSetup = false }
                    )
                    .setupSheetAppearance(session: session, theme: theme)
                }
            } else {
                MailAccountSetupSheet(
                    session: session,
                    initialProtocol: .imapSMTP,
                    onClose: { isShowingIMAPSetup = false }
                )
                .setupSheetAppearance(session: session, theme: theme)
            }
        }
        .sheet(isPresented: $isShowingJMAPSetup) {
            JMAPAccountSetupView(
                session: session,
                onClose: { isShowingJMAPSetup = false }
            )
            .setupSheetAppearance(session: session, theme: theme)
        }
    }

    private var landing: some View {
        GeometryReader { proxy in
            ZStack {
                BrevWindowSurfaceBackground(role: .mainWindow)
                    .ignoresSafeArea()
                ScrollView {
                    providerPicker
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollIndicators(.hidden)
            }
        }
        .brevWindowTranslucency(windowRole: .mainWindow)
    }

    private var offersEmailSetup: Bool {
        if session.canUseIMAPAccountSetup { return true }
        // A signed-out demo still has its own sample-mail action. Keep JMAP-only hosts on their native form.
        return !session.canUseJMAPAccountSetup && session.canDiscoverIMAPSettings
            && (onAddAccount != nil || session.canUseDemoAccount)
    }

    private var offersOtherAccount: Bool {
        offersEmailSetup || session.canUseJMAPAccountSetup || session.canUseInteractiveSignIn
    }

    private var emailOnly: Bool {
        offersEmailSetup && !session.canStartGoogleSignIn && !session.canStartMicrosoftSignIn
    }

    /// What Brev is for a new person, or what to do for one who adds an account.
    @ViewBuilder
    private var subtitle: some View {
        if closePicker == nil {
            Text("Your mail, calendar, contacts and tasks in one private app.", bundle: .module)
        } else if emailOnly {
            Text(verbatim: IMAPAccountSetupPresentation.emailFirstSubtitle)
        } else {
            Text("Choose your mail provider.", bundle: .module)
        }
    }

    private var providerPicker: some View {
        VStack(spacing: BrevSpacing.lg) {
            BrevBrandIcon(size: 72, cornerRadius: BrevRadius.lg)
            VStack(spacing: BrevSpacing.sm) {
                Text(closePicker == nil ? "Welcome to Brev" : "Add mail account", bundle: .module)
                    .brevFont(.largeTitle)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                subtitle
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .multilineTextAlignment(.center)
            restoreFailureStatus
            if session.canStartGoogleSignIn || session.canStartMicrosoftSignIn || offersOtherAccount {
                if closePicker == nil {
                    Text("Start with your mail account", bundle: .module)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, BrevSpacing.sm)
                        .padding(.bottom, -BrevSpacing.sm)
                }
                VStack(spacing: 0) {
                    if session.canStartGoogleSignIn {
                        providerRow("Google", icon: Image("GoogleMark", bundle: .module)) {
                            startAuthentication { await session.signInWithIMAPOAuthProvider(.google) }
                        }
                        .accessibilityHint(Text("Uses Google's secure sign-in to connect this mailbox.", bundle: .module))
                    }
                    if session.canStartMicrosoftSignIn {
                        if session.canStartGoogleSignIn { Divider() }
                        providerRow("Outlook", icon: Image("MicrosoftMark", bundle: .module)) {
                            startAuthentication { await session.signInWithIMAPOAuthProvider(.microsoft) }
                        }
                    }
                    if offersOtherAccount {
                        if session.canStartGoogleSignIn || session.canStartMicrosoftSignIn { Divider() }
                        providerRow(
                            emailOnly ? "Add by email" : "Other mail account",
                            icon: Image(systemName: "envelope")
                        ) {
                            if closePicker != nil, offersEmailSetup || session.canUseJMAPAccountSetup {
                                onAddAccount?()
                            } else if session.canUseJMAPAccountSetup && !session.canUseIMAPAccountSetup {
                                isShowingJMAPSetup = true
                            } else {
                                startAccountSetup()
                            }
                        }
                    }
                }
                .disabled(isAuthenticationActionBlocked)
                .background(theme.bgSecondary.color)
                #if os(iOS)
                    .clipShape(RoundedRectangle(cornerRadius: BrevRadius.lg, style: .continuous))
                #else
                    .clipShape(RoundedRectangle(cornerRadius: BrevRadius.md))
                    .overlay {
                        RoundedRectangle(cornerRadius: BrevRadius.md).strokeBorder(theme.border.color)
                    }
                #endif
            } else {
                Text(
                    "This version of Brev can't add mail accounts. Try the demo mailbox instead.",
                    bundle: .module
                )
                .brevFont(supportingFont)
                .foregroundStyle(theme.textSecondary.color)
            }
            if session.canUseIMAPAccountSetup, LoginViewPresentation.showsGoogleUnavailableNotice(
                googleConfigIsInvalid: session.googleOAuthConfigIsInvalid,
                hasSignInError: session.signInError != nil
            ) {
                Text(
                    "This version of Brev can't sign in with Google. You can still add a Gmail account with an app password.",
                    bundle: .module
                )
                .brevFont(.callout)
                .foregroundStyle(theme.textSecondary.color)
            }
            if isAuthenticationActionBlocked {
                connectingStatusLabel
                cancelSignInButton
            } else if closePicker == nil {
                secondaryActions
                privacyNote
            } else {
                // iOS has Cancel in the navigation bar.
                #if os(macOS)
                if let closePicker {
                    AccountSetupLink(String(localized: "Cancel", bundle: .module), action: closePicker)
                        .keyboardShortcut(.cancelAction)
                }
                #endif
            }
        }
        // The page is as tall as the window. Without this the stack shares that
        // height between its rows and cuts the text at the first line.
        .fixedSize(horizontal: false, vertical: true)
        #if os(iOS)
            .padding(BrevSpacing.lg)
        #else
            .padding(BrevSpacing.xxl)
        #endif
            .frame(maxWidth: 440)
            .background(theme.bgPrimary.color, in: RoundedRectangle(cornerRadius: BrevRadius.lg))
    }

    private func providerRow(_ title: LocalizedStringKey, icon: Image, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: BrevSpacing.lg) {
                icon.resizable().scaledToFit().frame(width: 23, height: 23).accessibilityHidden(true)
                Text(title, bundle: .module).brevFont(.headline)
                Spacer()
                Image(systemName: "chevron.right")
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, BrevSpacing.lg)
            .padding(.vertical, BrevSpacing.sm)
            .frame(minHeight: 52)
            .foregroundStyle(theme.textPrimary.color)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var supportingFont: BrevFont {
        #if os(iOS)
        .callout
        #else
        .caption
        #endif
    }

    private func startAccountSetup() {
        if let onAddAccount, offersEmailSetup {
            // Offline preview sessions can discover settings without a live
            // provisioning coordinator. Keep the manual form reachable there.
            onAddAccount()
        } else if offersEmailSetup {
            isShowingIMAPSetup = true
        } else if session.canUseInteractiveSignIn {
            startAuthentication {
                await session.signIn()
            }
        }
    }

    private var connectingStatusLabel: some View {
        Label {
            Text("Connecting to your mailbox…", bundle: .module)
        } icon: {
            ProgressView()
                .controlSize(.small)
        }
        .brevFont(.caption)
        .foregroundStyle(theme.textSecondary.color)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var cancelSignInButton: some View {
        if session.isSigningIn {
            BrevButton("Cancel Sign-In", style: .tertiary, bundle: .module) {
                cancelAuthentication()
            }
            .loginTouchTarget()
        }
    }

    private func startAuthentication(
        _ operation: @escaping @MainActor () async -> Void
    ) {
        authenticationTask?.cancel()
        hasTriedSignIn = true
        nextAuthenticationTaskRequestID += 1
        let request = AuthenticationTaskRequest(id: nextAuthenticationTaskRequestID)
        activeAuthenticationTaskRequest = request
        authenticationTask = Task { @MainActor in
            let previousAccounts = Set(session.backends.keys)
            await operation()
            guard AuthenticationTaskResponsePolicy.canClear(
                completedRequest: request,
                activeRequest: activeAuthenticationTaskRequest
            ) else { return }
            // Cancelling browser sign-in also clears the error. Only dismiss for a new account.
            if let closePicker, session.backends.keys.contains(where: { !previousAccounts.contains($0) }) {
                closePicker()
            }
            activeAuthenticationTaskRequest = nil
            authenticationTask = nil
        }
    }

    private func cancelAuthentication() {
        activeAuthenticationTaskRequest = nil
        authenticationTask?.cancel()
        authenticationTask = nil
        session.cancelSignIn()
    }

    // MARK: - Secondary actions

    @ViewBuilder
    private var restoreFailureStatus: some View {
        // While adding one more account, only a failure from this sheet counts.
        if let error = session.signInError, closePicker == nil || hasTriedSignIn {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                BrevInlineStatus(
                    message: error,
                    tone: .danger,
                    actionTitle: restoreFailureActionTitle,
                    onAction: restoreFailureAction,
                    lineLimit: nil
                )
                .loginTouchTarget()

                if let guidance = IMAPAccountSetupPresentation.reauthenticationGuidance(
                    emailAddress: session.authFailedIMAPAccountEmail
                ) {
                    BrevInlineStatus(
                        message: guidance,
                        tone: .info,
                        lineLimit: nil
                    )
                    .loginTouchTarget()
                }
            }
            .brevInlineStatusPlacement(.form)
        }
    }

    private var restoreFailureActionTitle: String? {
        switch LoginViewPresentation.recoveryAction(
            failedEmail: session.authFailedIMAPAccountEmail,
            canRetry: session.canRetrySessionRestore,
            canUseGoogleIMAPFallback: session.canUseGoogleIMAPFallback,
            googleReauthentication: session.canStartGoogleReauthentication,
            canUseMicrosoftIMAPFallback: session.canUseMicrosoftIMAPFallback,
            microsoftReauthentication: session.canStartMicrosoftReauthentication
        ) {
        case .googleIMAPFallback:
            return String(localized: "Connect with IMAP Instead", bundle: .module)
        case .googleReauthentication:
            return String(localized: "Sign in with Google again", bundle: .module)
        case .microsoftIMAPFallback:
            return String(localized: "Connect with IMAP Instead", bundle: .module)
        case .microsoftReauthentication:
            return String(localized: "Sign in with Microsoft again", bundle: .module)
        case .updatePassword:
            return String(localized: "Update Password", bundle: .module)
        case .retry:
            return String(localized: "Try Again", bundle: .module)
        case nil:
            return nil
        }
    }

    private var restoreFailureAction: (() -> Void)? {
        switch LoginViewPresentation.recoveryAction(
            failedEmail: session.authFailedIMAPAccountEmail,
            canRetry: session.canRetrySessionRestore,
            canUseGoogleIMAPFallback: session.canUseGoogleIMAPFallback,
            googleReauthentication: session.canStartGoogleReauthentication,
            canUseMicrosoftIMAPFallback: session.canUseMicrosoftIMAPFallback,
            microsoftReauthentication: session.canStartMicrosoftReauthentication
        ) {
        case .googleIMAPFallback:
            return {
                startAuthentication {
                    await session.signInWithGoogleIMAPFallback()
                }
            }
        case .googleReauthentication:
            return {
                startAuthentication {
                    await session.signInWithIMAPOAuthProvider(.google)
                }
            }
        case .microsoftIMAPFallback:
            return {
                startAuthentication {
                    await session.signInWithMicrosoftIMAPFallback()
                }
            }
        case .microsoftReauthentication:
            return {
                startAuthentication {
                    await session.signInWithIMAPOAuthProvider(.microsoft)
                }
            }
        case .updatePassword:
            return { isShowingIMAPSetup = true }
        case .retry:
            return { Task { await session.restoreAllAccounts() } }
        case nil:
            return nil
        }
    }

    @ViewBuilder
    private var secondaryActions: some View {
        if session.canUseDemoAccount {
            BrevButton("Preview Brev with Sample Mail", style: .tertiary, bundle: .module, expands: true) {
                Task { await session.signInWithDemo() }
            }
            .disabled(isAuthenticationActionBlocked)
            .loginTouchTarget()
            .accessibilityHint(Text("Opens a local sample mailbox without connecting an account.", bundle: .module))
        }
    }

    // MARK: - Privacy

    private var privacyNote: some View {
        Label {
            Text(
                "Your sign-in stays in the keychain. Brev connects directly to your mail provider.",
                bundle: .module
            )
            .brevFont(supportingFont)
            .foregroundStyle(theme.textTertiary.color)
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "lock.fill")
                .foregroundStyle(theme.textTertiary.color)
        }
        .accessibilityElement(children: .combine)
    }

    private var isAuthenticationActionBlocked: Bool {
        session.isSigningIn || session.isRestoringSession || session.isSigningOut
    }
}

/// The Brev app-icon tile rendered as an in-UI brand mark from the package's
/// shared asset catalog. Used on welcome and account-setup surfaces instead of
/// a generic envelope SF Symbol.
struct BrevBrandIcon: View {
    var size: CGFloat
    var cornerRadius: CGFloat

    var body: some View {
        Image(LoginViewPresentation.brandIconAssetName, bundle: .module)
            .resizable()
            .interpolation(.high)
            .aspectRatio(1, contentMode: .fit)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .accessibilityHidden(true)
    }
}

public enum LoginViewPresentation {
    /// The two compositions used by the adaptive onboarding surface.
    public enum Layout: Equatable, Sendable {
        case compact
        case wide
    }

    /// The single repair action shown for a failed session restore.
    public enum RecoveryAction: Equatable, Sendable {
        case googleIMAPFallback
        case googleReauthentication
        case microsoftIMAPFallback
        case microsoftReauthentication
        case updatePassword
        case retry
    }

    /// Width at which the onboarding has enough room for brand and actions
    /// to sit side by side without compromising readability.
    public static func layout(for width: CGFloat) -> Layout {
        width >= 700 ? .wide : .compact
    }

    /// Chooses one recovery action so a failed restore never presents duplicate
    /// retry/update controls. Native Gmail and Microsoft Graph accounts are
    /// repaired through OAuth sign-in because a password cannot restore their
    /// OAuth grant.
    public static func recoveryAction(
        failedEmail: String?,
        canRetry: Bool,
        canUseGoogleIMAPFallback: Bool = false,
        googleReauthentication: Bool = false,
        canUseMicrosoftIMAPFallback: Bool = false,
        microsoftReauthentication: Bool = false
    ) -> RecoveryAction? {
        if canUseGoogleIMAPFallback {
            return .googleIMAPFallback
        }
        if canUseMicrosoftIMAPFallback {
            return .microsoftIMAPFallback
        }
        if failedEmail != nil, googleReauthentication {
            return .googleReauthentication
        }
        if failedEmail != nil, microsoftReauthentication {
            return .microsoftReauthentication
        }
        if failedEmail != nil {
            return .updatePassword
        }
        if canRetry {
            return .retry
        }
        return nil
    }

    /// Whether the login page explains that Google sign-in is unavailable in
    /// this build. A pending sign-in or restore error takes priority so the two
    /// messages never stack. The build-time client ID requirement is
    /// developer detail and lives in `docs/release.md`, not in the UI.
    public static func showsGoogleUnavailableNotice(
        googleConfigIsInvalid: Bool,
        hasSignInError: Bool
    ) -> Bool {
        googleConfigIsInvalid && !hasSignInError
    }

    /// Package resource name of the Brev app-icon tile shown as the
    /// welcome-screen brand mark.
    public static let brandIconAssetName = "BrevAppIcon"
}

private extension View {
    @ViewBuilder
    func loginTouchTarget() -> some View {
        #if os(iOS)
        frame(minHeight: 44)
            .contentShape(Rectangle())
        #else
        self
        #endif
    }
}

private extension View {
    /// Sheets get the persisted theme and color scheme on iOS, where a pinned
    /// theme must also pin the sheet's color scheme; macOS keeps the plain
    /// theme environment.
    @ViewBuilder
    func setupSheetAppearance(session: AppSession, theme: BrevTheme) -> some View {
        #if os(iOS)
        brevRootAppearance(session: session)
        #else
        brevTheme(theme)
        #endif
    }
}
