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
import Foundation

extension SettingsSearch {
    /// Everything this build can find, in the order of the sidebar.
    /// - Parameter accounts: The signed-in accounts, each found by its name and address.
    static func entries(
        availability: SettingsSectionAvailability,
        accounts: [BrevAccount] = []
    ) -> [SettingsSearchEntry] {
        (accounts.map(entry(for:)) + accountActions(accounts) + pageEntries)
            .filter { availability.contains($0.section) }
    }

    private static func entry(for account: BrevAccount) -> SettingsSearchEntry {
        SettingsSearchEntry(
            section: .accounts,
            place: SettingsPlace(.account(account.id)),
            title: AccountsSectionPresentation.title(for: account),
            isPage: true,
            terms: [account.emailAddress, account.backendDisplayName].joined(separator: ", ")
        )
    }

    /// What is on an account's own page. With several accounts the list comes first.
    private static func accountActions(_ accounts: [BrevAccount]) -> [SettingsSearchEntry] {
        guard let first = accounts.first else { return [] }
        let place = accounts.count == 1 ? SettingsPlace(.account(first.id)) : SettingsPlace(.accounts)
        let rows = [
            Row(String(localized: "Default mailbox", bundle: .module), isOnPage: false),
            Row(
                String(localized: "Sign out", bundle: .module),
                terms: String(localized: "search.terms.signOut", bundle: .module),
                isOnPage: false
            ),
            Row(
                String(localized: "Remove account", bundle: .module),
                terms: String(localized: "search.terms.removeAccount", bundle: .module),
                isOnPage: false
            )
        ]
        return rows.map { $0.entry(.accounts, place) }
    }

    /// The pages and rows that do not depend on who is signed in.
    static let pageEntries: [SettingsSearchEntry] = [
        accountPages, appearancePages, mailboxPages, writingPages, notificationPages, rulePages,
        aiPages, privacyPages, storagePages, generalPages
    ].flatMap { pages in pages.flatMap { $0 } }

    // MARK: - The pages

    private static var accountPages: [[SettingsSearchEntry]] {
        [
            page(.accounts, terms: String(localized: "search.terms.accounts", bundle: .module), rows: [
                Row(String(localized: "Add account", bundle: .module), isOnPage: false),
                Row(
                    String(localized: "Check for new mail", bundle: .module),
                    terms: String(localized: "search.terms.fetch", bundle: .module)
                )
            ]),
            page(.calendarContacts, terms: String(localized: "search.terms.sources", bundle: .module), rows: [
                Row(String(localized: "Add DAV Source…", bundle: .module), isOnPage: false)
            ]),
            page(.autoReply, terms: String(localized: "search.terms.autoReply", bundle: .module)),
            page(.folderSync, terms: String(localized: "search.terms.folders", bundle: .module))
        ]
    }

    private static var appearancePages: [[SettingsSearchEntry]] {
        [
            page(.appearance, terms: String(localized: "search.terms.appearance", bundle: .module), rows: [
                Row(String(localized: "Mode", bundle: .module), terms: String(localized: "search.terms.mode", bundle: .module)),
                Row(String(localized: "Themes", bundle: .module)),
                Row(String(localized: "Accent color", bundle: .module)),
                Row(
                    String(localized: "Text size", bundle: .module),
                    terms: String(localized: "search.terms.textSize", bundle: .module)
                ),
                Row(
                    String(localized: "Density", bundle: .module),
                    terms: String(localized: "search.terms.density", bundle: .module)
                ),
                Row(String(localized: "Preview lines", bundle: .module)),
                Row(
                    String(localized: "Sender images", bundle: .module),
                    terms: String(localized: "search.terms.avatars", bundle: .module)
                ),
                Row(
                    String(localized: "Reading pane", bundle: .module),
                    terms: String(localized: "search.terms.readingPane", bundle: .module)
                )
            ]),
            page(.appearance, SettingsPlace(.appearanceDetails), rows: [
                Row(String(localized: "Fonts", bundle: .module), terms: String(localized: "search.terms.fonts", bundle: .module)),
                Row(String(localized: "Show arrival time", bundle: .module)),
                Row(String(localized: "Folder statistics", bundle: .module)),
                Row(String(localized: "Sidebar icons", bundle: .module)),
                Row(
                    String(localized: "Transparency", bundle: .module),
                    terms: String(localized: "search.terms.transparency", bundle: .module),
                    isMacOnly: true
                ),
                Row(
                    String(localized: "Background effect", bundle: .module),
                    near: String(localized: "Transparency", bundle: .module),
                    isMacOnly: true
                ),
                Row(String(localized: "Unified title bar", bundle: .module), isMacOnly: true),
                Row(String(localized: "Reset to Defaults", bundle: .module), isOnPage: false)
            ])
        ]
    }

