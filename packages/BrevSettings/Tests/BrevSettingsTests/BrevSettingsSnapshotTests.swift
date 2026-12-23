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

#if canImport(UIKit)
import BrevAI
import BrevBackend
import BrevDesign
@testable import BrevSettings
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

@Suite("BrevSettings snapshots")
struct BrevSettingsSnapshotTests {
    @Test("AppearanceSection renders in every built-in theme", arguments: BrevTheme.brevBuiltIns)
    @MainActor
    func appearanceSectionRendersInTheme(_ theme: BrevTheme) throws {
        let view = AppearanceSectionContainer()
            .frame(width: 380, height: 900)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)

        let host = UIHostingController(rootView: view)
        host.view.backgroundColor = .clear

        assertSnapshot(
            of: host,
            as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
            named: theme.id
        )
    }

    @Test("MailboxViewSection renders in every built-in theme", arguments: BrevTheme.brevBuiltIns)
    @MainActor
    func mailboxViewSectionRendersInTheme(_ theme: BrevTheme) throws {
        let view = MailboxViewSectionContainer()
            .frame(width: 380, height: 900)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)

        let host = UIHostingController(rootView: view)
        host.view.backgroundColor = .clear

        assertSnapshot(
            of: host,
            as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
            named: theme.id
        )
    }

    @Test("PrivacySection renders in every built-in theme", arguments: BrevTheme.brevBuiltIns)
    @MainActor
    func privacySectionRendersInTheme(_ theme: BrevTheme) throws {
        let view = PrivacySectionContainer()
            .frame(width: 380, height: 1020)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)

        let host = UIHostingController(rootView: view)
        host.view.backgroundColor = .clear

        assertSnapshot(
            of: host,
            as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
            named: theme.id
        )
    }

    @Test("SignatureSection renders in default theme")
    @MainActor
    func signatureSectionRendersInTheme() throws {
        let defaults = try Self.makeDefaults(named: "signature")
        var settings = SignatureSettings.defaults
        let work = settings.addSignature(name: "Work", body: "Henrik\nBrev", isEnabled: true)
        _ = settings.addSignature(name: "Personal", body: "Henrik", isEnabled: true)
        settings.setDefaultSignature(signatureID: work.id, forAccountID: "acct-1")
        settings.save(to: defaults)

        let view = SignatureSectionContainer(
            settingsStore: SettingsPersistenceStore(defaults: defaults),
            accounts: [
                BrevAccount(id: "acct-1", displayName: "Work", emailAddress: "work@example.org"),
                BrevAccount(id: "acct-2", displayName: "Personal", emailAddress: "personal@example.org")
            ]
        )
        .frame(width: 540, height: 980)
        .background(BrevTheme.brevPaper.bgPrimary.color)
        .brevTheme(.brevPaper)

        let host = UIHostingController(rootView: view)
        host.view.backgroundColor = .clear

        assertSnapshot(
            of: host,
            as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
            named: "default"
        )
    }

    @Test("AIWriterSection renders default and enabled states", arguments: AIWriterSectionSnapshotState.allCases)
    @MainActor
    func aiWriterSectionRendersStates(_ state: AIWriterSectionSnapshotState) throws {
        let defaults = try Self.makeDefaults(named: state.rawValue)
        state.settings.save(to: defaults)
        let view = AIWriterSectionContainer(settingsStore: SettingsPersistenceStore(defaults: defaults))
            .frame(width: 380, height: 520)
            .background(BrevTheme.brevPaper.bgPrimary.color)
            .brevTheme(.brevPaper)

        let host = UIHostingController(rootView: view)
        host.view.backgroundColor = .clear

        assertSnapshot(
            of: host,
            as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
            named: state.rawValue
        )
    }

    @Test("DAV connect sheet renders a failed submission's server error")
    @MainActor
    func davConnectSheetRendersSubmissionError() throws {
        let view = PIMSourceConnectSheet(
            title: PIMSourceSetupCopy.davTitle,
            submitTitle: PIMSourceSetupCopy.connectAndSync,
            showsEndpointFields: true,
            isSubmitting: false,
            connectError: "The server rejected these credentials. Check the username and password.",
            didAttemptSubmit: true,
            onSubmit: { _ in true }
        )
        .frame(width: 420, height: 760)
        .background(BrevTheme.brevPaper.bgPrimary.color)
        .brevTheme(.brevPaper)

        let host = UIHostingController(rootView: view)
        host.view.backgroundColor = .clear

        assertSnapshot(
            of: host,
            as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
            named: "submission-error",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    private static func makeDefaults(named name: String) throws -> UserDefaults {
        let suiteName = "BrevSettingsSnapshotTests-\(name)-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}

private struct AppearanceSectionContainer: View {
    @State private var activeTheme: BrevTheme = .brevPaper

    var body: some View {
        AppearanceSection(activeTheme: $activeTheme)
    }
}

private struct MailboxViewSectionContainer: View {
    var body: some View {
        MailboxViewSection()
    }
}

enum AIWriterSectionSnapshotState: String, CaseIterable {
    case disabled
    case enabled

    var settings: AIWriterSettings {
        switch self {
        case .disabled:
            return .defaults
        case .enabled:
            return AIWriterSettings(isEnabled: true, consentGiven: true)
        }
    }
}

private struct AIWriterSectionContainer: View {
    let settingsStore: SettingsPersistenceStore

    var body: some View {
        AIWriterSection(settingsStore: settingsStore)
    }
}

private struct ComposeSectionContainer: View {
    var body: some View {
        ComposeSection()
    }
}

private struct SignatureSectionContainer: View {
    let settingsStore: SettingsPersistenceStore
    let accounts: [BrevAccount]

    var body: some View {
        SignatureSection(settingsStore: settingsStore, accounts: accounts)
    }
}

private struct PrivacySectionContainer: View {
    var body: some View {
        PrivacySection()
    }
}

private struct NotificationSectionContainer: View {
    var body: some View {
        NotificationSection()
    }
}

private struct AccountsSectionContainer: View {
    let accounts: [BrevAccount]

    var body: some View {
        AccountsSection(
            accounts: accounts,
            currentAccountID: accounts.first?.id,
            onAddAccount: {},
            onSetDefault: { _ in },
            onSignOut: { _ in },
            onRemoveAccount: { _, _ in }
        )
    }
}
#endif

#if os(macOS)
import AppKit
import BrevAI
import BrevBackend
import BrevDesign
@testable import BrevSettings
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

@Suite("AI Writer macOS snapshots")
@MainActor
struct AIWriterSectionMacSnapshotTests {
    @Test("The Rules source is subordinate to the category tabs", arguments: ["light", "dark"])
    func ruleSources(_ mode: String) throws {
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let suite = "RuleSources-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = BrevAccount(id: "account", displayName: "Personal", emailAddress: "personal@example.org")
        let backend = MockBackend(account: account, automaticDeliveryEnabled: false)
        let view = SettingsView(
            accountStore: InMemoryAccountStore(accounts: [account], current: account),
            activeTheme: .constant(theme), sectionAvailability: .allVisible, initialSection: .rules,
            initialAccounts: [account], initialCurrentAccountID: account.id,
            settingsStore: SettingsPersistenceStore(defaults: defaults), backendProvider: { _ in backend }
        )
        capture(view, theme: theme, name: "rules-" + mode, size: CGSize(width: 960, height: 680))
    }

    @Test("Settings tabs use a full control height and fit both account destinations")
    func accountTabs() {
        let picker = SettingsChipPicker(
            label: SettingsCategory.accountsConnections.title,
            options: [SettingsSection.accounts, .calendarContacts],
            title: \.title,
            selection: .constant(.accounts)
        )
        let size = NSHostingView(rootView: picker).fittingSize
        #expect(size.height >= 30)
        #expect(size.width <= 500)
    }

    @Test("reorganised settings preserve compact task navigation", arguments: ["light", "dark"])
    func navigationPolish(_ mode: String) throws {
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let suite = "NavigationPolish-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(MailboxListDensity.compact.rawValue, forKey: MailboxViewPreferenceKey.listDensity)
        let store = SettingsPersistenceStore(defaults: defaults)
        for section in [SettingsSection.compose, .signature, .privacy, .preferenceSync] {
            let view = SettingsView(accountStore: InMemoryAccountStore(), activeTheme: .constant(theme),
                                    sectionAvailability: .macOSDirectDownload, initialSection: section, settingsStore: store)
            capture(view, theme: theme, name: section.rawValue + "-" + mode, size: CGSize(width: 960, height: 700))
        }
    }

    @Test("DeveloperSection separates demo-mode relaunch callout from Example Plugin toggle", arguments: ["light", "dark"])
    func developerSection(_ mode: String) throws {
        guard #available(macOS 26.0, *) else { return }
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let suite = "DeveloperSectionSnapshot-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsPersistenceStore(defaults: defaults)
        capture(
            DeveloperSection(settingsStore: store, actions: .unavailable),
            theme: theme,
            name: "developer-" + mode,
            size: CGSize(width: 680, height: 500)
        )
    }

    @Test("Transparency choices explain window coverage", arguments: [WindowTransparencySelection.off, .sidebars, .fullWindows])
    func windowTransparency(selection: WindowTransparencySelection) {
        var preferences = WindowAppearancePreferences.defaults
        selection.apply(to: &preferences)
        let theme = BrevTheme.brevMonoGrey
        let view = WindowAppearanceControls(preferences: .constant(preferences), unifiedTitlebar: .constant(true),
                                            showsAdvanced: .constant(false), onChange: {})
            .padding(24).frame(width: 680, height: 470, alignment: .topLeading)
            .background(theme.bgPrimary.color).brevTheme(theme)
            // The CI Mac has Reduce Transparency on, which disables the sliders and adds a warning.
            .environment(\._accessibilityReduceTransparency, false)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: .darkAqua)
        assertSnapshot(
            of: Self.retinaImage(of: host, size: CGSize(width: 680, height: 470)),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: String(describing: selection),
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("Desktop sizing updates settings navigation and controls", arguments: [false, true])
    func desktopSizing(large: Bool) throws {
        let suite = "DesktopSizingSnapshot-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set((large ? MailboxTextSize.large : .small).rawValue, forKey: MailboxViewPreferenceKey.textSize)
        defaults.set((large ? MailboxListDensity.spacious : .compact).rawValue, forKey: MailboxViewPreferenceKey.listDensity)
        let theme = BrevTheme.brevMonoLight
        let view = SettingsView(accountStore: InMemoryAccountStore(), activeTheme: .constant(theme),
                                initialSection: .appearance, settingsStore: SettingsPersistenceStore(defaults: defaults))
        // Keep the text width independent of the host Mac’s scrollbar preference.
        // `.hidden` still leaves room for scroll bars on a Mac that always shows them.
        capture(view.scrollIndicators(.never), theme: theme, name: large ? "desktop-large-spacious" : "desktop-small-compact",
                size: CGSize(width: 960, height: 640))
    }

    @Test("Terminal themes preview the saved dark palette", arguments: [BrevTheme.basaltShore, .carbonNight])
    func darkPalette(theme: BrevTheme) {
        var settings = AppearanceThemeSettings.defaults
        settings.selectTheme(theme)
        let picker = ThemePickerSheet(themeSettings: .constant(settings), initialMode: .dark, onSettingsChanged: {})
        // An always visible scroll bar takes the room of the fourth column.
        capture(picker.scrollIndicators(.never), theme: theme, name: "theme-picker-" + theme.id,
                size: CGSize(width: 640, height: 560))
    }

    @Test("Appearance previews both saved themes and the resolved control accent", arguments: ["light", "dark"])
    func appearancePane(_ mode: String) throws {
        let suite = "AppearancePane-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsPersistenceStore(defaults: defaults)
        let theme = AppearanceThemeSettings.defaults.resolvedTheme(prefersDark: mode == "dark")
        capture(AppearanceSection(activeTheme: .constant(theme), settingsStore: store).scrollIndicators(.never),
                theme: theme, name: "appearance-" + mode, size: CGSize(width: 700, height: 800))
    }

    @Test("Settings surfaces share readable light and dark layout", arguments: ["light", "dark"])
    func settingsSurfaces(_ mode: String) {
        guard #available(macOS 26.0, *) else { return }
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let defaults = UserDefaults(suiteName: "SettingsSurfaces-" + UUID().uuidString)!
        let store = SettingsPersistenceStore(defaults: defaults)
        let folders = [
            Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 11),
            Folder(id: "archive", name: "Archive", role: .archive),
            Folder(id: "receipts", name: "Receipts", role: .custom, parentID: "archive"),
            Folder(id: "travel", name: "Travel", role: .custom, parentID: "receipts"),
            Folder(id: "sent", name: "Sent", role: .sent),
            Folder(id: "drafts", name: "Drafts", role: .drafts)
        ]
        let account = BrevAccount(id: "account", displayName: "Personal", emailAddress: "personal@example.org")
        let mailbox = Mailbox(id: "personal", email: "personal@example.org", displayName: "Personal")
        let context = SettingsMailboxContext(
            selectedSourceID: MailSourceID(accountID: account.id, mailboxID: mailbox.id),
            mailboxes: [SettingsMailbox(account: account, mailbox: mailbox, folders: folders)]
        )
        capture(SettingsView(accountStore: InMemoryAccountStore(), activeTheme: .constant(theme),
                             sectionAvailability: .allVisible, initialSection: .about, settingsStore: store),
                theme: theme, name: "navigation-groups-" + mode, size: CGSize(width: 900, height: 940))
        capture(SettingsView(accountStore: InMemoryAccountStore(), activeTheme: .constant(theme),
                             initialSection: .folderSync, mailboxContext: context, settingsStore: store),
                theme: theme, name: "folder-workspace-" + mode, size: CGSize(width: 900, height: 650))
        capture(PerFolderSyncSection(folders: folders,
                                     sourceID: MailSourceID(accountID: "account", mailboxID: "personal"),
                                     settings: .defaults, settingsStore: store),
                theme: theme, name: "folders-" + mode, size: CGSize(width: 700, height: 520))
        capture(PerFolderSyncSection(folders: folders,
                                     sourceID: MailSourceID(accountID: "account", mailboxID: "personal"),
                                     settings: .defaults, settingsStore: store),
                theme: theme, name: "folders-narrow-" + mode, size: CGSize(width: 380, height: 600))
        capture(MailboxViewSection(settingsStore: store),
                theme: theme, name: "mailbox-view-" + mode, size: CGSize(width: 700, height: 720))
    }

    @Test("Third-party licenses stay readable", arguments: ["light", "dark"])
    func thirdPartyLicenses(_ mode: String) {
        guard #available(macOS 26.0, *) else { return }
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        capture(ThirdPartyLicensesSheet(), theme: theme, name: "third-party-licenses-" + mode,
                size: CGSize(width: 560, height: 480))
    }

    @Test("Conflict review shows delivery uncertainty before retry", arguments: ["light", "dark"])
    func conflictReview(_ mode: String) {
        guard #available(macOS 26.0, *) else { return }
        let warning = ReplayConflict(
            id: UUID(),
            folderName: "personal@example.org",
            operationDescription: "Send draft",
            failureReason: "The message may have been delivered. Check Sent before retrying.",
            detectedAt: .distantPast
        )
        let sheet = ConflictReviewSheet(
            conflicts: .constant([warning]),
            onDismissConflict: { _ in }, onDismissAll: {},
            onRetryConflict: { _ in }, onRetryAll: {}
        )
        capture(sheet, theme: mode == "dark" ? .brevMonoDark : .brevMonoLight,
                name: "conflict-review-" + mode, size: CGSize(width: 460, height: 360))
    }

    @Test("Accounts present fetch guidance once", arguments: ["light", "dark"])
    func accountsSurface(_ mode: String) {
        guard #available(macOS 26.0, *) else { return }
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let defaults = UserDefaults(suiteName: "AccountsSurface-" + UUID().uuidString)!
        capture(
            AccountsSection(accounts: [BrevAccount(id: "account", displayName: "Personal", emailAddress: "personal@example.org")],
                            currentAccountID: "account", settingsStore: SettingsPersistenceStore(defaults: defaults),
                            onAddAccount: {}, onSetDefault: { _ in },
                            onSignOut: { _ in }, onRemoveAccount: { _, _ in }),
            theme: theme,
            name: "accounts-" + mode,
            size: CGSize(width: 700, height: 540)
        )

        let personal = BrevAccount(id: "personal", displayName: "Personal", emailAddress: "alex@example.org")
        let work = BrevAccount(id: "work", displayName: "Work", emailAddress: "alex@work.example.org")
        let accounts = [personal, work]
        let view = SettingsView(
            accountStore: InMemoryAccountStore(accounts: accounts, current: personal),
            activeTheme: .constant(theme),
            sectionAvailability: .allVisible,
            initialAccounts: accounts,
            initialCurrentAccountID: personal.id,
            settingsStore: SettingsPersistenceStore(defaults: defaults)
        )
        capture(view, theme: theme, name: "account-mailboxes-" + mode, size: CGSize(width: 960, height: 640))

        // The settings window loads mailboxes asynchronously. Capture both
        // trailing controls together after discovery, including their insets.
        let mailboxes = [
            Mailbox(id: "inbox", email: personal.emailAddress, displayName: "Personal"),
            Mailbox(id: "team", email: "team@example.org", displayName: "Team")
        ]
        let sources = mailboxes.map { MailSourceID(accountID: personal.id, mailboxID: $0.id) }
        let row = AccountRow(
            account: personal, isCurrent: true, mailboxes: mailboxes, availableSourceIDs: sources,
            mailboxPreferences: .init(defaultSourceID: sources.first), isLoadingMailboxes: false,
            mailboxLoadError: nil, replayConflictCount: 0,
            setDefaultPresentation: AccountsSectionPresentation.setDefaultAction(
                accountID: personal.id, currentAccountID: personal.id, isAddingAccount: false, signingOutAccountIDs: []
            ),
            signOutPresentation: AccountsSectionPresentation.signOutAction(
                accountID: personal.id, isAddingAccount: false, signingOutAccountIDs: []
            ),
            removePresentation: AccountsSectionPresentation.removeAction(isAddingAccount: false, signingOutAccountIDs: []),
            onSetDefault: {}, onSignOut: {}, onRemove: {}, onReviewConflicts: {},
            onToggleMailbox: { _, _ in }, onSetDefaultMailbox: { _ in }
        )
        capture(
            row.padding().background(theme.bgPrimary.color), theme: theme,
            name: "mailbox-switches-" + mode, size: CGSize(width: 680, height: 216)
        )
    }

    /// ADR-0078: the Folder Sync "Search inside attachments" toggle only
    /// renders when the backend advertises `.localAttachmentIndex`.
    @Test("Folder Sync attachment indexing toggle follows the capability", arguments: ["light", "dark"])
    func folderSyncAttachmentIndexing(_ mode: String) {
        guard #available(macOS 26.0, *) else { return }
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let defaults = UserDefaults(suiteName: "FolderSyncAttach-" + UUID().uuidString)!
        let store = SettingsPersistenceStore(defaults: defaults)
        let folders = [
            Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 11),
            Folder(id: "archive", name: "Archive", role: .archive)
        ]
        let sourceID = MailSourceID(accountID: "account", mailboxID: "personal")
        capture(PerFolderSyncSection(folders: folders,
                                     sourceID: sourceID,
                                     settings: .defaults, settingsStore: store,
                                     supportsAttachmentIndexing: true),
                theme: theme, name: "folders-attachment-index-" + mode,
                size: CGSize(width: 700, height: 760))
        capture(PerFolderSyncSection(folders: folders,
                                     sourceID: sourceID,
                                     settings: .defaults, settingsStore: store,
                                     supportsAttachmentIndexing: false),
                theme: theme, name: "folders-attachment-index-hidden-" + mode,
                size: CGSize(width: 700, height: 560))
    }

    /// ADR-0080: the Updates section shows the build-time ring read-only
    /// with a link to the other ring's download page.
    @Test("UpdatesSection renders both release rings", arguments: ["light", "dark"])
    func updatesSectionRings(_ mode: String) {
        guard #available(macOS 26.0, *) else { return }
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let defaults = UserDefaults(suiteName: "UpdatesRing-" + UUID().uuidString)!
        let store = SettingsPersistenceStore(defaults: defaults)
        for ring in UpdateRing.allCases {
            capture(UpdatesSection(settingsStore: store, ring: ring),
                    theme: theme, name: "updates-ring-\(ring.rawValue)-" + mode,
                    size: CGSize(width: 700, height: 780))
        }
    }

    private func capture<V: View>(_ view: V, theme: BrevTheme, name: String, size: CGSize) {
        let host = NSHostingController(rootView: view.frame(width: size.width, height: size.height).brevTheme(theme)
            .tint(theme.accent.color).environment(
                \.colorScheme,
                theme.mode.colorScheme
            ))
        assertSnapshot(
            of: Self.retinaImage(of: host, size: size),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: name,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES"
        )
    }

    @Test("Settings navigation presents searchable task groups")
    func settingsNavigationPresentsSearchableTaskGroups() {
        let theme = BrevTheme.brevPaper
        let view = SettingsViewSnapshotContainer()
            .frame(width: 900, height: 650)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
        let host = NSHostingController(rootView: view)

        assertSnapshot(
            of: Self.retinaImage(of: host, size: CGSize(width: 900, height: 650)),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: "settings-navigation",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES"
        )
    }

    @Test("AI Writer presents a guided provider setup when none is saved")
    func providerSetupRenders() throws {
        // SwiftUI's form, material, and control rendering differs across major
        // macOS releases. This baseline was recorded for the macOS 26+ design;
        // older CI hosts still compile the view and run the structural smoke
        // suite without comparing pixels from a different renderer.
        guard #available(macOS 26.0, *) else { return }

        let suiteName = "AIWriterSectionMacSnapshotTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let theme = BrevTheme.brevPaper
        let view = AIWriterSection(
            settingsStore: SettingsPersistenceStore(defaults: defaults),
            appleIntelligenceAvailability: .available
        )
        .frame(width: 680, height: 460)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .defaultAppStorage(defaults)
        let host = NSHostingController(rootView: view)

        assertSnapshot(
            of: Self.retinaImage(of: host, size: CGSize(width: 680, height: 460)),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: "provider-setup",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    private static func retinaImage<Content: View>(
        of host: NSHostingController<Content>,
        size: CGSize
    ) -> NSImage {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.layoutIfNeeded()
        // AppKit-backed SwiftUI lists finish constructing their rows on the run loop.
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        defer { window.contentViewController = nil; window.close() }
        let view = host.view
        let originalSize = view.frame.size
        view.frame.size = size
        view.layoutSubtreeIfNeeded()
        defer { view.frame.size = originalSize }

        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * 2),
            pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bitmapFormat: .alphaFirst,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        bitmap.size = size
        view.cacheDisplay(in: view.bounds, to: bitmap)

        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }
}

private struct SettingsViewSnapshotContainer: View {
    @State private var theme = BrevTheme.brevPaper

    var body: some View {
        SettingsView(
            accountStore: InMemoryAccountStore(),
            activeTheme: $theme
        )
    }
}
#endif
