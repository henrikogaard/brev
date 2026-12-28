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
import BrevCalendar
import BrevThemes
import Foundation

/// A page in the Settings sidebar, named after what someone wants to change.
///
/// Pages hold the few choices most people make. Lists and rarely used choices
/// are a `SettingsSubpage` one click further in.
enum SettingsPage: String, CaseIterable, Identifiable, Sendable {
    case accounts, appearance, mailboxes, writing, notifications, rules
    case ai, privacy, storage, general, developer

    var id: String { rawValue }

    /// The name in the sidebar, repeated above the page.
    var title: String {
        switch self {
        case .accounts: String(localized: "Accounts", bundle: .module)
        case .appearance: String(localized: "Appearance", bundle: .module)
        case .mailboxes: String(localized: "Mailboxes", bundle: .module)
        case .writing: String(localized: "Writing", bundle: .module)
        case .notifications: String(localized: "Notifications", bundle: .module)
        case .rules: String(localized: "Rules", bundle: .module)
        case .ai: String(localized: "AI", bundle: .module)
        case .privacy: String(localized: "Privacy", bundle: .module)
        case .storage: String(localized: "Storage", bundle: .module)
        case .general: String(localized: "General", bundle: .module)
        case .developer: String(localized: "Developer", bundle: .module)
        }
    }

    var symbolName: String {
        switch self {
        case .accounts: "person.crop.circle"
        case .appearance: "paintpalette"
        case .mailboxes: "tray.2"
        case .writing: "square.and.pencil"
        case .notifications: "bell"
        case .rules: "line.3.horizontal.decrease.circle"
        case .ai: "sparkles"
        case .privacy: "hand.raised"
        case .storage: "internaldrive"
        case .general: "gearshape"
        case .developer: "hammer"
        }
    }

    /// The sidebar icon's colour, so a page is found by colour as well as by
    /// name, like the mailboxes in the mail window (#405). The pages you
    /// rarely visit stay neutral.
    var identityColor: BrevCategoryColor? {
        switch self {
        case .accounts: .blue
        case .appearance: .pink
        case .mailboxes: .teal
        case .writing: .green
        case .notifications: .red
        case .rules: .orange
        case .ai: .purple
        case .privacy: .yellow
        case .storage, .general, .developer: nil
        }
    }

    /// Whether the page is about everyday mail. The sidebar leaves a gap
    /// between these and the rest.
    var isEverydayMail: Bool {
        switch self {
        case .accounts, .appearance, .mailboxes, .writing, .notifications, .rules: true
        case .ai, .privacy, .storage, .general, .developer: false
        }
    }
}

/// A page one click below a sidebar page.
enum SettingsSubpage: Hashable, Sendable {
    /// Everything about one account.
    case account(BrevAccount.ID)
    /// Calendars, contacts or tasks from one account or server.
    case service(PIMSource.ID)
    /// What an account's server refused.
    case failedChanges(BrevAccount.ID)
    /// Automatic replies for all accounts. Each account's page has its own switch.
    case autoReply
    /// Which folders sync and for how long, for one account or with a choice of mailbox.
    case folders(BrevAccount.ID?)
    case appearanceDetails
    case sidebarFolders, smartViews, profiles
    case signatures, templates, writingDetails, recentRecipients
    case notificationAccounts, signInCodes
    case mailRules, followUps, vipSenders, trustedSenders, blockedSenders
    case aiAccounts, aiMemory, agentAccess, aiDetails
    case senderImages, encryption
    case importMail, exportMail, backup, storageDetails
    case about

    /// The page this one is reached from, unless another subpage opened it.
    var page: SettingsPage {
        switch self {
        case .account, .service, .failedChanges, .autoReply, .folders: .accounts
        case .appearanceDetails: .appearance
        case .sidebarFolders, .smartViews, .profiles: .mailboxes
        case .signatures, .templates, .writingDetails, .recentRecipients: .writing
        case .notificationAccounts, .signInCodes: .notifications
        case .mailRules, .followUps, .vipSenders, .trustedSenders, .blockedSenders: .rules
        case .aiAccounts, .aiMemory, .agentAccess, .aiDetails: .ai
        case .senderImages, .encryption: .privacy
        case .importMail, .exportMail, .backup, .storageDetails: .storage
        case .about: .general
        }
    }

    /// The account the page belongs to, when it belongs to one.
    var accountID: BrevAccount.ID? {
        switch self {
        case .account(let id), .failedChanges(let id): id
        case .folders(let id): id
        default: nil
        }
    }

