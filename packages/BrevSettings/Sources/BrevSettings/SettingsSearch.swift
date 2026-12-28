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

import SwiftUI

/// Keeps settings search honest on iPhone: rows that only exist on Mac are
/// not offered.
enum SettingsSearchPlatformAdjustment {
    /// Titles with no iPhone counterpart: mail import and Mac-only groups.
    private static var macOnlyTitles: Set<String> {
        [
            String(localized: "Command-line agents", bundle: .module),
            String(localized: "Reading pane", bundle: .module),
            String(localized: "Import mail", bundle: .module),
            String(localized: "Single-key shortcuts", bundle: .module),
            String(localized: "Keyboard", bundle: .module),
            NotificationSection.panelTitle,
            NotificationSection.backgroundTitle,
            NotificationSection.loginTitle
        ]
    }

    /// Applies the iPhone adjustments to a section's searchable titles.
    static func iOSTitles(from titles: [String]) -> [String] {
        let hidden = macOnlyTitles
        return titles.filter { !hidden.contains($0) }
    }
}

struct SettingsSearchResult: Identifiable {
    let section: SettingsSection
    let title: String
    let target: String?
    var id: String { section.rawValue + ":" + title }

    /// A result already names the leaf. Some panes also share their category's title.
    var path: String {
        let category = section.category.title
        let names = category == section.title ? [category] : [category, section.title]
        return names.filter { $0 != title }.joined(separator: " › ")
    }
}

extension SettingsSection {
    var searchableControlTitles: [String] {
        #if os(macOS)
        switch self {
        case .appearance:
            return baseSearchableControlTitles + [
                String(localized: "Text and spacing", bundle: .module),
                String(localized: "Text size", bundle: .module),
                String(localized: "Interface density", bundle: .module)
            ]
        case .mailboxView:
            return baseSearchableControlTitles.filter {
                $0 != String(localized: "Text size", bundle: .module)
                    && $0 != String(localized: "List density", bundle: .module)
            }
        default: return baseSearchableControlTitles
        }
        #else
        return SettingsSearchPlatformAdjustment.iOSTitles(from: baseSearchableControlTitles)
        #endif
    }

