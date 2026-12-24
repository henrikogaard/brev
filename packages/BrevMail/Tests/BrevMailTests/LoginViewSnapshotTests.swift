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

    @Test("The single email route keeps setup and Cancel together", arguments: [false, true])
    func emailOnlyPicker(dark: Bool) {
        let session = AppSession(
            accountStore: InMemoryAccountStore(), tokenStore: SnapshotTokenStore(),
            imapAccountDiscoveryCoordinator: { _ in fatalError("snapshot") }
        )
        let view = MailAccountSetupSheet(session: session, onClose: {})
            .brevTheme(dark ? BrevTheme.brevMonoDark : BrevTheme.brevMonoLight)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        #expect(host.view.fittingSize.height <= 200)
        assertSnapshot(of: host, as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 440, height: 180)),
                       named: dark ? "dark" : "light",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    @Test("Unavailable Outlook sign-in exposes manual setup", arguments: [false, true])
    func outlookRecovery(dark: Bool) {
        let view = OutlookRecoveryView(emailAddress: "person@outlook.com", edit: {}, setUpManually: {}) {
            EmptyView()
        }
        .padding()
        .brevTheme(dark ? BrevTheme.brevMonoDark : BrevTheme.brevMonoLight)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 460, height: 360)),
            named: dark ? "dark" : "light",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("A prefilled address goes straight to account repair")
    func repairSkipsPicker() {
        let session = AppSession(
            accountStore: InMemoryAccountStore(),
            tokenStore: SnapshotTokenStore(),
            imapAccountSetupCoordinator: { _ in fatalError("snapshot") },
            googleOAuthLoginCoordinator: { fatalError("snapshot") }
        )
        let view = MailAccountSetupSheet(session: session, initialEmailAddress: "hello@example.org", onClose: {})
            .brevTheme(BrevTheme.brevMonoDark)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: .darkAqua)
        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 560, height: 480)),
            named: "repair",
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

    @Test("manual account setup pins a connect failure above the actions")
    func manualAccountSetupPinsConnectFailure() {
        let session = AppSession(
            initialSignInError: "IMAP transport failed.",
            accountStore: InMemoryAccountStore(),
            tokenStore: SnapshotTokenStore(),
            imapAccountSetupCoordinator: { _ in
                fatalError("not called by the snapshot")
            },
            imapAccountDiscoveryCoordinator: { _ in
                fatalError("not called by the snapshot")
            }
        )
        let view = IMAPAccountSetupSheet(session: session, onClose: {})
            .frame(width: 560, height: 680)
            .brevTheme(BrevTheme.brevMonoLight)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: .aqua)
        host.view.frame = CGRect(x: 0, y: 0, width: 560, height: 680)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 560, height: 680)),
            named: "imap-connect-failure",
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

    @Test("manual account setup starts with email discovery and collapsed advanced controls")
    func manualAccountSetupStartsEmailFirst() {
        let session = AppSession(
            accountStore: InMemoryAccountStore(),
            tokenStore: SnapshotTokenStore(),
            imapAccountSetupCoordinator: { _ in
                fatalError("not called by the snapshot")
            },
            imapAccountDiscoveryCoordinator: { _ in
                fatalError("not called by the snapshot")
            }
        )
        let view = MailAccountSetupSheet(session: session, initialProtocol: .imapSMTP, onClose: {})
            .frame(width: 560, height: 680)
            .brevTheme(BrevTheme.brevMonoLight)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: .aqua)
        host.view.frame = CGRect(x: 0, y: 0, width: 560, height: 680)
        // Without a window the email field settled at two different heights on CI.
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 680),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        defer { window.contentViewController = nil; window.close() }

        assertSnapshot(
            // In a window, the plain strategy takes the colour profile and scale of the screen.
            of: organizerImage(of: host, size: CGSize(width: 560, height: 680)),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: "imap-email-first",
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