    /// The heading above the page. `SettingsView` names an account's page
    /// after the account, and a service's page after the service.
    var title: String {
        switch self {
        case .account: String(localized: "Account", bundle: .module)
        case .autoReply: String(localized: "Auto-Reply", bundle: .module)
        case .folders: String(localized: "Folders", bundle: .module)
        case .service: String(localized: "Calendars, contacts and tasks", bundle: .module)
        case .failedChanges: FailedChangesSection.title
        case .appearanceDetails, .writingDetails, .aiDetails, .storageDetails:
            String(localized: "Advanced", bundle: .module)
        case .sidebarFolders: String(localized: "Folders in the sidebar", bundle: .module)
        case .smartViews: String(localized: "Smart Views", bundle: .module)
        case .profiles: String(localized: "Profiles", bundle: .module)
        case .signatures: String(localized: "Signatures", bundle: .module)
        case .templates: String(localized: "Templates", bundle: .module)
        case .recentRecipients: String(localized: "Recent recipients", bundle: .module)
        case .notificationAccounts: String(localized: "Choices per account", bundle: .module)
        case .signInCodes: String(localized: "Sign-in codes and links", bundle: .module)
        case .mailRules: String(localized: "Mail rules", bundle: .module)
        case .followUps: String(localized: "Follow-up reminders", bundle: .module)
        case .vipSenders: String(localized: "VIP senders", bundle: .module)
        case .trustedSenders: String(localized: "Trusted senders", bundle: .module)
        case .blockedSenders: String(localized: "Blocked senders", bundle: .module)
        case .aiAccounts: String(localized: "Accounts", bundle: .module)
        case .aiMemory: String(localized: "Memory", bundle: .module)
        case .agentAccess: String(localized: "Use Brev from other AI apps", bundle: .module)
        case .senderImages: String(localized: "Sender images", bundle: .module)
        case .encryption: String(localized: "Encryption and signing", bundle: .module)
        case .importMail: String(localized: "Import mail", bundle: .module)
        case .exportMail: String(localized: "Export mail", bundle: .module)
        case .backup: String(localized: "Brev backup", bundle: .module)
        case .about: String(localized: "About Brev", bundle: .module)
        }
    }
}

/// Where in Settings someone is: a sidebar page and the subpages opened from it.
struct SettingsPlace: Hashable, Sendable {
    var page: SettingsPage
    var path: [SettingsSubpage] = []

    /// A subpage reached straight from its own page.
    init(_ subpage: SettingsSubpage) {
        page = subpage.page
        path = [subpage]
    }

    init(_ page: SettingsPage, path: [SettingsSubpage] = []) {
        self.page = page
        self.path = path
    }

    /// The name of the page on screen.
    var title: String { path.last?.title ?? page.title }
}

extension SettingsSection {
    /// Where a deep link leads. The raw values outlive the page layout, so
    /// links, the command palette and saved requests keep working.
    var place: SettingsPlace {
        switch self {
        case .accounts, .calendarContacts: SettingsPlace(.accounts)
        case .autoReply: SettingsPlace(.autoReply)
        case .folderSync: SettingsPlace(.folders(nil))
        case .appearance: SettingsPlace(.appearance)
        case .mailboxView: SettingsPlace(.mailboxes)
        case .smartViews: SettingsPlace(.smartViews)
        case .profiles: SettingsPlace(.profiles)
        case .compose: SettingsPlace(.writing)
        case .signature: SettingsPlace(.signatures)
        case .templates: SettingsPlace(.templates)
        case .notifications: SettingsPlace(.notifications)
        case .rules: SettingsPlace(.mailRules)
        case .vipAndReminders: SettingsPlace(.vipSenders)
        case .followUps: SettingsPlace(.followUps)
        case .trustedSenders: SettingsPlace(.trustedSenders)
        case .blockedSenders: SettingsPlace(.blockedSenders)
        case .aiWriter: SettingsPlace(.ai)
        case .agentAccess: SettingsPlace(.agentAccess)
        case .privacy: SettingsPlace(.privacy)
        case .security: SettingsPlace(.encryption)
        case .mailStorage, .importExport: SettingsPlace(.storage)
        case .general, .preferenceSync, .updates: SettingsPlace(.general)
        case .about: SettingsPlace(.about)
        case .developer: SettingsPlace(.developer)
        }
    }
}

extension SettingsSectionAvailability {
    /// The sidebar's pages. A page is left out when nothing on it is available.
    var visiblePages: [SettingsPage] {
        SettingsPage.allCases.filter { page in visibleSections.contains { $0.place.page == page } }
    }

    /// Whether this app offers a subpage. Most follow their page.
    func contains(_ subpage: SettingsSubpage) -> Bool {
        switch subpage {
        case .profiles: contains(SettingsSection.profiles)
        case .agentAccess: contains(SettingsSection.agentAccess)
        #if os(iOS)
        // Nothing on it works without a Mac.
        case .aiDetails: false
        #endif
        default: visiblePages.contains(subpage.page)
        }
    }
}
