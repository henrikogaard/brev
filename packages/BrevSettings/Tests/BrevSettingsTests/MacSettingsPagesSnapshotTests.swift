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
        Page("accounts", .accounts, 390, "robin@example.com"),
        Page("appearance", .appearance, 580, "Reading pane"),
        Page("mailboxes", .mailboxes, 600, "Folders in the sidebar"),
        Page("writing", .writing, 570, "Undo send"),
        Page("notifications", .notifications, 590, "Quiet hours"),
        Page("rules", .rules, 370, "Blocked senders"),
        Page("privacy", .privacy, 390, "Remove tracking"),
        Page("storage", .storage, 530, "Keep mail on this Mac"),
        Page("general", .general, 460, "Time format"),
        Page("developer", .developer, 360, "Demo mailbox mode"),
    ])
    func pages(_ page: Page) async throws {
        try await snapshot(page, theme: .brevMonoLight)
    }

    @Test("the pages behind them", arguments: [
        Page("account", .account("personal"), 900, "Auto-Reply"),
        Page("autoReply", .autoReply(nil), 290, "Auto-Reply"),
        Page("folders", .folders("personal"), 760, "Travel"),
        Page("otherSources", .otherSources, 1290, "QA Calendar"),
        Page("appearanceDetails", .appearanceDetails, 870, "Fonts"),
        Page("sidebarFolders", .sidebarFolders, 440, "Folders in the sidebar"),
        Page("smartViews", .smartViews, 670, "New Smart View"),
        Page("profiles", .profiles, 310, "Home"),
        Page("signatures", .signatures, 530, "Robin Berg"),
        Page("templates", .templates, 410, "Meeting"),
        Page("writingDetails", .writingDetails, 320, "Quoted text"),
        Page("notificationAccounts", .notificationAccounts, 450, "Work"),
        Page("signInCodes", .signInCodes, 460, "Work"),
        Page("mailRules", .mailRules, 610, "Newsletters"),
        Page("followUps", .followUps, 180, "Follow-up reminders"),
        Page("vipSenders", .vipSenders, 220, "Kim Dahl"),
        Page("trustedSenders", .trustedSenders, 170, "Trusted senders"),
        Page("blockedSenders", .blockedSenders, 170, "offers@example.net"),
        Page("senderImages", .senderImages, 370, "Use Gravatar"),
        Page("encryption", .encryption, 630, "Work S/MIME Identity"),
        Page("importMail", .importMail, 310, "Import mail"),
        Page("exportMail", .exportMail, 410, "Export mail"),
        Page("backup", .backup, 180, "Brev backup"),
        Page("storageDetails", .storageDetails, 940, "Local folders"),
        Page("about", .about, 700, "Third-Party Licenses"),
    ])
    func subpages(_ page: Page) async throws {
        try await snapshot(page, theme: .brevMonoLight)
    }

    @Test("pages stay readable in a dark theme", arguments: [
        Page("accounts", .accounts, 390, "robin@example.com"),
        Page("appearance", .appearance, 580, "Reading pane"),
        Page("mailRules", .mailRules, 610, "Newsletters"),
        Page("privacy", .privacy, 390, "Remove tracking"),
    ])
    func dark(_ page: Page) async throws {
        try await snapshot(page, theme: .brevMonoDark)
    }

    @Test("pages without content say what they are for", arguments: [
        Page("smartViews", .smartViews, 670, "New Smart View"),
        Page("profiles", .profiles, 260, "New Profile"),
        Page("signatures", .signatures, 390, "Signatures"),
        Page("mailRules", .mailRules, 550, "Local rules"),
        Page("vipSenders", .vipSenders, 220, "VIP senders"),
    ])
    func empty(_ page: Page) async throws {
        try await snapshot(page, theme: .brevMonoLight, isEmpty: true)
    }

    @Test("what the mail service holds shows up with what can be changed", arguments: [
        Page("autoReply", .autoReply("personal"), 734, "Reset counter"),
        Page("mailRules", .mailRules, 660, "Invoices from suppliers"),
    ])
    func server(_ page: Page) async throws {
        try await snapshot(page, theme: .brevMonoLight, isServerFilled: true)
    }

    @Test("a search for something in folded rows opens them")
    func foldedRows() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        let image = try await fixture.picture(
            of: SettingsPlace(.encryption), theme: .brevMonoLight, row: SecuritySection.certificatesTitle, height: 1010,
            showing: "Add material record"
        )
        LoadedSettingsImage.assert(image, named: "certificates", testName: #function)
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
        if isServerFilled { try await fixture.fillServer() }
        let image = try await fixture.picture(of: page.place, theme: theme, height: page.height, showing: page.text)
        LoadedSettingsImage.assert(image, named: page.name, testName: testName)
    }
}
#endif
