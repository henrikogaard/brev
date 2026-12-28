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
    /// - Parameters:
    ///   - accounts: The signed-in accounts, each found by its name and address.
    ///   - hasReadingPane: Whether the window has room for one. The page leaves the choice out otherwise.
    static func entries(
        availability: SettingsSectionAvailability,
        accounts: [BrevAccount] = [],
        hasReadingPane: Bool = true
    ) -> [SettingsSearchEntry] {
        (accounts.map(entry(for:)) + accountActions(accounts) + pageEntries).filter {
            availability.contains($0.section) && (hasReadingPane || $0.title != AppearanceSection.readingPaneTitle)
        }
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
                AccountsSectionPresentation.signOutTitle,
                terms: String(localized: "search.terms.signOut", bundle: .module),
                isOnPage: false
            ),
            Row(
                AccountsSectionPresentation.removeTitle,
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
                Row(String(localized: "Add Account…", bundle: .module), isOnPage: false),
                Row(
                    AccountsSection.fetchTitle,
                    terms: String(localized: "search.terms.fetch", bundle: .module)
                ),
                Row(
                    SettingsSection.calendarContacts.title,
                    terms: String(localized: "search.terms.sources", bundle: .module),
                    section: .calendarContacts,
                    isOnPage: false
                ),
                Row(AccountsSection.connectServerTitle, section: .calendarContacts, isOnPage: false)
            ]),
            page(.autoReply, terms: String(localized: "search.terms.autoReply", bundle: .module)),
            page(.folderSync, terms: String(localized: "search.terms.folders", bundle: .module), rows: [
                Row(FoldersSection.relatedTitle)
            ])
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
                    AppearanceSection.readingPaneTitle,
                    terms: String(localized: "search.terms.readingPane", bundle: .module)
                )
            ]),
            page(.appearance, SettingsPlace(.appearanceDetails), rows: [
                Row(FontSettingsRows.title, terms: String(localized: "search.terms.fonts", bundle: .module)),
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
                Row(AppearanceDetailsSection.resetTitle, isOnPage: false)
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
                    MailboxViewSection.tabsTitle,
                    terms: String(localized: "search.terms.classification", bundle: .module)
                )
            ]),
            page(.smartViews, terms: String(localized: "search.terms.smartViews", bundle: .module), rows: [
                Row(SmartViewsSection.newTitle, isOnPage: false)
            ]),
            page(.profiles, terms: String(localized: "search.terms.profiles", bundle: .module), rows: [
                Row(MailProfilesSection.newTitle, isOnPage: false)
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
                    ComposeSection.formatTitle,
                    terms: String(localized: "search.terms.formatting", bundle: .module)
                ),
                Row(ComposeSection.spellingTitle),
                Row(
                    ComposeSection.undoTitle,
                    terms: String(localized: "search.terms.undoSend", bundle: .module)
                ),
                Row(ComposeSection.attachmentTitle),
                Row(ComposeSection.domainTitle)
            ]),
            page(.signature, terms: String(localized: "search.terms.signatures", bundle: .module), rows: [
                Row(SignatureSection.newTitle, isOnPage: false)
            ]),
            page(.templates, terms: String(localized: "search.terms.templates", bundle: .module), rows: [
                Row(TemplatesSection.newTitle, isOnPage: false)
            ]),
            page(.compose, SettingsPlace(.writingDetails), rows: [
                Row(
                    WritingDetailsSection.quoteTitle,
                    terms: String(localized: "search.terms.quotedText", bundle: .module)
                ),
                Row(WritingDetailsSection.contactsTitle)
            ]),
            page(
                .compose,
                SettingsPlace(.recentRecipients),
                terms: String(localized: "search.terms.recipients", bundle: .module)
            )
        ]
    }

    private static var notificationPages: [[SettingsSearchEntry]] {
        [
            page(.notifications, terms: String(localized: "search.terms.notifications", bundle: .module), rows: [
                Row(NotificationSection.alertsTitle),
                Row(NotificationSection.panelTitle, isMacOnly: true),
                Row(NotificationSection.filterTitle),
                Row(NotificationSection.soundTitle),
                Row(NotificationSection.previewTitle),
                Row(
                    NotificationSection.quietHoursTitle,
                    terms: String(localized: "search.terms.quietHours", bundle: .module)
                ),
                Row(
                    NotificationSection.countTitle,
                    terms: String(localized: "search.terms.badge", bundle: .module)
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
                Row(RulesSection.localTitle),
                Row(RulesSection.automaticTitle, near: RulesSection.localTitle),
                Row(RulesSection.serverTitle)
            ]),
            page(.followUps, terms: String(localized: "search.terms.followUps", bundle: .module)),
            page(.vipAndReminders, terms: String(localized: "search.terms.vip", bundle: .module), rows: [
                Row(VIPSendersSection.addTitle, isOnPage: false)
            ]),
            page(.trustedSenders, terms: String(localized: "search.terms.trusted", bundle: .module)),
            page(.blockedSenders, terms: String(localized: "search.terms.blocked", bundle: .module))
        ]
    }

    private static var aiPages: [[SettingsSearchEntry]] {
        [
            page(.aiWriter, terms: String(localized: "search.terms.ai", bundle: .module), rows: [
                Row(AISection.assistantsTitle),
                Row(AISection.draftingTitle),
                Row(AISection.summariesTitle),
                Row(AISection.calendarTitle),
                Row(AISection.styleTitle)
            ]),
            page(.aiWriter, SettingsPlace(.aiAccounts)),
            page(.aiWriter, SettingsPlace(.aiMemory)),
            page(.aiWriter, SettingsPlace(.aiDetails), isMacOnly: true, rows: [
                Row(String(localized: "Your own command", bundle: .module)),
                Row(String(localized: "Downloaded models", bundle: .module))
            ]),
            page(.agentAccess, terms: String(localized: "search.terms.agentAccess", bundle: .module), rows: [
                Row(String(localized: "Connect an app", bundle: .module), isOnPage: false),
                Row(String(localized: "Activity", bundle: .module), isOnPage: false)
            ])
        ]
    }

    private static var privacyPages: [[SettingsSearchEntry]] {
        [
            page(.privacy, terms: String(localized: "search.terms.privacy", bundle: .module), rows: [
                Row(
                    PrivacySection.loadImagesTitle,
                    terms: String(localized: "search.terms.remoteImages", bundle: .module)
                ),
                Row(
                    PrivacySection.trackingTitle,
                    terms: String(localized: "search.terms.tracking", bundle: .module)
                ),
                Row(PrivacySection.spotlightTitle),
                Row(PrivacySection.reviewTitle, isOnPage: false)
            ]),
            page(
                .privacy,
                SettingsPlace(.senderImages),
                terms: String(localized: "search.terms.avatars", bundle: .module),
                rows: [
                    Row(SenderImagesSection.contactsTitle),
                    Row(SenderImagesSection.gravatarTitle),
                    Row(SenderImagesSection.logosTitle),
                    Row(SenderImagesSection.websiteTitle),
                    Row(SenderImagesSection.deleteTitle, isOnPage: false)
                ]
            ),
            page(.security, terms: String(localized: "search.terms.encryption", bundle: .module), rows: [
                Row(EncryptionSection.switchTitle),
                Row(EncryptionSection.signTitle, near: EncryptionSection.switchTitle),
                Row(EncryptionSection.encryptTitle, near: EncryptionSection.switchTitle),
                Row(EncryptionSection.certificatesTitle)
            ])
        ]
    }

    private static var storagePages: [[SettingsSearchEntry]] {
        [
            page(.mailStorage, terms: String(localized: "search.terms.storage", bundle: .module), rows: [
                Row(StorageSection.retentionTitle, terms: String(localized: "search.terms.retention", bundle: .module)),
                Row(StorageSection.attachmentTitle)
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
                Row(RecentMailSearchGroup.switchTitle, terms: String(localized: "search.terms.recentMail", bundle: .module)),
                Row(MailStoragePart.searchIndex.title, isOnPage: false),
                Row(StorageDetailsSection.downloadTitle, isOnPage: false),
                Row(
                    StorageDetailsSection.resetTitle,
                    terms: String(localized: "search.terms.rebuild", bundle: .module),
                    isOnPage: false
                )
            ])
        ]
    }

    private static var generalPages: [[SettingsSearchEntry]] {
        [
            page(.general, rows: [
                Row(
                    GeneralSection.loginTitle,
                    terms: String(localized: "search.terms.login", bundle: .module),
                    isMacOnly: true
                ),
                Row(
                    GeneralSection.backgroundTitle,
                    terms: String(localized: "search.terms.background", bundle: .module),
                    isMacOnly: true
                ),
                Row(
                    GeneralSection.browserTitle,
                    terms: String(localized: "search.terms.browser", bundle: .module)
                ),
                Row(
                    GeneralSection.keysTitle,
                    terms: String(localized: "search.terms.keyboard", bundle: .module),
                    isMacOnly: true
                ),
                Row(CalendarClockFormat.settingTitle, terms: String(localized: "search.terms.clock", bundle: .module)),
                Row(
                    GeneralSection.syncTitle,
                    terms: String(localized: "search.terms.sync", bundle: .module),
                    section: .preferenceSync
                ),
                Row(
                    GeneralSection.updatesTitle,
                    terms: String(localized: "search.terms.updates", bundle: .module),
                    section: .updates
                )
            ]),
            page(.about, terms: String(localized: "search.terms.about", bundle: .module), rows: [
                Row(AboutSection.reportTitle, isOnPage: false),
                Row(AboutSection.licensesTitle, isOnPage: false, isMacOnly: true)
            ]),
            page(.developer, rows: [
                Row(DeveloperSection.demoTitle),
                Row(DeveloperSection.pluginTitle)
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
