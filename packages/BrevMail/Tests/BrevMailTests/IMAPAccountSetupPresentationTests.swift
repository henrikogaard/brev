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
@testable import BrevMail
import SwiftUI
import Testing

@Suite("IMAPAccountSetupPresentation")
struct IMAPAccountSetupPresentationTests {
    @Test("only unavailable Microsoft authorization offers the Outlook recovery screen")
    func outlookRecovery() {
        for provider in [IMAPOAuthProvider.microsoft, .google] {
            for enabled in [true, false] {
                let action = IMAPAccountSetupPresentation.OAuthAction(
                    provider: provider, title: "Sign in", isEnabled: enabled, helpText: "Help"
                )
                #expect(action.needsOutlookRecovery == (provider == .microsoft && !enabled))
            }
        }
    }

    @Test("Username previews resolve edited templates without changing the configured server")
    func usernamePreview() throws {
        let email = "first@example.org"
        let server = try #require(MailAccountAutodiscovery.manualFallback(forEmailAddress: email).incoming)
        func preview(_ template: String, for address: String) -> String? {
            IMAPAccountSetupPresentation.usernamePreview(template, server: server, emailAddress: address)
        }
        #expect(preview("", for: " first@example.org ") == email)
        #expect(preview("%EMAILADDRESS%", for: "new@example.org") == "new@example.org")
        #expect(preview(" %LOCALPART% ", for: email) == "first")
        #expect(preview("custom", for: email) == "custom")
        #expect(preview("%EMAILADDRESS%", for: "") == nil)
        #expect(server.usernameTemplate == "%EMAILADDRESS%")
    }

    @Test("privacy disclosure explains DNS and full email autoconfig probes")
    func privacyDisclosureExplainsAutodiscoveryNetworkScope() {
        let disclosure = IMAPAccountSetupPresentation.privacyDisclosure

        #expect(disclosure.localizedCaseInsensitiveContains("DNS"))
        #expect(disclosure.localizedCaseInsensitiveContains("domain"))
        #expect(disclosure.localizedCaseInsensitiveContains("full email address"))
    }

    @Test("first setup step stays email-first and avoids server jargon")
    func firstSetupStepStaysEmailFirst() {
        let subtitle = IMAPAccountSetupPresentation.emailFirstSubtitle

        #expect(subtitle.localizedCaseInsensitiveContains("email"))
        #expect(subtitle.localizedCaseInsensitiveContains("find"))
        #expect(!subtitle.localizedCaseInsensitiveContains("IMAP"))
        #expect(!subtitle.localizedCaseInsensitiveContains("SMTP"))
        #expect(!subtitle.localizedCaseInsensitiveContains("skip"))
    }

    @Test("connection test status copy explains non-persisting validation")
    func connectionTestStatusCopyExplainsNonPersistingValidation() {
        #expect(IMAPAccountSetupPresentation.connectionTestSuccessMessage.localizedCaseInsensitiveContains("IMAP"))
        #expect(IMAPAccountSetupPresentation.connectionTestSuccessMessage.localizedCaseInsensitiveContains("SMTP"))
        #expect(IMAPAccountSetupPresentation.connectionTestSuccessMessage.localizedCaseInsensitiveContains("No account"))
        #expect(IMAPAccountSetupPresentation.connectionTestUnavailableMessage.localizedCaseInsensitiveContains("not available"))
    }

    @Test("the provider list is skipped when it would hold one choice")
    func firstStep() {
        func step(_ provider: Bool, _ email: Bool, _ jmap: Bool) -> IMAPAccountSetupPresentation.Step {
            IMAPAccountSetupPresentation.firstStep(
                offersProviderSignIn: provider, offersEmailSetup: email, offersJMAP: jmap
            )
        }
        #expect(step(true, true, true) == .providers)
        #expect(step(true, false, false) == .providers)
        #expect(step(false, true, true) == .address)
        #expect(step(false, false, true) == .servers)
        // Nothing to choose: the list explains that setup is unavailable.
        #expect(step(false, false, false) == .providers)
    }

