/*
 Brev - Mail Client for macOS and iOS
 Copyright (c) 2026 Brev contributors

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software (the "Software"), including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, subject to the conditions in the LICENSE file.
 */

#if os(macOS)
import BrevBackend
import BrevDesign
@testable import BrevMail
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

@Suite("Login view snapshots")
@MainActor
struct LoginViewSnapshotTests {
    @Test("Add Account opens the provider picker in the presenting theme", arguments: [false, true])
    func addAccountPicker(dark: Bool) {
        let session = AppSession(
            accountStore: InMemoryAccountStore(),
            tokenStore: SnapshotTokenStore(),
            imapAccountSetupCoordinator: { _ in fatalError("snapshot") },
            googleOAuthLoginCoordinator: { fatalError("snapshot") },
            microsoftOAuthLoginCoordinator: { fatalError("snapshot") }
        )
        let view = MailAccountSetupSheet(session: session, onClose: {})
            .brevTheme(dark ? BrevTheme.brevMonoDark : BrevTheme.brevMonoLight)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 440, height: 428)),
            named: dark ? "dark" : "light",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    /// The steps of adding or repairing an account. Every one uses the same page.
    enum SetupStep: String, CaseIterable, Sendable {
        case address, servers, jmap, outlook, repair, repairFailure, services
    }

    @Test("The setup steps share one page", arguments: SetupStep.allCases, [false, true])
    func setupStep(step: SetupStep, dark: Bool) async throws {
        let session = AppSession(
            initialSignInError: step == .repairFailure ? MailBackendError.authenticationRequired.localizedDescription : nil,
            accountStore: InMemoryAccountStore(),
            tokenStore: SnapshotTokenStore(),
            imapAccountSetupCoordinator: { _ in fatalError("snapshot") },
            imapAccountValidationCoordinator: { _ in },
            jmapAccountSetupCoordinator: { _ in fatalError("snapshot") },
            imapAccountDiscoveryCoordinator: { MailAccountAutodiscovery.manualFallback(forEmailAddress: $0) }
        )
        let services = try AccountServicesSetupFixture.setup()
        await services.model.load()
        let view = Group {
            switch step {
            // With one way in, the provider list would hold one row.
            case .address: MailAccountSetupSheet(session: session, onClose: {})
            case .servers: IMAPAccountSetupSheet(session: session, root: .servers, onClose: {})
            case .jmap: IMAPAccountSetupSheet(session: session, root: .servers, initialProtocol: .jmap, onClose: {})
            case .outlook:
                OutlookRecoveryView(
                    emailAddress: "person@outlook.com", technicalDetails: "", back: {}, cancel: {}, setUpManually: {}
                )
            case .repair, .repairFailure:
                MailAccountSetupSheet(session: session, initialEmailAddress: "hello@fastmail.com", onClose: {})
            case .services:
                AccountServicesSetupView(account: services.account, model: services.model, onFinish: {})
            }
        }
        .brevTheme(dark ? BrevTheme.brevMonoDark : BrevTheme.brevMonoLight)
        .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = host.view.fittingSize
        #expect(size.width == AccountSetupLayout.width)
        // A 13-inch MacBook shows about 760 points between the menu bar and the Dock.
        #expect(size.height <= 700)
        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: size),
            named: "\(step.rawValue)-\(dark ? "dark" : "light")",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("brand mark uses the shipped Brev app icon artwork")
    func brandIconArtwork() {
        let view = BrevBrandIcon(size: 64, cornerRadius: BrevRadius.lg)
            .frame(width: 96, height: 96)
            .brevTheme(BrevTheme.brevMonoLight)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: .aqua)
        host.view.frame = CGRect(x: 0, y: 0, width: 96, height: 96)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 96, height: 96)),
            named: "app-icon-artwork",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("compact onboarding keeps both provider paths and the privacy note visible")
    func compactOnboarding() {
        let session = AppSession(
            accountStore: InMemoryAccountStore(),
            tokenStore: SnapshotTokenStore(),
            imapAccountSetupCoordinator: { _ in
                fatalError("not called by the snapshot")
            },
            googleOAuthLoginCoordinator: {
                fatalError("not called by the snapshot")
            }
        )
        let view = LoginView(session: session)
            .frame(width: 393, height: 852)
            .brevTheme(BrevTheme.brevMonoLight)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: .aqua)
        host.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 393, height: 852)),
            named: "compact-google-and-imap",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("compact browser fallback offers both configured providers")
    func compactGoogleIMAPFallback() {
        let session = AppSession(
            accountStore: InMemoryAccountStore(),
            tokenStore: SnapshotTokenStore(),
            imapOAuthBrowserCoordinator: { _ in
                fatalError("not called by the snapshot")
            }
        )
        let view = LoginView(session: session)
            .frame(width: 393, height: 700)
            .brevTheme(BrevTheme.brevMonoLight)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: .aqua)
        host.view.frame = CGRect(x: 0, y: 0, width: 393, height: 700)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 393, height: 700)),
            named: "compact-google-imap-fallback",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("wide light onboarding groups the available providers")
    func wideLightOnboarding() {
        let session = AppSession(
            accountStore: InMemoryAccountStore(),
            tokenStore: SnapshotTokenStore(),
            imapAccountSetupCoordinator: { _ in
                fatalError("not called by the snapshot")
            },
            googleOAuthLoginCoordinator: {
                fatalError("not called by the snapshot")
            }
        )
        let view = LoginView(session: session)
            .frame(width: 956, height: 638)
            .brevTheme(BrevTheme.brevMonoLight)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: .aqua)
        host.view.frame = CGRect(x: 0, y: 0, width: 956, height: 638)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 956, height: 638)),
            named: "wide-light",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("wide onboarding keeps the account path and privacy note visible")
    func wideOnboarding() {
        let session = AppSession(
            accountStore: InMemoryAccountStore(),
            tokenStore: SnapshotTokenStore(),
            imapAccountSetupCoordinator: { _ in
                fatalError("not called by the snapshot")
            },
            googleOAuthLoginCoordinator: {
                fatalError("not called by the snapshot")
            },
            microsoftOAuthLoginCoordinator: { fatalError("snapshot") }
        )
        let view = LoginView(session: session)
            .frame(width: 956, height: 638)
            .brevTheme(BrevTheme.brevMonoDark)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: .darkAqua)
        host.view.frame = CGRect(x: 0, y: 0, width: 956, height: 638)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 956, height: 638)),
            named: "wide-google-path",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("wide onboarding keeps a visible escape hatch during Google sign-in")
    func wideOnboardingSigningIn() {
        let session = AppSession(
            accountStore: InMemoryAccountStore(),
            tokenStore: SnapshotTokenStore(),
            googleOAuthLoginCoordinator: {
                fatalError("not called by the snapshot")
            }
        )
        session.isSigningIn = true
        let view = LoginView(session: session)
            .frame(width: 956, height: 638)
            .brevTheme(BrevTheme.brevMonoDark)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: .darkAqua)
        host.view.frame = CGRect(x: 0, y: 0, width: 956, height: 638)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 956, height: 638)),
            named: "wide-google-signing-in",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("compact onboarding keeps restore recovery to one inline action")
    func compactOnboardingRecovery() {
        let session = AppSession(
            initialSignInError: "Saved account settings are incomplete. Add the account again or update it in Settings.",
            accountStore: InMemoryAccountStore(),
            tokenStore: SnapshotTokenStore(),
            imapAccountSetupCoordinator: { _ in
                fatalError("not called by the snapshot")
            }
        )
        session.canRetrySessionRestore = true
        let view = LoginView(session: session)
            .frame(width: 460, height: 638)
            .brevTheme(BrevTheme.brevMonoDark)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: .darkAqua)
        host.view.frame = CGRect(x: 0, y: 0, width: 460, height: 638)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 460, height: 638)),
            named: "compact-recovery-retry",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("compact onboarding explains a missing Google client configuration")
    func compactGoogleUnconfigured() {
        let session = AppSession(
            accountStore: InMemoryAccountStore(),
            tokenStore: SnapshotTokenStore(),
            imapAccountSetupCoordinator: { _ in
                fatalError("not called by the snapshot")
            },
            googleOAuthIsConfigured: false
        )
        let view = LoginView(session: session)
            .frame(width: 393, height: 700)
            .brevTheme(BrevTheme.brevMonoLight)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: .aqua)
        host.view.frame = CGRect(x: 0, y: 0, width: 393, height: 700)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 393, height: 700)),
            named: "compact-google-unconfigured",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("a restore-failure banner suppresses the Google-config caption")
    func errorBannerSuppressesGoogleCaption() {
        let session = AppSession(
            initialSignInError: "Saved account settings are incomplete. Add the account again or update it in Settings.",
            accountStore: InMemoryAccountStore(),
            tokenStore: SnapshotTokenStore(),
            imapAccountSetupCoordinator: { _ in
                fatalError("not called by the snapshot")
            },
            googleOAuthIsConfigured: false
        )
        let view = LoginView(session: session)
            .frame(width: 393, height: 700)
            .brevTheme(BrevTheme.brevMonoLight)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: .aqua)
        host.view.frame = CGRect(x: 0, y: 0, width: 393, height: 700)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 393, height: 700)),
            named: "compact-error-over-google-caption",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }
}

private actor SnapshotTokenStore: TokenStore {
    func token(for accountID: String) async -> Token? { nil }
    func setToken(_ token: Token, for accountID: String) async throws {}
    func clearToken(for accountID: String) async {}
}
#endif
