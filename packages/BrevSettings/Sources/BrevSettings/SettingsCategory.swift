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

import BrevThemes
import Foundation

/// Task destinations group stable leaf IDs without migrating saved preferences or deep links.
///
/// The order is the order on every device: the sidebar on Mac and iPad, and
/// the front page on iPhone. What applies to the whole app comes first.
enum SettingsCategory: String, CaseIterable, Identifiable {
    case accountsConnections, appearance, notifications, mailboxesReading, writing
    case rulesOrganization, privacySecurity, syncStorage, aboutUpdates, developer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accountsConnections: String(localized: "Accounts & Connections", bundle: .module)
        case .appearance: String(localized: "Appearance", bundle: .module)
        case .mailboxesReading: String(localized: "Mailboxes & Reading", bundle: .module)
        case .writing: String(localized: "Writing", bundle: .module)
        case .notifications: String(localized: "Notifications", bundle: .module)
        case .rulesOrganization: String(localized: "Rules & Organization", bundle: .module)
        case .privacySecurity: String(localized: "Privacy & Security", bundle: .module)
        case .syncStorage: String(localized: "Sync & Storage", bundle: .module)
        case .aboutUpdates: String(localized: "About & Updates", bundle: .module)
        case .developer: String(localized: "Developer", bundle: .module)
        }
    }

    /// The short name in the sidebar, repeated above the page on the Mac. The
    /// full scope remains in search breadcrumbs and the VoiceOver label.
    var sidebarTitle: String {
        switch self {
        case .accountsConnections: SettingsSection.accounts.title
        case .mailboxesReading: String(localized: "Mailboxes", bundle: .module)
        case .rulesOrganization: SettingsSection.rules.title
        case .privacySecurity: SettingsSection.privacy.title
        default: title
        }
    }

    var symbolName: String {
        switch self {
        case .accountsConnections: "person.crop.circle"
        case .appearance: "paintpalette"
        case .mailboxesReading: "tray.2"
        case .writing: "square.and.pencil"
        case .notifications: "bell"
        case .rulesOrganization: "line.3.horizontal.decrease.circle"
        case .privacySecurity: "lock.shield"
        case .syncStorage: "internaldrive"
        case .aboutUpdates: "info.circle"
        case .developer: "hammer"
        }
    }

    /// The macOS sidebar icon's colour, so a category is found by colour as
    /// well as by name, like the mailboxes in the mail window (#405). The
    /// categories you rarely visit stay neutral.
    var identityColor: BrevCategoryColor? {
        switch self {
        case .accountsConnections: .blue
        case .appearance: .pink
        case .mailboxesReading: .teal
        case .writing: .green
        case .notifications: .red
        case .rulesOrganization: .orange
        case .privacySecurity: .yellow
        case .syncStorage: .purple
        case .aboutUpdates, .developer: nil
        }
    }

    var isSupplementary: Bool { self == .aboutUpdates || self == .developer }

    func sections(in availability: SettingsSectionAvailability) -> [SettingsSection] {
        let order: [SettingsSection] = switch self {
        case .accountsConnections: [.accounts]
        case .appearance: [.appearance]
        case .mailboxesReading: [.mailboxView, .profiles, .smartViews]
        case .writing: [.compose, .signature, .templates, .aiWriter]
        case .notifications: [.notifications]
        case .rulesOrganization: [.rules, .vipAndReminders, .autoReply]
        case .privacySecurity: [.privacy, .security, .agentAccess]
        case .syncStorage: [.mailStorage, .preferenceSync, .importExport]
        case .aboutUpdates: [.about, .updates]
        case .developer: [.developer]
        }
        return order.filter { availability.contains($0) }
    }
}

extension SettingsSection {
    var category: SettingsCategory {
        switch self {
        case .accounts, .calendarContacts: .accountsConnections
        case .appearance: .appearance
        case .mailboxView, .profiles, .smartViews: .mailboxesReading
        case .compose, .signature, .templates, .aiWriter: .writing
        case .notifications: .notifications
        case .rules, .vipAndReminders, .autoReply: .rulesOrganization
        case .privacy, .security, .agentAccess: .privacySecurity
        case .folderSync, .mailStorage, .preferenceSync, .importExport: .syncStorage
        case .about, .updates: .aboutUpdates
        case .developer: .developer
        }
    }
}

/// One group of links on the iPhone's front page of Settings.
struct SettingsPageGroup: Identifiable, Equatable {
    /// The category's full name, or nothing when the pages say it themselves.
    let title: String?
    let sections: [SettingsSection]

    var id: String { sections.map(\.rawValue).joined(separator: "+") }
}

extension SettingsSectionAvailability {
    var visibleCategories: [SettingsCategory] {
        SettingsCategory.allCases.filter { !$0.sections(in: self).isEmpty }
    }

    /// The categories with every page one tap away. A category that is a
    /// single page needs no heading, so neighbours of that kind share a group.
    var pageGroups: [SettingsPageGroup] {
        var groups: [SettingsPageGroup] = []
        for category in visibleCategories {
            let sections = category.sections(in: self)
            if sections.count > 1 {
                groups.append(SettingsPageGroup(title: category.title, sections: sections))
            } else if let last = groups.last, last.title == nil {
                groups[groups.count - 1] = SettingsPageGroup(title: nil, sections: last.sections + sections)
            } else {
                groups.append(SettingsPageGroup(title: nil, sections: sections))
            }
        }
        return groups
    }
}
