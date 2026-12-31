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

#if os(macOS)
import AppKit
import BrevBackend
import BrevDesign
@testable import BrevSettings
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

/// The Settings pages of the Mac as they look with real content in them, each without the sidebar.
@Suite("Mac settings page snapshots", .serialized)
@MainActor
struct MacSettingsPagesSnapshotTests {
    /// A page and what it shows once it is ready.
    struct Page: Sendable, CustomTestStringConvertible {
        let name: String
        let place: SettingsPlace
        /// Something on the page that is only there once it has loaded.
        let text: String

        var testDescription: String { name }

        init(_ name: String, _ page: SettingsPage, _ text: String) {
            self.name = name
            place = SettingsPlace(page)
            self.text = text
        }

        init(_ name: String, _ subpage: SettingsSubpage, _ text: String) {
            self.name = name
            place = SettingsPlace(subpage)
            self.text = text
        }
    }

    @Test("the pages in the sidebar", arguments: [
        Page("accounts", .accounts, "dav.example.com"),
        Page("appearance", .appearance, "Reading pane"),
        Page("mailboxes", .mailboxes, "Inbox tabs"),
        Page("writing", .writing, "Undo send"),
        Page("notifications", .notifications, "Quiet hours"),
        Page("rules", .rules, "Blocked senders"),
        Page("privacy", .privacy, "Remove tracking pixels"),
        Page("storage", .storage, "Keep mail on this Mac"),
        Page("general", .general, "Time format"),
        Page("developer", .developer, "Demo mailbox"),
    ])
    func pages(_ page: Page) async throws {
        try await snapshot(page, theme: .brevMonoLight)
    }

    @Test("the pages behind them", arguments: [
        Page("account", .account("personal"), "Auto-Reply"),
        Page("service", .service("g-cal"), "Allow editing"),
        Page("calendarServer", .service("dav"), "QA Calendar"),
        Page("autoReply", .autoReply, "On until June 9"),
        Page("folders", .folders("personal"), "Travel"),
        Page("appearanceDetails", .appearanceDetails, "Font"),
        Page("sidebarFolders", .sidebarFolders, "Snoozed"),
        Page("smartViews", .smartViews, "New Smart View…"),
        Page("profiles", .profiles, "Home"),
        Page("signatures", .signatures, "Robin Berg"),
        Page("templates", .templates, "Meeting"),
        Page("writingDetails", .writingDetails, "Quoted text"),
        Page("recentRecipients", .recentRecipients, "Nora Lind"),
        Page("notificationAccounts", .notificationAccounts, "Work"),
        Page("signInCodes", .signInCodes, "Work"),
        Page("mailRules", .mailRules, "Newsletters"),
        Page("followUps", .followUps, "Follow-up reminders"),
        Page("vipSenders", .vipSenders, "Kim Dahl"),
        Page("trustedSenders", .trustedSenders, "Trusted senders"),
        Page("blockedSenders", .blockedSenders, "offers@example.net"),
        Page("senderImages", .senderImages, "Gravatar"),
        Page("encryption", .encryption, "Ola Vik"),
        Page("importMail", .importMail, "Import mail"),
        Page("exportMail", .exportMail, "Folder"),
        Page("backup", .backup, "Restore Backup…"),
        Page("storageDetails", .storageDetails, "Download All Mail Now"),
        Page("about", .about, "Third-party licenses"),
    ])
    func subpages(_ page: Page) async throws {
        try await snapshot(page, theme: .brevMonoLight)
    }

    @Test("pages stay readable in a dark theme", arguments: [
        Page("accounts", .accounts, "dav.example.com"),
        Page("appearance", .appearance, "Reading pane"),
        Page("mailRules", .mailRules, "Newsletters"),
        Page("privacy", .privacy, "Remove tracking pixels"),
        Page("encryption", .encryption, "Ola Vik"),
    ])
    func dark(_ page: Page) async throws {
        try await snapshot(page, theme: .brevMonoDark)
    }

    @Test("pages without content say what they are for", arguments: [
        Page("smartViews", .smartViews, "New Smart View…"),
        Page("profiles", .profiles, "New Profile…"),
        Page("signatures", .signatures, "New Signature…"),
        Page("mailRules", .mailRules, "Rules in Brev"),
        Page("vipSenders", .vipSenders, "VIP senders"),
        Page("autoReply", .autoReply, "Auto-Reply"),
    ])
    func empty(_ page: Page) async throws {
        try await snapshot(page, theme: .brevMonoLight, isEmpty: true)
    }