    @Test("settings that need no review go to the password, all others to the server details")
    func stepAfterLookup() throws {
        func step(
            _ path: IMAPAccountSetupPresentation.SetupPath,
            _ authentication: MailServerAuthentication,
            provider: Bool = false
        ) -> IMAPAccountSetupPresentation.Step {
            IMAPAccountSetupPresentation.step(
                after: path, incomingAuthentication: authentication, offersProviderSignIn: provider
            )
        }
        #expect(step(.discovered, .password) == .signIn)
        #expect(step(.discovered, .appPassword) == .signIn)
        #expect(step(.google, .xoauth2, provider: true) == .signIn)
        // Brev cannot answer these, so the user has to choose another way in.
        #expect(step(.discovered, .encryptedPassword) == .servers)
        #expect(step(.discovered, .xoauth2) == .servers)
        #expect(step(.manual, .password) == .servers)

        // fastmail → messagingengine MX is a confident match (no manual review).
        let discovery = try #require(
            MailAccountAutodiscovery.providerResult(
                forMXRecords: [MailMXRecord(preference: 5, exchange: "in1-smtp.messagingengine.com")],
                emailAddress: "henrik@example.com"
            )
        )
        #expect(!discovery.requiresManualReview)
        #expect(IMAPAccountSetupPresentation.signInTitle(for: discovery).contains("Fastmail"))
        #expect(MailAccountAutodiscovery.manualFallback(forEmailAddress: "person@example.org").requiresManualReview)
    }

    @Test("the username follows the address until another name is typed")
    func usernameField() throws {
        let server = try #require(MailAccountAutodiscovery.manualFallback(forEmailAddress: "first@example.org").incoming)
        var template = "%EMAILADDRESS%"
        func field(_ address: String) -> Binding<String> {
            IMAPAccountSetupPresentation.usernameBinding(
                Binding(get: { template }, set: { template = $0 }), server: server, emailAddress: address
            )
        }
        #expect(field("first@example.org").wrappedValue == "first@example.org")
        #expect(field("").wrappedValue.isEmpty)

        field("first@example.org").wrappedValue = "maria"
        #expect(template == "maria")
        #expect(field("other@example.org").wrappedValue == "maria")

        // Clearing the field leaves it empty instead of filling it in again.
        field("first@example.org").wrappedValue = ""
        #expect(field("first@example.org").wrappedValue.isEmpty)

        field("first@example.org").wrappedValue = "first@example.org"
        #expect(template == "%EMAILADDRESS%")
    }

    @Test("a password repair waits for the lookup only where the provider signs in")
    func providerSignInAddresses() {
        #expect(IMAPAccountSetupPresentation.usesProviderSignIn(emailAddress: "person@gmail.com"))
        #expect(IMAPAccountSetupPresentation.usesProviderSignIn(emailAddress: "person@outlook.com"))
        #expect(!IMAPAccountSetupPresentation.usesProviderSignIn(emailAddress: "person@fastmail.com"))
        #expect(!IMAPAccountSetupPresentation.usesProviderSignIn(emailAddress: "person@example.org"))
    }

    @Test("a malformed address is explained with an example")
    func invalidEmailMessage() {
        #expect(IMAPAccountSetupPresentation.invalidEmailMessage.localizedCaseInsensitiveContains("valid email"))
        #expect(IMAPAccountSetupPresentation.invalidEmailMessage.contains("@"))
    }

    @Test("skip shortcuts seed Google Outlook and manual IMAP/SMTP")
    func skipShortcutsSeedProviderServers() throws {
        let google = try #require(
            IMAPAccountSetupPresentation.skipDiscovery(for: .google, emailAddress: "person@gmail.com")
        )
        #expect(google.source == .builtInProfile)
        #expect(google.incoming?.host == "imap.gmail.com")
        #expect(google.incoming?.authentication == .xoauth2)

        let outlook = try #require(
            IMAPAccountSetupPresentation.skipDiscovery(for: .outlook, emailAddress: "person@outlook.com")
        )
        #expect(outlook.source == .builtInProfile)
        #expect(outlook.incoming?.authentication == .xoauth2)

        let manual = try #require(
            IMAPAccountSetupPresentation.skipDiscovery(for: .manual, emailAddress: "person@example.org")
        )
        #expect(manual.source == .manualFallback)
        #expect(manual.requiresManualReview)
    }

    @Test("invalid manual setup leaves server hosts blank for user entry")
    func invalidManualSetupLeavesServerHostsBlank() {
        let manual = IMAPAccountSetupPresentation.manualBlankServers(
            forEmailAddress: ""
        )

        #expect(manual.source == .manualFallback)
        #expect(manual.incoming?.host == "")
        #expect(manual.outgoing?.host == "")
        #expect(manual.incoming?.port == 993)
        #expect(manual.outgoing?.port == 587)
    }

    @Test("Google path shows OAuth primary and app-password secondary")
    func googlePathShowsOAuthPrimaryAndAppPasswordSecondary() throws {
        let discovery = try #require(
            IMAPAccountSetupPresentation.skipDiscovery(for: .google, emailAddress: "person@gmail.com")
        )
        #expect(IMAPAccountSetupPresentation.showsOAuthPrimary(
            path: .google,
            discovery: discovery,
            incomingAuthentication: .xoauth2
        ))
        #expect(IMAPAccountSetupPresentation.showsGoogleAppPasswordSecondary(
            path: .google,
            discovery: discovery,
            incomingAuthentication: .xoauth2
        ))
        #expect(!IMAPAccountSetupPresentation.showsPasswordField(
            path: .google,
            incomingAuthentication: .xoauth2
        ))
        #expect(IMAPAccountSetupPresentation.showsPasswordField(
            path: .google,
            incomingAuthentication: .appPassword
        ))
    }

    @Test("setup auth errors explain credentials instead of stale session sign-in")
    func setupAuthErrorsExplainCredentialsInsteadOfStaleSessionSignIn() {
        let message = IMAPAccountSetupPresentation.setupFailureMessage(
            forSessionSignInError: MailBackendError.authenticationRequired.localizedDescription
        )

        #expect(message.localizedCaseInsensitiveContains("credentials"))
        #expect(message.localizedCaseInsensitiveContains("app password"))
        #expect(!message.localizedCaseInsensitiveContains("sign in again"))
    }

    @Test("connection test auth errors explain the account credentials")
    func connectionTestAuthErrorsExplainAccountCredentials() {
        let message = IMAPAccountSetupPresentation.connectionTestFailureMessage(
            for: IMAPClientError.authenticationFailed("A2 NO authentication failed")
        )

        #expect(message.localizedCaseInsensitiveContains("IMAP authentication failed"))
        #expect(message.localizedCaseInsensitiveContains("app password"))
    }

    @Test("unavailable discovery explains manual setup remains available")
    func unavailableDiscoveryExplainsManualSetupRemainsAvailable() {
        let message = IMAPAccountSetupPresentation.discoveryUnavailableMessage

        #expect(message.localizedCaseInsensitiveContains("automatic"))
        #expect(message.localizedCaseInsensitiveContains("manual"))
        #expect(!message.localizedCaseInsensitiveContains("valid email"))
    }

    @Test("incoming STARTTLS no longer blocks account submission")
    func incomingSTARTTLSNoLongerBlocksSubmission() {
        let state = IMAPAccountSetupPresentation.State(
            emailAddress: "person@example.org",
            password: "app-password",
            incomingHost: "imap.example.org",
            incomingPort: "143",
            incomingTLSMode: .startTLS,
            outgoingHost: "smtp.example.org",
            outgoingPort: "587"
        )

        #expect(IMAPAccountSetupPresentation.canSubmit(state))
    }

    @Test("invalid server ports still block account submission")
    func invalidServerPortsStillBlockSubmission() {
        let state = IMAPAccountSetupPresentation.State(
            emailAddress: "person@example.org",
            password: "app-password",
            incomingHost: "imap.example.org",
            incomingPort: "not-a-port",
            incomingTLSMode: .implicit,
            outgoingHost: "smtp.example.org",
            outgoingPort: "587"
        )

        #expect(!IMAPAccountSetupPresentation.canSubmit(state))
    }

    @Test("pasted whitespace around account settings does not block submission")
    func pastedWhitespaceAroundAccountSettingsDoesNotBlockSubmission() {
        let state = IMAPAccountSetupPresentation.State(
            emailAddress: " person@example.org ",
            password: "app-password",
            incomingHost: " imap.example.org ",
            incomingPort: " 993 ",
            incomingTLSMode: .implicit,
            outgoingHost: " smtp.example.org ",
            outgoingPort: " 587 "
        )

        #expect(IMAPAccountSetupPresentation.canSubmit(state))
    }

    @Test("zero port and malformed hosts block account submission")
    func zeroPortAndMalformedHostsBlockSubmission() {
        let zeroPort = IMAPAccountSetupPresentation.State(
            emailAddress: "person@example.org",
            password: "app-password",
            incomingHost: "imap.example.org",
            incomingPort: "0",
            incomingTLSMode: .implicit,
            outgoingHost: "smtp.example.org",
            outgoingPort: "587"
        )
        let hostWithWhitespace = IMAPAccountSetupPresentation.State(
            emailAddress: "person@example.org",
            password: "app-password",
            incomingHost: "imap example.org",
            incomingPort: "993",
            incomingTLSMode: .implicit,
            outgoingHost: "smtp.example.org",
            outgoingPort: "587"
        )

        #expect(!IMAPAccountSetupPresentation.canSubmit(zeroPort))
        #expect(!IMAPAccountSetupPresentation.canSubmit(hostWithWhitespace))
    }

    @Test("host unsafe manual servers block account submission")
    func hostUnsafeManualServersBlockSubmission() {
        let state = IMAPAccountSetupPresentation.State(
            emailAddress: "person@example.org",
            password: "app-password",
            incomingHost: "imap_example.org",
            incomingPort: "993",
            incomingTLSMode: .implicit,
            outgoingHost: "smtp.example.org",
            outgoingPort: "587"
        )

        #expect(!IMAPAccountSetupPresentation.canSubmit(state))
    }

    @Test("invalid email address blocks account submission")
    func invalidEmailAddressBlocksSubmission() {
        let state = IMAPAccountSetupPresentation.State(
            emailAddress: "not-an-email",
            password: "app-password",
            incomingHost: "imap.example.org",
            incomingPort: "993",
            incomingTLSMode: .implicit,
            outgoingHost: "smtp.example.org",
            outgoingPort: "587"
        )

        #expect(!IMAPAccountSetupPresentation.canSubmit(state))
    }

    @Test("passwords containing NUL block account submission")
    func passwordsContainingNULBlockSubmission() {
        let state = IMAPAccountSetupPresentation.State(
            emailAddress: "person@example.org",
            password: "app\u{0}password",
            incomingHost: "imap.example.org",
            incomingPort: "993",
            incomingTLSMode: .implicit,
            outgoingHost: "smtp.example.org",
            outgoingPort: "587"
        )

        #expect(!IMAPAccountSetupPresentation.canSubmit(state))
        #expect(IMAPAccountSetupPresentation.credentialWarning(state)?.contains("invalid") == true)
    }

    @Test("unsafe username templates block account submission")
    func unsafeUsernameTemplatesBlockSubmission() {
        let state = IMAPAccountSetupPresentation.State(
            emailAddress: "person@example.org",
            password: "app-password",
            incomingHost: "imap.example.org",
            incomingPort: "993",
            incomingTLSMode: .implicit,
            incomingUsernameTemplate: "%EMAILADDRESS%\nBAD",
            outgoingHost: "smtp.example.org",
            outgoingPort: "587",
            outgoingUsernameTemplate: "%EMAILADDRESS%"
        )

        #expect(!IMAPAccountSetupPresentation.canSubmit(state))
        #expect(IMAPAccountSetupPresentation.usernameTemplateWarning(state)?.contains("username") == true)
    }

    @Test("setup request trims address and display name while preserving password secret")
    func setupRequestTrimsAddressAndDisplayNameWhilePreservingPasswordSecret() {
        let discovery = MailAccountAutodiscovery.manualFallback(
            forEmailAddress: "person@example.org"
        )

        let request = IMAPAccountSetupPresentation.setupRequest(
            emailAddress: " Person@Example.ORG ",
            displayName: "  Person Example  ",
            password: " app-password-with-edge-space ",
            discovery: discovery
        )

        #expect(request.emailAddress == "Person@Example.ORG")
        #expect(request.displayName == "Person Example")
        #expect(request.password == " app-password-with-edge-space ")
        #expect(request.discovery == discovery)
    }

    @Test("edited discovery follows the current email address domain")
    func editedDiscoveryFollowsCurrentEmailAddressDomain() throws {
        let previousDiscovery = MailAccountAutodiscovery.manualFallback(
            forEmailAddress: "person@old.example"
        )
        let state = IMAPAccountSetupPresentation.State(
            emailAddress: " person@new.example ",
            password: "app-password",
            incomingHost: "imap.new.example",
            incomingPort: "993",
            incomingTLSMode: .implicit,
            outgoingHost: "smtp.new.example",
            outgoingPort: "587"
        )

        let edited = try #require(
            IMAPAccountSetupPresentation.editedDiscovery(
                state: state,
                baseDiscovery: previousDiscovery
            )
        )

        #expect(edited.domain == "new.example")
        #expect(edited.source == previousDiscovery.source)
        #expect(edited.incoming?.host == "imap.new.example")
        #expect(edited.outgoing?.host == "smtp.new.example")
    }

    @Test("host unsafe email domains block account submission")
    func hostUnsafeEmailDomainsBlockSubmission() {
        let state = IMAPAccountSetupPresentation.State(
            emailAddress: "person@example_org.com",
            password: "app-password",
            incomingHost: "imap.example.org",
            incomingPort: "993",
            incomingTLSMode: .implicit,
            outgoingHost: "smtp.example.org",
            outgoingPort: "587"
        )

        #expect(!IMAPAccountSetupPresentation.canSubmit(state))
    }

    @Test("unsupported authentication modes block account submission")
    func unsupportedAuthenticationModesBlockSubmission() {
        let state = IMAPAccountSetupPresentation.State(
            emailAddress: "person@outlook.com",
            password: "app-password",
            incomingHost: "imap.example.org",
            incomingPort: "993",
            incomingTLSMode: .implicit,
            incomingAuthentication: .xoauth2,
            outgoingHost: "smtp.example.org",
            outgoingPort: "587",
            outgoingAuthentication: .password
        )

        #expect(!IMAPAccountSetupPresentation.canSubmit(state))
        #expect(IMAPAccountSetupPresentation.authenticationWarning(state)?.contains("OAuth2") == true)
        #expect(IMAPAccountSetupPresentation.authenticationWarning(state)?.contains("Microsoft") == true)
        let unavailable = IMAPAccountSetupPresentation.authenticationWarning(state, oauthAvailable: false)
        #expect(unavailable?.contains("OAuth2 sign-in is unavailable") == true)
        #expect(unavailable?.contains("Sign in with Microsoft") == false)
    }

    @Test("encrypted-password guidance explains how to edit the account settings")
    func encryptedPasswordGuidanceExplainsHowToEditTheAccountSettings() {
        let state = IMAPAccountSetupPresentation.State(
            emailAddress: "person@example.org",
            password: "app-password",
            incomingHost: "imap.example.org",
            incomingPort: "993",
            incomingTLSMode: .implicit,
            incomingAuthentication: .encryptedPassword,
            outgoingHost: "smtp.example.org",
            outgoingPort: "587",
            outgoingAuthentication: .password
        )

        let warning = IMAPAccountSetupPresentation.authenticationWarning(state)

        #expect(warning?.contains("Change") == true)
        #expect(warning?.contains("TLS/STARTTLS") == true)
    }

    @Test("discovered iCloud profile explains app-specific password and where to create one")
    func discoveredICloudProfileExplainsAppSpecificPassword() throws {
        let discovery = try #require(
            MailAccountAutodiscovery.profile(forEmailAddress: "person@icloud.com")
        )

        #expect(discovery.incoming?.authentication == .appPassword)
        let guidance = IMAPAccountSetupPresentation.appPasswordGuidance(providerName: discovery.displayName)

        #expect(guidance.localizedCaseInsensitiveContains("app-specific password"))
        #expect(guidance.localizedCaseInsensitiveContains("appleid.apple.com"))
    }

    @Test("iCloud app-password guidance exposes Apple ID action")
    func iCloudAppPasswordGuidanceExposesAppleIDAction() throws {
        let url = try #require(
            IMAPAccountSetupPresentation.appPasswordHelpURL(providerName: "iCloud Mail")
        )
        let title = try #require(
            IMAPAccountSetupPresentation.appPasswordHelpActionTitle(providerName: "iCloud Mail")
        )

        #expect(url.host == "appleid.apple.com")
        #expect(title.localizedCaseInsensitiveContains("app-specific password"))
        #expect(IMAPAccountSetupPresentation.appPasswordHelpURL(providerName: "Fastmail") == nil)
        #expect(IMAPAccountSetupPresentation.appPasswordHelpURL(providerName: "Gmail")?.host == "myaccount.google.com")
    }

    @Test("iCloud reauthentication guidance points to app-specific password")
    func iCloudReauthenticationGuidancePointsToAppSpecificPassword() throws {
        let guidance = try #require(
            IMAPAccountSetupPresentation.reauthenticationGuidance(emailAddress: "person@icloud.com")
        )

        #expect(guidance.localizedCaseInsensitiveContains("iCloud"))
        #expect(guidance.localizedCaseInsensitiveContains("app-specific password"))
        #expect(IMAPAccountSetupPresentation.reauthenticationGuidance(emailAddress: "person@example.org") == nil)
    }

    @Test("Microsoft sign-in without the native connector asks for IMAP access")
    func microsoftProfilesWithoutGraph() throws {
        let discovery = try #require(
            MailAccountAutodiscovery.profile(forEmailAddress: "person@outlook.com")
        )

        let action = try #require(
            IMAPAccountSetupPresentation.oauthAction(
                for: discovery,
                isOAuthSetupAvailable: true,
                configuration: OAuthClientConfiguration(microsoftClientID: "ms-client")
            )
        )
        #expect(action.isEnabled)
        #expect(action.helpText == "Brev will open Microsoft sign-in and request IMAP/SMTP access for this mailbox.")
    }

    @Test("explicit Google shortcut keeps custom Workspace domain while using Gmail servers")
    func googleShortcutSupportsWorkspaceCustomDomain() throws {
        let discovery = try #require(
            IMAPAccountSetupPresentation.skipDiscovery(
                for: .google,
                emailAddress: "person@example.edu"
            )
        )

        #expect(discovery.domain == "example.edu")
        #expect(discovery.displayName == "Gmail")
        #expect(discovery.incoming?.host == "imap.gmail.com")
        #expect(discovery.outgoing?.host == "smtp.gmail.com")
        #expect(discovery.incoming?.authentication == .xoauth2)
    }

    @Test("configured Google OAuth profile exposes enabled browser action")
    func configuredGoogleOAuthProfileExposesEnabledBrowserAction() throws {
        let discovery = try #require(
            MailAccountAutodiscovery.profile(forEmailAddress: "person@gmail.com")
        )

        let action = try #require(
            IMAPAccountSetupPresentation.oauthAction(
                for: discovery,
                isOAuthSetupAvailable: true,
                configuration: OAuthClientConfiguration(googleClientID: "google-client")
            )
        )

        #expect(action.provider == .google)
        #expect(action.title == "Sign in with Google")
        #expect(action.isEnabled)
        #expect(action.helpText.localizedCaseInsensitiveContains("Google sign-in"))
        #expect(action.helpText.localizedCaseInsensitiveContains("IMAP/SMTP access"))
    }

    @Test("missing Microsoft OAuth client disables browser action")
    func missingMicrosoftOAuthClientDisablesBrowserAction() throws {
        let discovery = try #require(
            MailAccountAutodiscovery.profile(forEmailAddress: "person@outlook.com")
        )

        let action = try #require(
            IMAPAccountSetupPresentation.oauthAction(
                for: discovery,
                isOAuthSetupAvailable: true,
                configuration: OAuthClientConfiguration()
            )
        )

        #expect(action.provider == .microsoft)
        #expect(action.title == "Microsoft sign-in not configured")
        #expect(!action.isEnabled)
        #expect(action
            .helpText == "This build is missing the Microsoft OAuth client ID. Use a build with Microsoft sign-in configured.")
    }

    @Test("unavailable OAuth setup explains build support separately from client configuration")
    func unavailableOAuthSetupExplainsBuildSupportSeparatelyFromClientConfiguration() throws {
        let discovery = try #require(
            MailAccountAutodiscovery.profile(forEmailAddress: "person@gmail.com")
        )

        let action = try #require(
            IMAPAccountSetupPresentation.oauthAction(
                for: discovery,
                isOAuthSetupAvailable: false,
                configuration: OAuthClientConfiguration(googleClientID: "google-client")
            )
        )

        #expect(action.provider == .google)
        #expect(action.title == "Google sign-in not available")
        #expect(!action.isEnabled)
        #expect(action.helpText == "OAuth sign-in is not available in this build.")
    }

    @Test("Microsoft 365 discovery on a work domain offers Graph only for known hosts")
    func microsoftWorkDomain() throws {
        var discovery = try #require(MailAccountAutodiscovery.providerResult(
            forMXRecords: [MailMXRecord(preference: 0, exchange: "example-org.mail.protection.outlook.com")],
            emailAddress: "person@example.org"
        ))

        func action(for result: MailAccountDiscoveryResult) -> IMAPAccountSetupPresentation.OAuthAction? {
            IMAPAccountSetupPresentation.oauthAction(
                for: result,
                isOAuthSetupAvailable: true,
                configuration: OAuthClientConfiguration(microsoftClientID: "ms-client"),
                isNativeMicrosoftGraphAvailable: true
            )
        }

        #expect(action(for: discovery)?.title == "Sign in with Microsoft 365")
        discovery.incoming?.host = "outlook.office365.com.example.org"
        #expect(action(for: discovery) == nil)
    }

    @Test("Microsoft profiles use the native Microsoft 365 connector when it is available")
    func microsoftProfilesAdvertiseNativeGraphWhenAvailable() throws {
        let discovery = try #require(
            MailAccountAutodiscovery.profile(forEmailAddress: "person@outlook.com")
        )

        let action = try #require(
            IMAPAccountSetupPresentation.oauthAction(
                for: discovery,
                isOAuthSetupAvailable: true,
                configuration: OAuthClientConfiguration(microsoftClientID: "ms-client"),
                isNativeMicrosoftGraphAvailable: true
            )
        )
        #expect(action.provider == .microsoft)
        #expect(action.title == "Sign in with Microsoft 365")
        #expect(action.isEnabled)
        #expect(action.helpText.localizedCaseInsensitiveContains("Microsoft Graph"))
    }
}
