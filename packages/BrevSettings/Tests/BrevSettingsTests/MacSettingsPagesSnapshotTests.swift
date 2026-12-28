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
    /// A page and how much room its content needs.
    struct Page: Sendable, CustomTestStringConvertible {
        let name: String
        let place: SettingsPlace
        let height: CGFloat
        /// Something on the page that is only there once it has loaded.
        let text: String

        var testDescription: String { name }

        init(_ name: String, _ page: SettingsPage, _ height: CGFloat, _ text: String) {
            self.name = name
            place = SettingsPlace(page)
            self.height = height
            self.text = text
        }

        init(_ name: String, _ subpage: SettingsSubpage, _ height: CGFloat, _ text: String) {
            self.name = name
            place = SettingsPlace(subpage)
            self.height = height
            self.text = text
        }
    }

    @Test("the pages in the sidebar", arguments: [
        Page("accounts", .accounts, 1400, "robin@example.com"),
        Page("appearance", .appearance, 1400, "Reading pane"),
        Page("mailboxes", .mailboxes, 1400, "Inbox tabs"),
        Page("writing", .writing, 1400, "Undo send"),
        Page("notifications", .notifications, 1400, "Quiet hours"),
        Page("rules", .rules, 1400, "Blocked senders"),
        Page("privacy", .privacy, 1400, "Remove tracking pixels"),
        Page("storage", .storage, 1400, "Keep mail on this Mac"),
        Page("general", .general, 1400, "Time format"),
        Page("developer", .developer, 1400, "Demo mailbox"),
    ])
    func pages(_ page: Page) async throws {
        try await snapshot(page, theme: .brevMonoLight)
    }

    @Test("the pages behind them", arguments: [
        Page("account", .account("personal"), 1400, "Auto-Reply"),
        Page("service", .service("g-cal"), 1400, "QA Calendar"),
        Page("autoReply", .autoReply, 1400, "On until June 9"),
        Page("folders", .folders("personal"), 1400, "Travel"),
        Page("appearanceDetails", .appearanceDetails, 1400, "Font"),
        Page("sidebarFolders", .sidebarFolders, 1400, "Travel"),
        Page("smartViews", .smartViews, 1400, "New Smart View…"),
        Page("profiles", .profiles, 1400, "Home"),
        Page("signatures", .signatures, 1400, "Robin Berg"),
        Page("templates", .templates, 1400, "Meeting"),
        Page("writingDetails", .writingDetails, 1400, "Quoted text"),
        Page("recentRecipients", .recentRecipients, 1400, "Nora Lind"),
        Page("notificationAccounts", .notificationAccounts, 1400, "Work"),
        Page("signInCodes", .signInCodes, 1400, "Work"),
        Page("mailRules", .mailRules, 1400, "Newsletters"),
        Page("followUps", .followUps, 1400, "Follow-up reminders"),
        Page("vipSenders", .vipSenders, 1400, "Kim Dahl"),
        Page("trustedSenders", .trustedSenders, 1400, "Trusted senders"),
        Page("blockedSenders", .blockedSenders, 1400, "offers@example.net"),
        Page("senderImages", .senderImages, 1400, "Gravatar"),
        Page("encryption", .encryption, 1400, "Ola Vik"),
        Page("importMail", .importMail, 1400, "Import mail"),
        Page("exportMail", .exportMail, 1400, "Export mail"),
        Page("backup", .backup, 1400, "Restore Backup…"),
        Page("storageDetails", .storageDetails, 1400, "Download All Mail Now"),
        Page("about", .about, 1400, "Third-party licenses"),
    ])
    func subpages(_ page: Page) async throws {
        try await snapshot(page, theme: .brevMonoLight)
    }

    @Test("pages stay readable in a dark theme", arguments: [
        Page("accounts", .accounts, 1400, "robin@example.com"),
        Page("appearance", .appearance, 1400, "Reading pane"),
        Page("mailRules", .mailRules, 1400, "Newsletters"),
        Page("privacy", .privacy, 1400, "Remove tracking pixels"),
        Page("encryption", .encryption, 1400, "Ola Vik"),
    ])
    func dark(_ page: Page) async throws {
        try await snapshot(page, theme: .brevMonoDark)
    }

    @Test("pages without content say what they are for", arguments: [
        Page("smartViews", .smartViews, 1400, "New Smart View…"),
        Page("profiles", .profiles, 1400, "New Profile…"),
        Page("signatures", .signatures, 1400, "New Signature…"),
        Page("mailRules", .mailRules, 1400, "Rules in Brev"),
        Page("vipSenders", .vipSenders, 1400, "VIP senders"),
        Page("autoReply", .autoReply, 1400, "Auto-Reply"),
    ])
    func empty(_ page: Page) async throws {
        try await snapshot(page, theme: .brevMonoLight, isEmpty: true)
    }

    @Test("changes the server refused can be tried again or forgotten", arguments: ["light", "dark"])
    func failedChanges(_ mode: String) async throws {
        let fixture = try MacSettingsFixture()
        defer { fixture.cleanUp() }
        try await fixture.refuseChanges()
        let image = try await fixture.picture(
            of: SettingsPlace(.failedChanges("work")), theme: mode == "dark" ? .brevMonoDark : .brevMonoLight,
            height: 1400, showing: "It may have been delivered"
        )
        LoadedSettingsImage.assert(image, named: mode, testName: #function)
    }

    // MARK: - The whole window

    @Test("a Settings window of its own lists every page next to the one on screen", arguments: ["light", "dark"])
    func window(_ mode: String) async throws {
        let fixture = try MacSettingsFixture()
        defer { fixture.cleanUp() }
        let theme: BrevTheme = mode == "dark" ? .brevMonoDark : .brevMonoLight
        let image = try await LoadedSettingsImage.capture(
            MacSettingsFixture.host(
                fixture.settings(at: SettingsPlace(.accounts), theme: theme), theme: theme, fillsWindow: true
            ),
            size: CGSize(width: 1000, height: 620), showing: "robin@example.com"
        )
        LoadedSettingsImage.assert(image, named: mode, testName: #function)
    }

    @Test("text size and density change Settings too", arguments: ["small-compact", "large-spacious"])
    func sizes(_ name: String) async throws {
        let fixture = try MacSettingsFixture()
        defer { fixture.cleanUp() }
        let isLarge = name == "large-spacious"
        fixture.store.defaults.set(
            (isLarge ? MailboxTextSize.large : .small).rawValue, forKey: MailboxViewPreferenceKey.textSize
        )
        fixture.store.defaults.set(
            (isLarge ? MailboxListDensity.spacious : .compact).rawValue, forKey: MailboxViewPreferenceKey.listDensity
        )
        let image = try await LoadedSettingsImage.capture(
            MacSettingsFixture.host(
                fixture.settings(at: SettingsPlace(.writing)), theme: .brevMonoLight, fillsWindow: true
            ),
            size: CGSize(width: 1000, height: 620), showing: "Undo send"
        )
        LoadedSettingsImage.assert(image, named: name, testName: #function)
    }

    @Test("transparency choices explain how much of the window they cover", arguments: WindowTransparencySelection.allCases)
    func transparency(_ selection: WindowTransparencySelection) async throws {
        let fixture = try MacSettingsFixture()
        defer { fixture.cleanUp() }
        var preferences = WindowAppearancePreferences.defaults
        selection.apply(to: &preferences)
        let view = WindowAppearanceControls(
            preferences: .constant(preferences), unifiedTitlebar: .constant(true)
        )
        .padding(24)
        .frame(width: 680, height: 470, alignment: .topLeading)
        let image = try await LoadedSettingsImage.capture(
            MacSettingsFixture.host(view, theme: .brevMonoGrey), size: CGSize(width: 680, height: 470), showing: "Transparency"
        )
        LoadedSettingsImage.assert(image, named: String(describing: selection), testName: #function)
    }

    // MARK: - Drawing

    private func snapshot(
        _ page: Page, theme: BrevTheme, isEmpty: Bool = false, testName: String = #function
    ) async throws {
        let fixture = try MacSettingsFixture(isEmpty: isEmpty)
        defer { fixture.cleanUp() }
        let image = try await fixture.picture(of: page.place, theme: theme, height: page.height, showing: page.text)
        LoadedSettingsImage.assert(image, named: page.name, testName: testName)
    }
}
#endif