    private static var mailboxPages: [[SettingsSearchEntry]] {
        [
            page(.mailboxView, terms: String(localized: "search.terms.mailboxes", bundle: .module), rows: [
                Row(
                    String(localized: "Group conversations", bundle: .module),
                    terms: String(localized: "search.terms.conversations", bundle: .module)
                ),
                Row(String(localized: "Conversation order", bundle: .module)),
                Row(
                    String(localized: "Show message formatting", bundle: .module),
                    terms: String(localized: "search.terms.formatting", bundle: .module)
                ),
                Row(String(localized: "Sort by", bundle: .module)),
                Row(String(localized: "Group by date", bundle: .module)),
                Row(
                    String(localized: "Inbox classification", bundle: .module),
                    terms: String(localized: "search.terms.classification", bundle: .module)
                )
            ]),
            page(.smartViews, terms: String(localized: "search.terms.smartViews", bundle: .module), rows: [
                Row(String(localized: "New Smart View", bundle: .module), isOnPage: false)
            ]),
            page(.profiles, terms: String(localized: "search.terms.profiles", bundle: .module), rows: [
                Row(String(localized: "New Profile", bundle: .module), isOnPage: false)
            ]),
            page(
                .mailboxView,
                SettingsPlace(.sidebarFolders),
                terms: String(localized: "search.terms.sidebarFolders", bundle: .module)
            )
        ]
    }

    private static var writingPages: [[SettingsSearchEntry]] {
        [
            page(.compose, terms: String(localized: "search.terms.writing", bundle: .module), rows: [
                Row(
                    String(localized: "Message format", bundle: .module),
                    terms: String(localized: "search.terms.formatting", bundle: .module)
                ),
                Row(String(localized: "Check spelling while typing", bundle: .module)),
                Row(
                    String(localized: "Undo send", bundle: .module),
                    terms: String(localized: "search.terms.undoSend", bundle: .module)
                ),
                Row(String(localized: "Remind me about attachments", bundle: .module)),
                Row(String(localized: "Warn about external recipients", bundle: .module))
            ]),
            page(.signature, terms: String(localized: "search.terms.signatures", bundle: .module)),
            page(.templates, terms: String(localized: "search.terms.templates", bundle: .module)),
            page(.compose, SettingsPlace(.writingDetails), rows: [
                Row(
                    String(localized: "Quoted text", bundle: .module),
                    terms: String(localized: "search.terms.quotedText", bundle: .module)
                ),
                Row(String(localized: "Use Contacts app", bundle: .module)),
                Row(
                    String(localized: "Recent recipients", bundle: .module),
                    terms: String(localized: "search.terms.recipients", bundle: .module)
                )
            ])
        ]
    }

    private static var notificationPages: [[SettingsSearchEntry]] {
        [
            page(.notifications, terms: String(localized: "search.terms.notifications", bundle: .module), rows: [
                Row(String(localized: "Enable notifications", bundle: .module)),
                Row(
                    NotificationPanePresentation.badgeTitle(platform: .current),
                    terms: String(localized: "search.terms.badge", bundle: .module)
                ),
                Row(String(localized: "Show new-mail drop-down panel", bundle: .module), isMacOnly: true),
                Row(String(localized: "Alert for", bundle: .module)),
                Row(String(localized: "Sound", bundle: .module)),
                Row(String(localized: "Show message previews", bundle: .module)),
                Row(
                    String(localized: "Quiet hours", bundle: .module),
                    terms: String(localized: "search.terms.quietHours", bundle: .module)
                )
            ]),
            page(.notifications, SettingsPlace(.notificationAccounts)),
            page(
                .notifications,
                SettingsPlace(.signInCodes),
                terms: String(localized: "search.terms.signInCodes", bundle: .module)
            )
        ]
    }