    private var baseSearchableControlTitles: [String] {
        switch self {
        case .accounts, .calendarContacts: return [
                SettingsSection.accounts.title,
                String(localized: "Calendar", bundle: .module),
                String(localized: "Contacts", bundle: .module),
                String(localized: "Tasks", bundle: .module),
                String(localized: "Other calendars and contacts", bundle: .module),
                ConnectServerButton.title,
                String(localized: "Check for mail", bundle: .module),
            ]
        case .appearance: return [
                String(localized: "Appearance", bundle: .module),
                String(localized: "Window transparency", bundle: .module),
                String(localized: "Background effect", bundle: .module),
                String(localized: "Transparency", bundle: .module),
                String(localized: "Unified title bar", bundle: .module),
                String(localized: "Color and themes", bundle: .module),
                String(localized: "Mode", bundle: .module),
                String(localized: "Accent color", bundle: .module),
                String(localized: "Accent source", bundle: .module),
                String(localized: "Themes", bundle: .module),
                String(localized: "Window background opacity", bundle: .module),
                String(localized: "Sidebar background opacity", bundle: .module),
                FontSettingsRows.title,
                CalendarClockFormat.settingTitle,
            ]
        case .mailboxView: return [
                String(localized: "Links", bundle: .module),
                String(localized: "Open links in", bundle: .module),
                String(localized: "Mailbox View", bundle: .module),
                String(localized: "Sidebar", bundle: .module),
                String(localized: "Starred", bundle: .module),
                String(localized: "Snoozed", bundle: .module),
                String(localized: "Scheduled", bundle: .module),
                String(localized: "All mail", bundle: .module),
                String(localized: "Spam", bundle: .module),
                String(localized: "Trash", bundle: .module),
                String(localized: "archiveFolder.title", defaultValue: "Archive", bundle: .module),
                String(localized: "Sidebar icons", bundle: .module),
                String(localized: "Reading", bundle: .module),
                String(localized: "Show message formatting", bundle: .module),
                String(localized: "Conversation order", bundle: .module),
                String(localized: "Text size", bundle: .module),
                String(localized: "Message list", bundle: .module),
                String(localized: "Sorting and grouping", bundle: .module),
                String(localized: "Group conversations", bundle: .module),
                String(localized: "Group by received date", bundle: .module),
                String(localized: "Show arrival time", bundle: .module),
                String(localized: "Show sender images", bundle: .module),
                String(localized: "Sort order", bundle: .module),
                String(localized: "Preview lines", bundle: .module),
                String(localized: "List density", bundle: .module),
                String(localized: "Reading pane", bundle: .module),
                String(localized: "Show folder stats", bundle: .module),
                String(localized: "Inbox tabs", bundle: .module),
                String(localized: "Stats detail", bundle: .module),
                String(localized: "Keyboard", bundle: .module),
                String(localized: "Single-key shortcuts", bundle: .module),
            ]
        case .compose: return [
                String(localized: "Compose", bundle: .module),
                ComposeSection.formatTitle,
                ComposeSection.quoteTitle,
                ComposeSection.spellingTitle,
                ComposeSection.attachmentTitle,
                ComposeSection.domainTitle,
                ComposeSection.undoTitle,
                ComposeSection.contactsTitle,
                ComposeSection.recentTitle,
            ]
        case .signature: return [
                String(localized: "Signature", bundle: .module),
                SignatureSection.newTitle,
                SignatureSection.defaultsTitle,
            ]
        case .templates: return [
                String(localized: "Templates", bundle: .module),
                TemplatesSection.newTitle,
            ]
        case .vipAndReminders: return [
                VIPAndRemindersSection.title,
                VIPAndRemindersSection.vipTitle,
                VIPAndRemindersSection.blockedTitle,
                VIPAndRemindersSection.remindersTitle,
            ]
        case .profiles: return [
                String(localized: "Profiles", bundle: .module),
                String(localized: "newProfile.action", defaultValue: "New Profile…", bundle: .module),
            ]
        case .smartViews: return [
                SmartViewsSection.inSidebarTitle,
                SmartViewsSection.viewsTitle,
                SmartViewsSection.newTitle,
            ]
        case .rules: return [
                String(localized: "Rules", bundle: .module),
                RulesSection.localTitle,
                RulesSection.automaticTitle,
                RulesSection.serverTitle,
            ]
        case .autoReply: return [AutoReplySection.title]
        case .folderSync, .mailStorage: return [
                OfflineMailSection.title,
                OfflineMailSection.keepTitle,
                RecentMailSearchGroup.switchTitle,
                RecentMailSearchGroup.windowTitle,
                RecentMailSearchGroup.attachmentsTitle,
                RecentMailSearchGroup.savingTitle,
                OfflineMailSection.foldersTitle,
                OfflineMailSection.relatedTitle,
                OfflineMailSection.attachmentsTitle,
                OfflineMailSection.storageTitle,
                OfflineMailSection.downloadTitle,
                OfflineMailSection.resetTitle,
            ] + MailStoragePart.allCases.map(\.title)
        case .importExport: return [
                String(localized: "Import mail", bundle: .module),
                MailExportGroup.title,
                BackupSettingsGroup.title,
            ]
        case .security: return [
                EncryptionSection.title,
                EncryptionSection.switchTitle,
                EncryptionSection.signTitle,
                EncryptionSection.encryptTitle,
                EncryptionSection.certificatesTitle,
            ]
        case .preferenceSync: return [
                PreferenceSyncSection.switchTitle,
            ]
        case .privacy: return [
                String(localized: "Privacy", bundle: .module),
                PrivacySection.imagesTitle,
                PrivacySection.loadImagesTitle,
                PrivacySection.trackingTitle,
                PrivacySection.allowedTitle,
                PrivacySection.picturesTitle,
                PrivacySection.contactsTitle,
                PrivacySection.gravatarTitle,
                PrivacySection.logosTitle,
                PrivacySection.websiteTitle,
                PrivacySection.spotlightTitle,
                PrivacySection.reviewTitle,
            ]
        case .agentAccess: return [
                AgentAccessText.title,
                AgentAccessText.switchTitle,
                AgentAccessText.scopeTitle,
                AgentAccessText.toolsTitle,
                AgentAccessText.connectTitle,
                AgentAccessText.activityTitle,
            ]
        case .notifications: return [
                NotificationSection.title,
                NotificationSection.alertsTitle,
                NotificationSection.panelTitle,
                NotificationSection.filterTitle,
                NotificationSection.soundTitle,
                NotificationSection.previewTitle,
                NotificationSection.countTitle,
                NotificationSection.accountsTitle,
                NotificationSection.quietHoursTitle,
                NotificationSection.backgroundTitle,
                NotificationSection.loginTitle,
                SignInCodeSettingsGroup.title,
            ]
        case .updates: return [
                String(localized: "Updates", bundle: .module),
                UpdatesSection.versionTitle,
                UpdatesSection.scheduleTitle,
            ]
        case .aiWriter: return [
                String(localized: "AI Writer", bundle: .module),
                AIWriterSection.switchTitle,
                AIProviderChoiceGroup.title,
                AIWriterSection.summariesTitle,
                AIWriterSection.calendarTitle,
                AIWriterSection.voiceTitle,
                AgentMemoryRows.title,
                String(localized: "Command-line agents", bundle: .module),
            ]
        case .developer: return [
                String(localized: "Developer", bundle: .module),
                String(localized: "Runtime", bundle: .module),
                String(localized: "Demo mailbox mode", bundle: .module),
                String(localized: "Show Example Plugin", bundle: .module),
            ]
        case .about: return [
                String(localized: "About", bundle: .module),
                String(localized: "Report a Problem", bundle: .module),
            ]
        }
    }