    @Test("an account's page tells why no mail comes, or that it is on its way")
    func mailStatus() async throws {
        // None of these shows a time, which would follow the clock settings of the Mac.
        let failed = AccountSyncHealth.sample(
            state: .providerError,
            reason: "Brev has reached Gmail's limit for today. Mail that is already on this device can still be read."
        )
        let refused = AccountSyncHealth.sample(state: .authenticationRequired, reason: "Sign in again to get mail.")
        let syncing = AccountSyncHealth.sample(state: .syncing)
        let view = SettingsGroupStack {
            ForEach([failed, refused, syncing], id: \.self) { health in
                AccountMailStatusGroup(status: AccountMailStatus(health: health, retryAt: nil)) {}
            }
        }
        .frame(width: 560)
        .padding(20)
        let image = try await LoadedSettingsImage.capture(
            SettingsFixture.host(view, theme: .brevMonoLight), size: CGSize(width: 600, height: 400),
            showing: "Sign in again to get mail."
        )
        LoadedSettingsImage.assert(image, named: "light", testName: #function)
    }

    @Test("a rule on the server names the folder it moves mail to")
    func serverRules() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        try await fixture.fillServer()
        let image = try await fixture.picture(
            of: SettingsPlace(.mailRules), theme: .brevMonoLight, showing: "Invoices from suppliers"
        )
        LoadedSettingsImage.assert(image, named: "light", testName: #function)
    }

    @Test("changes the server refused can be tried again or forgotten", arguments: ["light", "dark"])
    func failedChanges(_ mode: String) async throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        try await fixture.refuseChanges()
        let image = try await fixture.picture(
            of: SettingsPlace(.failedChanges("work")), theme: mode == "dark" ? .brevMonoDark : .brevMonoLight,
            showing: "It may have been delivered"
        )
        LoadedSettingsImage.assert(image, named: mode, testName: #function)
    }

    // MARK: - The whole window

    @Test("a Settings window of its own lists every page next to the one on screen", arguments: ["light", "dark"])
    func window(_ mode: String) async throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        let theme: BrevTheme = mode == "dark" ? .brevMonoDark : .brevMonoLight
        let image = try await LoadedSettingsImage.capture(
            SettingsFixture.host(
                fixture.settings(at: SettingsPlace(.accounts), theme: theme), theme: theme, fillsWindow: true
            ),
            size: CGSize(width: 1000, height: 620), showing: "robin@example.com"
        )
        LoadedSettingsImage.assert(image, named: mode, testName: #function)
    }

    @Test("text size and density change Settings too", arguments: ["small-compact", "large-spacious"])
    func sizes(_ name: String) async throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        let isLarge = name == "large-spacious"
        fixture.store.defaults.set(
            (isLarge ? MailboxTextSize.large : .small).rawValue, forKey: MailboxViewPreferenceKey.textSize
        )
        fixture.store.defaults.set(
            (isLarge ? MailboxListDensity.spacious : .compact).rawValue, forKey: MailboxViewPreferenceKey.listDensity
        )
        let image = try await LoadedSettingsImage.capture(
            SettingsFixture.host(
                fixture.settings(at: SettingsPlace(.writing)), theme: .brevMonoLight, fillsWindow: true
            ),
            size: CGSize(width: 1000, height: 620), showing: "Undo send"
        )
        LoadedSettingsImage.assert(image, named: name, testName: #function)
    }

    @Test("transparency choices explain how much of the window they cover", arguments: WindowTransparencySelection.allCases)
    func transparency(_ selection: WindowTransparencySelection) async throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        var preferences = WindowAppearancePreferences.defaults
        selection.apply(to: &preferences)
        let view = WindowAppearanceControls(
            preferences: .constant(preferences), unifiedTitlebar: .constant(true)
        )
        .padding(24)
        .frame(width: 680, height: 470, alignment: .topLeading)
        let image = try await LoadedSettingsImage.capture(
            SettingsFixture.host(view, theme: .brevMonoGrey), size: CGSize(width: 680, height: 470), showing: "Transparency"
        )
        LoadedSettingsImage.assert(image, named: String(describing: selection), testName: #function)
    }

    // MARK: - Drawing

    private func snapshot(
        _ page: Page, theme: BrevTheme, isEmpty: Bool = false, isServerFilled: Bool = false, testName: String = #function
    ) async throws {
        let fixture = try SettingsFixture(isEmpty: isEmpty)
        defer { fixture.cleanUp() }
        let image = try await fixture.picture(of: page.place, theme: theme, showing: page.text)
        LoadedSettingsImage.assert(image, named: page.name, testName: testName)
    }
}
#endif