    private static var rulePages: [[SettingsSearchEntry]] {
        [
            page(.rules, terms: String(localized: "search.terms.rules", bundle: .module), rows: [
                Row(String(localized: "Local rules", bundle: .module)),
                Row(String(localized: "Run local rules automatically", bundle: .module)),
                Row(String(localized: "Server rules", bundle: .module))
            ]),
            page(.followUps, terms: String(localized: "search.terms.followUps", bundle: .module)),
            page(.vipAndReminders, terms: String(localized: "search.terms.vip", bundle: .module)),
            page(.trustedSenders, terms: String(localized: "search.terms.trusted", bundle: .module)),
            page(.blockedSenders, terms: String(localized: "search.terms.blocked", bundle: .module))
        ]
    }

    private static var aiPages: [[SettingsSearchEntry]] {
        [
            page(.aiWriter, terms: String(localized: "search.terms.ai", bundle: .module), rows: [
                Row(String(localized: "Assistant", bundle: .module)),
                Row(String(localized: "Write and improve drafts", bundle: .module)),
                Row(String(localized: "Summaries and priority", bundle: .module)),
                Row(String(localized: "Calendar in summaries", bundle: .module)),
                Row(String(localized: "My writing style", bundle: .module))
            ]),
            page(.aiWriter, SettingsPlace(.aiAccounts)),
            page(.aiWriter, SettingsPlace(.aiMemory)),
            page(.aiWriter, SettingsPlace(.aiDetails), isMacOnly: true, rows: [
                Row(String(localized: "Your own command", bundle: .module)),
                Row(String(localized: "Downloaded models", bundle: .module))
            ]),
            page(.agentAccess, terms: String(localized: "search.terms.agentAccess", bundle: .module), rows: [
                Row(String(localized: "Connect an app", bundle: .module), isOnPage: false),
                Row(String(localized: "Activity log", bundle: .module), isOnPage: false)
            ])
        ]
    }

    private static var privacyPages: [[SettingsSearchEntry]] {
        [
            page(.privacy, terms: String(localized: "search.terms.privacy", bundle: .module), rows: [
                Row(
                    String(localized: "Load images in mail", bundle: .module),
                    terms: String(localized: "search.terms.remoteImages", bundle: .module)
                ),
                Row(
                    String(localized: "Remove tracking", bundle: .module),
                    terms: String(localized: "search.terms.tracking", bundle: .module)
                ),
                Row(String(localized: "Find mail in Spotlight", bundle: .module)),
                Row(String(localized: "Review your choices…", bundle: .module), isOnPage: false)
            ]),
            page(
                .privacy,
                SettingsPlace(.senderImages),
                terms: String(localized: "search.terms.avatars", bundle: .module),
                rows: [
                    Row(String(localized: "Use Contacts photos", bundle: .module)),
                    Row(String(localized: "Use Gravatar", bundle: .module)),
                    Row(String(localized: "Use BIMI logos", bundle: .module)),
                    Row(String(localized: "Use domain favicons", bundle: .module)),
                    Row(String(localized: "Clear cached avatars", bundle: .module), isOnPage: false)
                ]
            ),
            page(.security, terms: String(localized: "search.terms.encryption", bundle: .module), rows: [
                Row(String(localized: "Enable S/MIME", bundle: .module)),
                Row(String(localized: "Prefer signing", bundle: .module)),
                Row(String(localized: "Prefer encryption", bundle: .module)),
                Row(SecuritySection.certificatesTitle),
                Row(String(localized: "S/MIME export format", bundle: .module)),
                Row(SecuritySection.privateKeysTitle),
                Row(SecuritySection.replaceTitle)
            ])
        ]
    }