    func searchScrollTarget(for controlTitle: String) -> String {
        #if os(iOS)
        if self == .appearance, controlTitle == String(localized: "Accent color", bundle: .module) {
            return String(localized: "Accent source", bundle: .module)
        }
        #endif
        if self == .rules {
            #if os(macOS)
            if controlTitle == String(localized: "Configured rules", bundle: .module) {
                return String(localized: "Local rules", bundle: .module)
            }
            #endif
            if controlTitle == String(localized: "Account support", bundle: .module) {
                return String(localized: "Server rules", bundle: .module)
            }
            if controlTitle == String(localized: "Automatic filtering", bundle: .module) {
                return String(localized: "Local rules", bundle: .module)
            }
        }
        guard self == .notifications else { return controlTitle }
        // The row is only there while background checking is on, so the
        // switch that shows it is always a place to land.
        return controlTitle == NotificationSection.loginTitle ? NotificationSection.backgroundTitle : controlTitle
    }
}

extension SettingsSearchResult {
    static func results(for query: String, sections: [SettingsSection]) -> [Self] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return sections.flatMap { section in
            let controls = section.searchableControlTitles.filter { title in
                title.localizedStandardContains(query)
                    || (title == CalendarClockFormat.settingTitle
                        && CalendarClockFormat.searchTerms.contains { $0.localizedStandardContains(query) })
            }
            if !controls.isEmpty {
                return controls.map {
                    Self(
                        section: section,
                        title: $0,
                        target: section.searchScrollTarget(for: $0)
                    )
                }
            }
            return section.matches(searchQuery: query)
                ? [Self(section: section, title: section.title, target: nil)] : []
        }
    }
}

private struct SettingsSearchTargetKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private struct SettingsTabNamesPaneKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var settingsSearchTarget: String? {
        get { self[SettingsSearchTargetKey.self] }
        set { self[SettingsSearchTargetKey.self] = newValue }
    }

    /// Whether a selected tab right above the pane already says its name, so
    /// the pane does not repeat it as a title.
    var settingsTabNamesPane: Bool {
        get { self[SettingsTabNamesPaneKey.self] }
        set { self[SettingsTabNamesPaneKey.self] = newValue }
    }
}