    private static var storagePages: [[SettingsSearchEntry]] {
        [
            page(.mailStorage, terms: String(localized: "search.terms.storage", bundle: .module), rows: [
                Row(StorageSection.retentionTitle, terms: String(localized: "search.terms.retention", bundle: .module)),
                Row(String(localized: "Search inside attachments", bundle: .module))
            ]),
            page(
                .importExport,
                SettingsPlace(.importMail),
                terms: String(localized: "search.terms.import", bundle: .module),
                isMacOnly: true
            ),
            page(.importExport, SettingsPlace(.exportMail), terms: String(localized: "search.terms.export", bundle: .module)),
            page(.importExport, SettingsPlace(.backup), terms: String(localized: "search.terms.backup", bundle: .module)),
            page(.mailStorage, SettingsPlace(.storageDetails), rows: [
                Row(String(localized: "Background indexing", bundle: .module)),
                Row(String(localized: "Local data", bundle: .module)),
                Row(String(localized: "Search index", bundle: .module)),
                Row(
                    String(localized: "Build again", bundle: .module),
                    terms: String(localized: "search.terms.rebuild", bundle: .module)
                ),
                Row(String(localized: "Local folders", bundle: .module))
            ])
        ]
    }

    private static var generalPages: [[SettingsSearchEntry]] {
        [
            page(.general, rows: [
                Row(
                    String(localized: "Open Brev at login", bundle: .module),
                    terms: String(localized: "search.terms.login", bundle: .module),
                    isMacOnly: true
                ),
                Row(
                    String(localized: "Check mail when the window is closed", bundle: .module),
                    terms: String(localized: "search.terms.background", bundle: .module),
                    isMacOnly: true
                ),
                Row(
                    String(localized: "Open links in", bundle: .module),
                    terms: String(localized: "search.terms.browser", bundle: .module)
                ),
                Row(
                    String(localized: "Single-key shortcuts", bundle: .module),
                    terms: String(localized: "search.terms.keyboard", bundle: .module),
                    isMacOnly: true
                ),
                Row(CalendarClockFormat.settingTitle, terms: String(localized: "search.terms.clock", bundle: .module)),
                Row(
                    String(localized: "Same settings on all devices", bundle: .module),
                    terms: String(localized: "search.terms.sync", bundle: .module),
                    section: .preferenceSync
                ),
                Row(
                    String(localized: "Look for updates", bundle: .module),
                    terms: String(localized: "search.terms.updates", bundle: .module),
                    section: .updates
                )
            ]),
            page(.about, terms: String(localized: "search.terms.about", bundle: .module), rows: [
                Row(String(localized: "Report a Problem", bundle: .module), isOnPage: false),
                Row(String(localized: "Third-Party Licenses", bundle: .module), isOnPage: false)
            ]),
            page(.developer, rows: [
                Row(String(localized: "Demo mailbox mode", bundle: .module)),
                Row(String(localized: "Show Example Plugin", bundle: .module))
            ])
        ]
    }

    // MARK: - Building them

    /// Something on a page.
    private struct Row {
        let title: String
        var terms = ""
        /// The link it belongs to, when that is not the page's own.
        var section: SettingsSection?
        /// The row to scroll to, or nil to stay at the top.
        let row: String?
        var isMacOnly = false

        /// - Parameters:
        ///   - isOnPage: Whether a row has this title. Buttons have none.
        ///   - neighbor: The row to scroll to instead of one that isn't always there.
        init(
            _ title: String,
            terms: String = "",
            section: SettingsSection? = nil,
            isOnPage: Bool = true,
            near neighbor: String? = nil,
            isMacOnly: Bool = false
        ) {
            self.title = title
            self.terms = terms
            self.section = section
            row = neighbor ?? (isOnPage ? title : nil)
            self.isMacOnly = isMacOnly
        }

        func entry(_ pageSection: SettingsSection, _ place: SettingsPlace) -> SettingsSearchEntry {
            SettingsSearchEntry(section: section ?? pageSection, place: place, title: title, row: row, terms: terms)
        }
    }

    /// A page and what is on it.
    /// - Parameter place: Where the page is, when the link leads to another one.
    private static func page(
        _ section: SettingsSection,
        _ place: SettingsPlace? = nil,
        terms: String = "",
        isMacOnly: Bool = false,
        rows: [Row] = []
    ) -> [SettingsSearchEntry] {
        guard isMac || !isMacOnly else { return [] }
        let place = place ?? section.place
        let page = SettingsSearchEntry(section: section, place: place, title: place.title, isPage: true, terms: terms)
        return [page] + rows.filter { isMac || !$0.isMacOnly }.map { $0.entry(section, place) }
    }

    private static let isMac: Bool = {
        #if os(macOS)
        true
        #else
        false
        #endif
    }()
}
